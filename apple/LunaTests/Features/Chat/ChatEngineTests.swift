import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The engines behind the notch's chat. Only what they decide is tested
/// here: what the prompt says, what fits, which session answers. The models
/// themselves never run in the test host.
struct ChatEngineTests {

    // MARK: - The buddy's mood

    /// The reply's mood is the emote the buddy plays: each one must be a
    /// shared emote, which every buddy has.
    @Test func everyMoodIsAnEmoteEveryBuddyHas() {
        #expect(BuddyReply.Mood.allCases.count == 8)
        for mood in BuddyReply.Mood.allCases {
            #expect(mood.emote.rawValue == mood.rawValue)
            #expect(mood.emote.isShared)
        }
    }

    // MARK: - What Apple's model is told

    @Test(arguments: [BuddyID.luna, .miso, .bruk])
    func theInstructionsNameTheBuddyAndTheUser(_ buddy: BuddyID) {
        let text = AppleChatEngine.instructions(for: ChatPersona(buddy: buddy, userName: "Higor"))
        #expect(text.contains("You are \(buddy.displayName)"))
        #expect(text.contains("Higor"))
        #expect(text.contains("No markdown"))
    }

    /// It has no web search: it must not say it does, nor go looking.
    @Test func theInstructionsClaimNoWebSearch() {
        let text = AppleChatEngine.instructions(for: ChatPersona(buddy: .luna, userName: ""))
        #expect(!text.lowercased().contains("web search"))
        #expect(text.contains("the Mac of the person"))
    }

    // MARK: - The prompt

    @Test func aWindowGoesAsALine() {
        let prompt = AppleChatEngine.prompt(query: "what is this?",
                                            context: .window(appName: "Safari", title: "Swift", url: "https://swift.org"),
                                            fileText: nil, budget: 1_000)
        #expect(prompt == "Context — App: Safari, Window: Swift, URL: https://swift.org\n\nwhat is this?")
    }

    @Test func aTextFileGoesWhole() {
        let prompt = AppleChatEngine.prompt(query: "sum it up", context: .file(name: "notes.txt", fileURL: nil),
                                            fileText: "one\ntwo", budget: 1_000)
        #expect(prompt == "File: notes.txt\none\ntwo\n\nsum it up")
    }

    /// The model's context holds a few thousand tokens: past the budget the
    /// file is cut, and the model is told it was.
    @Test func aLongFileIsCutToTheBudget() {
        let long = String(repeating: "a", count: 5_000)
        let prompt = AppleChatEngine.prompt(query: "q", context: .file(name: "big.txt", fileURL: nil),
                                            fileText: long, budget: 1_000)
        #expect(prompt.contains(String(repeating: "a", count: 1_000)))
        #expect(!prompt.contains(String(repeating: "a", count: 1_001)))
        #expect(prompt.contains(AppleChatEngine.cutNote))
    }

    @Test func noContextIsJustTheQuestion() {
        #expect(AppleChatEngine.prompt(query: "hi", context: nil, fileText: nil, budget: 1_000) == "hi")
    }

    // MARK: - The window's text

    /// Read at the user's request, the window's text goes after its title,
    /// cut to the budget and said to be cut.
    @MainActor @Test func aWindowsTextGoesWithTheQuestion() {
        let page = WindowText(appName: "Safari", bundleId: "com.apple.Safari", kind: .page, text: "Swift 6 makes data races compile errors.")
        let ctx = PromptContext.window(appName: "Safari", title: "Swift 6", url: "https://swift.org", text: page)
        let p = AppleChatEngine.prompt(query: "summarize this", context: ctx, fileText: nil, budget: 10_000)
        #expect(p.hasPrefix("Context — App: Safari, Window: Swift 6, URL: https://swift.org"))
        #expect(p.contains("Page text from Safari:\nSwift 6 makes data races compile errors."))
        #expect(!p.contains(ContextBudget.cutNote))
        #expect(p.hasSuffix("summarize this"))
        let cut = AppleChatEngine.prompt(query: "q", context: ctx, fileText: nil, budget: 10)
        #expect(cut.contains("Page text from Safari:\nSwift 6 ma\n" + ContextBudget.cutNote))
        #expect(ContextChip(context: ctx).label == "Safari · page text · 7 words")
        #expect(ContextChip(context: .window(appName: "Safari", title: "t", url: "https://swift.org/x")).label == "Safari · swift.org")
        #expect(AssistantService.length(of: ctx) > AssistantService.length(of: .window(appName: "Safari", title: "Swift 6", url: "https://swift.org")))
    }

    /// Text the live path already fitted is said to be cut, though it fits now.
    @Test func textAlreadyCutIsSaidToBe() {
        var code = WindowText(appName: "Xcode", bundleId: nil, kind: .code, text: "let a = 1")
        code.cut = true
        let p = AppleChatEngine.prompt(query: "q", context: .window(appName: "Xcode", title: "a.swift", url: nil, text: code),
                                       fileText: nil, budget: 1_000)
        #expect(p.contains("Code from Xcode:\nlet a = 1\n" + ContextBudget.cutNote))
    }

    /// A long page outgrows the on-device model, so Auto sends it to Private Cloud.
    @Test func aLongPageGoesToPrivateCloud() {
        let page = WindowText(appName: "Safari", bundleId: nil, kind: .page, text: String(repeating: "word ", count: 2_000))
        let ctx = PromptContext.window(appName: "Safari", title: "Long", url: nil, text: page)
        let fits = AppleChatEngine.fits(query: "summarize", contextLength: AssistantService.length(of: ctx),
                                        contextTokens: AppleChatEngine.onDeviceTokens)
        #expect(!fits)
        #expect(AssistantRouter.route(preference: .auto, apple: .available,
                                      privateCloud: .available(quotaReached: false, resetDate: nil),
                                      privateCloudOn: true, ready: [], fitsOnDevice: fits)
                == .engine(.privateCloud, notice: nil))
    }

    @MainActor @Test func claudeGetsTheTextOnlyWhenThereIsSome() {
        let page = WindowText(appName: "Safari", bundleId: nil, kind: .selection, text: "the quote")
        #expect(ClaudeService.windowBlocks(app: "Safari", title: "t", url: nil, text: nil).count == 1)
        let blocks = ClaudeService.windowBlocks(app: "Safari", title: "t", url: nil, text: page)
        #expect(blocks.count == 2)
        #expect(blocks[1]["text"]?.string == "Selected text from Safari:\nthe quote")
        let huge = WindowText(appName: "Safari", bundleId: nil, kind: .page, text: String(repeating: "a", count: 300_000))
        let capped = ClaudeService.windowBlocks(app: "Safari", title: "t", url: nil, text: huge)
        #expect((capped[1]["text"]?.string?.utf8.count ?? .max) <= AttachmentBlock.maxTextBytes + 200)
        #expect(capped[1]["text"]?.string?.hasSuffix(ContextBudget.cutNote) == true)
    }

    // MARK: - The reply's language

    /// Asked to answer in the user's language, the on-device model still
    /// answered Portuguese questions in English while it filled the reply's
    /// schema (tried live on macOS 27). Naming the language in the turn fixed it.
    @Test func aQuestionNamesTheLanguageToAnswerIn() {
        #expect(AppleChatEngine.languageNote(for: "qual a capital da Austrália?") == "(Reply in Portuguese.)")
        #expect(AppleChatEngine.languageNote(for: "¿cuál es la capital de Australia?") == "(Reply in Spanish.)")
        #expect(AppleChatEngine.languageNote(for: "what is the capital of Australia?") == "(Reply in English.)")
    }

    /// Too short to tell, or no words at all: the instructions' own rule stands.
    @Test func aQuestionTooShortToTellNamesNoLanguage() {
        #expect(AppleChatEngine.languageNote(for: "ok") == nil)
        #expect(AppleChatEngine.languageNote(for: "42?") == nil)
    }

    @Test func theNoteFollowsTheQuestion() {
        let turn = AppleChatEngine.withLanguageNote("what is this?\n\nContext", query: "what is the capital of Australia?")
        #expect(turn == "what is this?\n\nContext\n\n(Reply in English.)")
        #expect(AppleChatEngine.withLanguageNote("ok", query: "ok") == "ok")
    }

    /// PDFs and images wait for PR 2 and 3 on Apple's engines: Claude reads them.
    @Test func pdfsAndImagesNeedClaude() {
        for name in ["a.pdf", "b.PNG", "c.jpg", "d.jpeg", "e.gif", "f.webp", "g.heic"] {
            #expect(AppleChatEngine.kind(of: URL(fileURLWithPath: "/tmp/\(name)")) == .needsClaude, "\(name)")
        }
        for name in ["a.txt", "b.swift", "c.md", "d.json", "Makefile"] {
            #expect(AppleChatEngine.kind(of: URL(fileURLWithPath: "/tmp/\(name)")) == .text, "\(name)")
        }
    }

    // MARK: - What fits

    /// Half the context for what the user sends, about three characters a token.
    @Test func theBudgetIsHalfTheContext() {
        #expect(AppleChatEngine.characterBudget(contextTokens: 4_096) == 6_144)
        #expect(AppleChatEngine.characterBudget(contextTokens: 8_192) == 12_288)
    }

    @Test func whatFitsOnTheMac() {
        #expect(AppleChatEngine.fits(query: "hi", contextLength: 0, contextTokens: 4_096))
        #expect(AppleChatEngine.fits(query: "hi", contextLength: 6_142, contextTokens: 4_096))
        #expect(!AppleChatEngine.fits(query: "hi", contextLength: 6_143, contextTokens: 4_096))
    }

    // MARK: - One session per conversation

    /// Auto moving a long question to Private Cloud keeps what was said: the
    /// new session starts from the old one's transcript.
    @Test func movingBetweenModelsCarriesTheConversation() {
        #expect(AppleChatEngine.step(from: nil, to: .onDevice) == .start)
        #expect(AppleChatEngine.step(from: .onDevice, to: .onDevice) == .keep)
        #expect(AppleChatEngine.step(from: .onDevice, to: .privateCloud) == .carry)
        #expect(AppleChatEngine.step(from: .privateCloud, to: .onDevice) == .carry)
    }
}
