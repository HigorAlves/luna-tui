import Testing
import LunaCore
import Foundation
import CoreGraphics
@testable import Luna
import LunaDesign
import LunaRuntime
@testable import BuddyEngine

/// The notch's Chat, decided (`NotchChat`): what "this" would read, the
/// suggestions from Luna's own state, the engine menu's lines and badges,
/// the footer's words, an answer as the Inbox's rows, an answer into
/// tickets, the DO line and the keys. No model runs.
struct NotchChatTests {

    // MARK: - The chip

    @Test func theChipNamesWhatThisWouldReadWithoutReadingIt() {
        #expect(NotchChat.chip(context: nil, frontApp: "Xcode")
                == NotchChat.Chip(label: "Xcode", note: NotchChat.readIfThis, read: false))
        #expect(NotchChat.chip(context: nil, frontApp: nil) == nil)
        let xcode = PromptContext.window(appName: "Xcode", title: "luna-notch — HookServer.swift", url: nil)
        #expect(NotchChat.chip(context: xcode, frontApp: "Xcode")?.label == "Xcode · HookServer.swift")
        #expect(NotchChat.chip(context: xcode, frontApp: nil)?.note == "read if you say \u{201C}this\u{201D}")
    }

    @Test func aReadWindowSaysSoAndThatItIsNotKept() {
        let text = WindowText(appName: "Safari", bundleId: "com.apple.Safari", kind: .page, text: "…")
        let read = PromptContext.window(appName: "Safari", title: "Swift concurrency migration guide",
                                        url: "https://swift.org/migration", text: text)
        #expect(NotchChat.chip(context: read, frontApp: nil)
                == NotchChat.Chip(label: "Read: Safari · \u{201C}Swift concurrency migration guide\u{201D}", note: "not kept", read: true))
        // No title: the browser's host, as the chip always said.
        #expect(NotchChat.name(app: "Safari", title: "", url: "https://escale.fr/lisbonne") == "Safari · escale.fr")
        #expect(NotchChat.chip(context: .file(name: "notes.txt", fileURL: nil), frontApp: nil)?.read == true)
    }

    @Test func whatIsInFront() {
        #expect(NotchChat.thing(isBrowser: true, title: "") == .page)
        #expect(NotchChat.thing(isBrowser: false, title: "luna-notch — HookServer.swift") == .file)
        #expect(NotchChat.thing(isBrowser: false, title: "Notes") == .window)
        #expect(NotchChat.thing(isBrowser: false, title: "v1.2 release notes") == .window, "a dot inside a title is not a file")
    }

    // MARK: - Suggestions

    @Test func threeSuggestionsFromWhatLunaKnowsThenTheWindow() {
        var f = NotchChat.Facts()
        f.needsYou = 3
        f.working = "Hook state hardening"
        f.pullRequests = 2
        f.thing = .file
        let s = NotchChat.suggestions(f)
        #expect(s.map(\.text) == ["What's waiting on me?", "What is Hook state hardening doing?", "Explain this file"])
        #expect(s.map(\.topic) == [.everything, .sessions, nil])
        #expect(s[0].hex == BotState.approval.hex, "what waits is amber")
    }

    @Test func withNothingGoingOnTheDayStillHasAQuestion() {
        #expect(NotchChat.suggestions(NotchChat.Facts()).map(\.text) == ["What's on today?"])
        var f = NotchChat.Facts()
        f.thing = .page
        #expect(NotchChat.suggestions(f).map(\.text) == ["What's on today?", "Summarize this page"])
        f.thing = nil
        f.nextEventMinutes = 12
        f.focusRunning = true
        f.pullRequests = 1
        #expect(NotchChat.suggestions(f).map(\.text)
                == ["What's next on my calendar?", "How long is left in my focus?", "Which pull requests need me?"])
        f.nextEventMinutes = 300
        #expect(!NotchChat.suggestions(f).map(\.text).contains("What's next on my calendar?"), "only within two hours")
    }

    @Test func theWindowSuggestionPointsAtIt() {
        for thing in [NotchChat.Thing.file, .page, .window] {
            var f = NotchChat.Facts()
            f.thing = thing
            #expect(Deixis.pointsAtWindow(NotchChat.suggestions(f).last!.text), "\(thing): \"this\" reads it")
        }
        #expect(!Deixis.pointsAtWindow("What's waiting on me?"))
    }

    /// Luna's own state is only Apple's to tell (`lunaStatus`): with Claude
    /// or Codex answering, a question about it would get words with no data,
    /// so none is offered. Nor "this" about a window, when Auto hands the
    /// message to one of them, which never read it; a dropped file still is.
    @Test func suggestionsOfferOnlyWhatTheAnswerCanKnow() {
        var f = NotchChat.Facts()
        f.needsYou = 3
        f.working = "Hook state hardening"
        f.thing = .page
        f.statusAnswers = false
        #expect(NotchChat.suggestions(f).map(\.text) == ["Summarize this page"])
        f.thisReads = false
        #expect(NotchChat.suggestions(f).isEmpty)
        f.statusAnswers = true
        #expect(NotchChat.suggestions(f).map(\.text) == ["What's waiting on me?", "What is Hook state hardening doing?", "What's on today?"])
    }

    // MARK: - What "this" reads

    private let xcode = PromptTarget(app: .init(name: "Xcode", pid: 11, bundleId: "com.apple.dt.Xcode"),
                                     frame: CGRect(x: 0, y: 30, width: 900, height: 700))
    private let mail = PromptTarget(app: .init(name: "Mail", pid: 22, bundleId: "com.apple.mail"))

    /// A file dropped to ask about is what "this" is: never swapped for the
    /// window in front, whoever answers.
    @Test func aDroppedFileIsWhatThisIs() {
        let file = PromptContext.file(name: "notes.txt", fileURL: nil)
        #expect(NotchChat.holdsContent(file))
        #expect(NotchChat.readTarget(context: file, named: nil, front: mail) == nil)
        let text = WindowText(appName: "Safari", bundleId: "com.apple.Safari", kind: .page, text: "…")
        #expect(NotchChat.holdsContent(.window(appName: "Safari", title: "", url: nil, text: text)))
        #expect(!NotchChat.holdsContent(.window(appName: "Safari", title: "", url: nil)) && !NotchChat.holdsContent(nil))
    }

    /// "this" reads the window the chip names, by its app and frame: the
    /// chip says Xcode, Mail is in front now, Xcode is read. A window named
    /// with no target of its own reads nothing, never the app in front.
    @Test func thisReadsTheWindowTheChipNames() {
        let named = PromptContext.window(appName: "Xcode", title: "luna-notch — HookServer.swift", url: nil)
        #expect(NotchChat.readTarget(context: named, named: xcode, front: mail) == xcode)
        #expect(NotchChat.readTarget(context: named, named: nil, front: mail) == nil, "a refused drop reads nothing else")
        #expect(NotchChat.readTarget(context: named, named: mail, front: mail) == nil, "a target of another app is not this one's")
        #expect(NotchChat.readTarget(context: nil, named: nil, front: mail) == mail, "no context: the chip names the app in front")
    }

    /// Leaving the chat forgets a window named only, so the next opening
    /// names the one in front then; what was read and a file stay.
    @Test func leavingForgetsAWindowNamedOnly() {
        let file = PromptContext.file(name: "notes.txt", fileURL: nil)
        let text = WindowText(appName: "Safari", bundleId: "com.apple.Safari", kind: .page, text: "…")
        let read = PromptContext.window(appName: "Safari", title: "Swift", url: nil, text: text)
        #expect(NotchChat.keptOnLeave(.window(appName: "Xcode", title: "a.swift", url: nil)) == nil)
        #expect(NotchChat.keptOnLeave(file) == file && NotchChat.keptOnLeave(read) == read)
    }

    /// The chip says what the next message does with the window: Auto
    /// handing it to Claude or Codex reads nothing, and says so before
    /// "summarize this" is sent, not only in the footer after.
    @Test func theChipSaysWhatTheNextMessageDoes() {
        let named = PromptContext.window(appName: "Xcode", title: "HookServer.swift", url: nil)
        let text = WindowText(appName: "Safari", bundleId: "com.apple.Safari", kind: .page, text: "…")
        let read = PromptContext.window(appName: "Safari", title: "Swift", url: nil, text: text)
        func note(_ c: PromptContext?, _ next: AssistantEngine?, _ p: AssistantPreference = .auto, refusal: String? = nil,
                  canRead: Bool = true) -> String? {
            NotchChat.chipNote(context: c, next: next, preference: p, refusal: refusal, canRead: canRead)
        }
        #expect(note(named, .onDevice) == NotchChat.readIfThis)
        #expect(note(named, .claude) == NotchChat.nameOnly, "Auto falling back: the name, never the text")
        #expect(note(named, .claude, .claude) == NotchChat.readIfThis, "chosen, Claude gets what \"this\" reads")
        #expect(note(nil, .codex) == NotchChat.notReadByThem)
        #expect(note(read, .onDevice) == NotchChat.notKept && note(read, .claude) == NotchChat.nameOnly)
        #expect(note(named, .onDevice, refusal: "Luna doesn't read password fields.") == "Luna doesn't read password fields.")
        #expect(note(named, .onDevice, canRead: false) == NotchChat.notReadHere, "a build that cannot read says so")
        #expect(note(.file(name: "a.txt", fileURL: nil), .claude) == "goes with your next message")
        #expect(NotchChat.fallsBack(.claude, preference: .auto) && !NotchChat.fallsBack(.claude, preference: .claude))
        #expect(!NotchChat.fallsBack(.privateCloud, preference: .auto) && !NotchChat.fallsBack(nil, preference: .auto))
    }

    // MARK: - Who answers

    @Test func theMenuOffersOnlyWhatCanAnswer() {
        let accounts = AssistantAccounts(claude: .apiKey, codex: .subscription)
        let all = NotchChat.engines(apple: .available, privateCloudSupported: true, privateCloudOn: true,
                                    ready: [.claude, .codex], accounts: accounts, chosen: .auto)
        #expect(all.map(\.title) == ["Auto", "On this Mac", "Apple Private Cloud", "Claude", "Codex"])
        #expect(all.map(\.badge) == [nil, .privateToMac, .free, .apiKey, .subscription])
        #expect(all[0].line == "Apple first; Claude or Codex only if Apple can't, and then just the app and title")
        #expect(all[1].line == "Apple's on-device model · nothing leaves the Mac")
        #expect(all[4].line == "The ChatGPT plan Codex is signed in with")

        let bare = NotchChat.engines(apple: .available, privateCloudSupported: false, privateCloudOn: true,
                                     ready: [], accounts: accounts, chosen: .auto)
        #expect(bare.map(\.title) == ["Auto", "On this Mac"], "no Private Cloud on macOS 26, nobody signed in")
        let noApple = NotchChat.engines(apple: .unavailable(.deviceNotEligible), privateCloudSupported: true, privateCloudOn: true,
                                        ready: [.claude], accounts: accounts, chosen: .codex)
        #expect(noApple.map(\.title) == ["Auto", "Claude", "Codex"], "the chosen one stays, even signed out")
    }

    @Test func eachEngineShowsTheAccessChosen() {
        let sub = NotchChat.engines(apple: .available, privateCloudSupported: false, privateCloudOn: false, ready: [.claude],
                                    accounts: AssistantAccounts(claude: .subscription), chosen: .auto)
        #expect(sub.last?.badge == .subscription && sub.last?.line == "Claude Code's sign-in, on your Claude plan")
        #expect(NotchChat.line(.claude, .apiKey) == "Anthropic's API, on your key (in the Keychain)")
        #expect(NotchChat.Badge.apiKey.text == "API KEY" && NotchChat.Badge.privateToMac.text == "PRIVATE")
    }

    @Test func aPickMapsOntoTheRoutersPreference() {
        #expect(NotchChat.pick("claude", privateCloudOn: false)! == (.claude, false))
        #expect(NotchChat.pick("onDevice", privateCloudOn: true)! == (.onDevice, true))
        #expect(NotchChat.pick(NotchChat.privateCloudId, privateCloudOn: false)! == (.auto, true), "Private Cloud is Auto's")
        #expect(NotchChat.pick("nonsense", privateCloudOn: true) == nil)
        let off = NotchChat.engines(apple: .available, privateCloudSupported: true, privateCloudOn: false, ready: [],
                                    accounts: AssistantAccounts(), chosen: .auto)
        #expect(off[2].line.hasSuffix("off in Auto now"))
    }

    @Test func theChipSaysTheChoiceAndWhoWouldAnswer() {
        #expect(NotchChat.chip(preference: .auto, next: .onDevice, compact: false) == "Auto · on this Mac")
        #expect(NotchChat.chip(preference: .auto, next: .privateCloud, compact: false) == "Auto · Private Cloud")
        #expect(NotchChat.chip(preference: .auto, next: .onDevice, compact: true) == "Auto")
        #expect(NotchChat.chip(preference: .onDevice, next: .onDevice, compact: false) == "On this Mac")
        #expect(NotchChat.chip(preference: .claude, next: .claude, compact: true) == "Claude")
    }

    // MARK: - The footer

    @Test func theFooterSaysWhoHowFastAndWhatWasSeen() {
        #expect(NotchChat.footer(engine: .onDevice, seconds: 0.8, saw: nil) == "On this Mac · 0.8 s")
        #expect(NotchChat.footer(engine: .onDevice, seconds: 0.8, saw: .whole(.page)) == "On this Mac · 0.8 s",
                "nothing left the Mac: nothing to say")
        #expect(NotchChat.footer(engine: .privateCloud, seconds: nil, saw: .whole(.page))
                == "Apple Private Cloud · the page didn't fit on the Mac")
        #expect(NotchChat.footer(engine: .privateCloud, seconds: 2.1, saw: nil) == "Apple Private Cloud · 2.1 s · too long for the Mac")
        #expect(NotchChat.footer(engine: .claude, seconds: 1.2, saw: .nameOnly) == "Claude · 1.2 s · saw the app and title only")
        #expect(NotchChat.footer(engine: .codex, seconds: nil, saw: .whole(.file)) == "Codex · saw the file")
        #expect(NotchChat.took(12.4) == "12 s" && NotchChat.took(65) == "1 m 05 s" && NotchChat.took(0.04) == "0.1 s")
    }

    @Test func anotherEngineIsClaudeThenCodexThenTheMac() {
        #expect(NotchChat.other(than: .onDevice, ready: [.claude, .codex], appleAvailable: true) == .claude)
        #expect(NotchChat.other(than: .privateCloud, ready: [.codex], appleAvailable: true) == .codex)
        #expect(NotchChat.other(than: .claude, ready: [.claude, .codex], appleAvailable: true) == .codex)
        #expect(NotchChat.other(than: .claude, ready: [.claude], appleAvailable: true) == .onDevice)
        #expect(NotchChat.other(than: .onDevice, ready: [], appleAvailable: true) == nil)
        #expect(NotchChat.other(than: .codex, ready: [.codex], appleAvailable: false) == nil)
        #expect(NotchChat.askLabel(.claude) == "Ask Claude ↻" && NotchChat.askLabel(.onDevice) == "Ask on this Mac ↻")
    }

    // MARK: - An answer about Luna

    private func entry(_ id: String, _ kind: InboxQueue.Kind) -> InboxQueue.Entry {
        InboxQueue.Entry(id: id, kind: kind, since: Date(timeIntervalSince1970: 0))
    }

    @Test func anAnswerAboutLunaIsTheInboxsRows() {
        let es = [entry("a", .approval), entry("p", .plan), entry("r", .review), entry("m", .checks), entry("q", .question)]
        let all = NotchChat.rows(about: .everything, in: es)
        #expect(all.shown.map(\.id) == ["a", "p", "r"] && all.all == 5, "three at most, in the queue's order")
        #expect(NotchChat.rows(about: .sessions, in: es).shown.map(\.id) == ["a", "p", "q"])
        #expect(NotchChat.rows(about: .pullRequests, in: es).shown.map(\.id) == ["r", "m"])
        #expect(NotchChat.rows(about: .calendar, in: es).shown.isEmpty)
        #expect(NotchChat.rows(about: nil, in: es).shown.isEmpty, "not about Luna: a paragraph")
    }

    // MARK: - Into work

    @Test func anAnswerThatListsThingsMakesTickets() {
        let reply = "Two things apply to Luna: mark the poller's callbacks @Sendable, and move LineProcess's buffer behind an actor. The rest is done already."
        #expect(NotchChat.tickets(from: reply) == ["Mark the poller's callbacks @Sendable", "Move LineProcess's buffer behind an actor"])
        #expect(NotchChat.tickets(from: "Left to do:\n- Ship the **beta**.\n- Write the notes\n") == ["Ship the beta", "Write the notes"])
        #expect(NotchChat.tickets(from: "1. Tag it\n2) Promote it") == ["Tag it", "Promote it"])
        #expect(NotchChat.tickets(from: "It returns nil: the guard exits first.").isEmpty, "one thing is not a list")
        #expect(NotchChat.tickets(from: "Yes, about 12 minutes on foot.").isEmpty)
        #expect(NotchChat.makeTickets(2) == "+ Make 2 tickets in Intake" && NotchChat.makeTickets(1) == "+ Make 1 ticket in Intake")
    }

    @Test func theProjectIsTheOneNamed() {
        let luna = NotchChat.Project(id: UUID(), name: "Luna", folderName: "luna-notch")
        let panda = NotchChat.Project(id: UUID(), name: "pandacode")
        #expect(NotchChat.project(in: [panda, luna], hints: ["Xcode · HookServer.swift", "fix luna-notch's hooks"]) == luna)
        #expect(NotchChat.project(in: [panda, luna], hints: ["what about PandaCode?"]) == panda)
        #expect(NotchChat.project(in: [panda, luna], hints: ["lunar eclipse"]) == nil, "whole words only")
        #expect(NotchChat.sessionText(question: "q", reply: "Do X.").hasPrefix("Do X."))
    }

    // MARK: - An action

    @Test func anActionSaysWhatItDoes() {
        #expect(NotchChat.phrase(.arrange) == "that's moving windows")
        #expect(NotchChat.phrase(.snap) == "that's moving windows")
        #expect(NotchChat.phrase(.startFocus) == "that's starting a focus")
        #expect(NotchChat.phrase(.question) == nil && NotchChat.phrase(.forbidden) == nil)
        for intent in LunaRequest.Intent.allCases where intent != .question && intent != .forbidden {
            #expect(NotchChat.phrase(intent) != nil, "\(intent)")
        }
    }

    // MARK: - Keys

    @Test func theKeysLeaveTheFieldItsTyping() {
        func key(_ code: UInt16, command: Bool = false, draftEmpty: Bool = true, history: Bool = false, offer: Bool = false,
                 canAnswer: Bool = true) -> NotchChat.Key? {
            NotchChat.key(code: code, command: command, otherModifiers: false, draftEmpty: draftEmpty,
                          suggestions: 3, hasHistory: history, offer: offer, canAnswer: canAnswer)
        }
        #expect(key(18) == .pick(0) && key(20) == .pick(2))
        #expect(key(18, draftEmpty: false) == nil, "a digit typed into a message is the field's")
        #expect(key(18, history: true) == nil, "no suggestions once a conversation is going")
        #expect(key(45, command: true, history: true) == .newChat)
        #expect(key(45, command: true) == nil, "nothing to start over")
        #expect(key(36, history: true, offer: true) == .showMe)
        #expect(key(36, draftEmpty: false, history: true, offer: true) == nil, "⏎ sends what is typed")
        #expect(key(36, history: true) == nil)
        #expect(NotchChat.key(code: 18, command: false, otherModifiers: true, draftEmpty: true, suggestions: 3,
                              hasHistory: false, offer: false, canAnswer: true) == nil)
        // The rows are disabled with no engine: so are their keys.
        #expect(key(18, canAnswer: false) == nil && key(20, canAnswer: false) == nil, "nothing can answer it")
    }

    // MARK: - Heights

    @MainActor @Test func theChatGrowsToTheSessionsHeightOnceGoing() {
        #expect(IslandState.chatView(hasHistory: false) == .prompt)
        #expect(IslandState.chatView(hasHistory: true) == .conversation)
        #expect(IslandState.chatView(hasHistory: false, menuOpen: true) == .conversation, "the engine menu's five lines fit")
        #expect(IslandMount.slot(.conversation) == .prompt, "one view: the field keeps its focus")
        #expect(IslandTab.of(.conversation) == .chat)
    }

    // MARK: - Dictation

    /// Talk to Chat (and ⌃⌥A while Chat shows): what was said is typed into
    /// the field after what is there, one space between, and nothing is sent.
    @Test func dictatedWordsAreTypedAfterTheDraft() {
        #expect(NotchChat.dictated("what's on today", into: "") == "what's on today")
        #expect(NotchChat.dictated("and tomorrow", into: "what's on today") == "what's on today and tomorrow")
        #expect(NotchChat.dictated("and tomorrow", into: "what's on today ") == "what's on today and tomorrow",
                "a trailing space is not doubled")
        #expect(NotchChat.dictated("  tomorrow \n", into: "today") == "today tomorrow", "the words trimmed")
    }

    /// A tap, silence or nothing heard leaves the draft as it was.
    @Test func nothingHeardLeavesTheDraft() {
        #expect(NotchChat.dictated(nil, into: "half typed") == "half typed")
        #expect(NotchChat.dictated("   ", into: "half typed") == "half typed")
        #expect(NotchChat.dictated(nil, into: "") == "")
    }
}
