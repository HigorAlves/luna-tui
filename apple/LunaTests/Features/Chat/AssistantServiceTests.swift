import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// An engine the test scripts: what it answers, and what it was asked.
@MainActor
final class FakeChatEngine: ChatEngine {
    struct Reply {
        var chunks: [ChatChunk]
        var error: Error? = nil
        /// Between two chunks.
        var gap: Duration = .zero
    }

    var reply: (ChatTurn) -> Reply
    private(set) var turns: [ChatTurn] = []
    private(set) var resets = 0
    private(set) var prewarms = 0

    init(reply: @escaping (ChatTurn) -> Reply = { _ in Reply(chunks: [ChatChunk(text: "Hi.")]) }) {
        self.reply = reply
    }

    func stream(_ turn: ChatTurn) -> AsyncThrowingStream<ChatChunk, Error> {
        turns.append(turn)
        let reply = reply(turn)
        return AsyncThrowingStream { continuation in
            Task {
                for chunk in reply.chunks {
                    if reply.gap != .zero { try? await Task.sleep(for: reply.gap) }
                    continuation.yield(chunk)
                }
                continuation.finish(throwing: reply.error)
            }
        }
    }

    func reset() { resets += 1 }
    func prewarm(for persona: ChatPersona) { prewarms += 1 }
}

struct FakeAssistantSystem: AssistantSystem {
    var apple: AppleAvailability = .available
    var privateCloud: PrivateCloudState = .unsupported
    var ready: Set<AssistantProvider> = []
    var onDeviceTokens = 4_096
}

/// Counts how often the router asks the model its size.
@MainActor
private final class CountingSystem: AssistantSystem {
    var apple: AppleAvailability = .available
    var privateCloud: PrivateCloudState = .unsupported
    var ready: Set<AssistantProvider> = []
    private(set) var sizeAsked = 0
    var onDeviceTokens: Int { sizeAsked += 1; return 4_096 }
}

/// The badge's route is worked out on every redraw of the chat; asking the
/// on-device model its context size costs about 14 ms, and it is of no use
/// with no message to fit.
@MainActor
struct AssistantRouteCostTests {
    @Test func theRouteBeforeAMessageNeverAsksTheModelItsSize() {
        let system = CountingSystem()
        let service = AssistantService(apple: FakeChatEngine(), claude: FakeChatEngine(), codex: FakeChatEngine(), system: system)
        for _ in 0..<5 { _ = service.nextRoute }
        #expect(system.sizeAsked == 0)
    }
}

/// A chat turn: routed, streamed into the chat a beat at a time, named, and
/// emoted. The engines are fakes; no model runs.
@MainActor
@Suite(.serialized)
struct AssistantServiceTests {

    /// Each test starts from an empty chat on Auto, and leaves the shared state as it found it.
    @MainActor private final class Scene {
        let state = IslandState.shared
        let apple: FakeChatEngine
        let claude: FakeChatEngine
        let codex: FakeChatEngine
        let service: AssistantService
        private(set) var emotes: [BotEmote] = []
        private let saved: ([ChatMessage], PromptContext?, Bool, String?, AssistantEngine?, AssistantPreference, Bool, BotState?)
        private let savedMode: NotchChat.Mode

        init(apple: FakeChatEngine = FakeChatEngine(), claude: FakeChatEngine = FakeChatEngine(),
             codex: FakeChatEngine = FakeChatEngine(), system: FakeAssistantSystem = FakeAssistantSystem()) {
            saved = (state.chatHistory, state.promptContext, state.chatWaiting, state.chatError, state.chatAskOther,
                     state.assistantEngine, state.usePrivateCloud, state.stateOverride)
            state.chatHistory = []
            state.promptContext = nil
            state.chatWaiting = false
            state.chatError = nil
            state.chatAskOther = nil
            state.assistantEngine = .auto
            state.usePrivateCloud = true
            savedMode = state.chatMode
            state.chatMode = .ask
            self.apple = apple
            self.claude = claude
            self.codex = codex
            var emoted: (BotEmote) -> Void = { _ in }
            service = AssistantService(state: state, apple: apple, claude: claude, codex: codex, system: system,
                                       emote: { emoted($0) })
            emoted = { [unowned self] in self.emotes.append($0) }
        }

        func restore() {
            (state.chatHistory, state.promptContext, state.chatWaiting, state.chatError, state.chatAskOther,
             state.assistantEngine, state.usePrivateCloud, state.stateOverride) = saved
            state.chatMode = savedMode
        }

        /// A read the test scripts: what it was asked for, and what it lands.
        func reads(_ landing: PromptContext?, gate: Gate? = nil) -> Reads {
            let reads = Reads()
            service.readPointed = { [state] _, part in
                reads.parts.append(part)
                reads.waiting.append(state.chatWaiting)
                if let gate { await gate.wait() }
                if let landing { state.promptContext = landing }
            }
            return reads
        }
    }

    @MainActor final class Reads {
        var parts: [ReadWindowTool.Part] = []
        /// Whether the chat waited while each read ran.
        var waiting: [Bool] = []
    }

    /// Holds a read until the test lets it go.
    @MainActor final class Gate {
        private var continuation: CheckedContinuation<Void, Never>?
        private var open = false
        var held: Bool { continuation != nil }
        func wait() async {
            guard !open else { return }
            await withCheckedContinuation { continuation = $0 }
        }
        func release() {
            open = true
            continuation?.resume()
            continuation = nil
        }
    }

    // MARK: - Streaming

    /// Every piece used to be a change of `chatHistory`: the island re-read
    /// the whole chat for each. They land once a beat.
    @Test func aStreamedReplyLandsInBeats() async {
        let pieces = (1...200).map { ChatChunk(text: String(repeating: "w ", count: $0)) }
        let scene = Scene(apple: FakeChatEngine { _ in .init(chunks: pieces + [ChatChunk(text: pieces.last!.text, mood: .laugh)],
                                                              gap: .milliseconds(1)) })
        defer { scene.restore() }
        let counter = ChatChangeCounter()
        counter.watch(scene.state)
        let start = Date()
        await scene.service.send("tell me")
        let beats = Date().timeIntervalSince(start) / AssistantService.streamBeat

        #expect(scene.state.chatHistory.map(\.role) == [.user, .assistant])
        #expect(scene.state.chatHistory.last?.content == pieces.last!.text.trimmingCharacters(in: .whitespacesAndNewlines))
        #expect(counter.changes <= Int(beats) + 3, "200 pieces over \(Int(beats)) beats: \(counter.changes) changes")
        #expect(!scene.state.chatWaiting)
        #expect(scene.state.chatHistory.last?.isStreaming == false)
        #expect(scene.emotes == [.laugh])
        #expect(AssistantService.streamBeat == 1.0 / 30)
    }

    @Test func aReplyWithNoMoodIsHappy() async {
        let scene = Scene()
        defer { scene.restore() }
        await scene.service.send("hi")
        #expect(scene.emotes == [.happy])
        #expect(scene.state.stateOverride == nil)
    }

    // MARK: - Which engine, named

    @Test func eachReplyNamesItsEngine() async {
        let scene = Scene(system: FakeAssistantSystem(ready: [.claude]))
        defer { scene.restore() }
        await scene.service.send("hi")
        #expect(scene.state.chatHistory.last?.engine == .onDevice)
        #expect(scene.apple.turns.map(\.engine) == [.onDevice])
        #expect(scene.claude.turns.isEmpty, "Auto prefers Apple, key or not")

        scene.state.assistantEngine = .claude
        await scene.service.send("again")
        #expect(scene.state.chatHistory.last?.engine == .claude)
    }

    /// The window or file in view goes with the turn; the engine sends it once.
    @Test func theContextGoesWithTheTurn() async {
        let scene = Scene()
        defer { scene.restore() }
        scene.state.promptContext = .window(appName: "Safari", title: "Swift", url: nil)
        await scene.service.send("what is this?")
        #expect(scene.apple.turns.first?.context == .window(appName: "Safari", title: "Swift", url: nil))
        #expect(scene.apple.turns.first?.query == "what is this?")
    }

    /// A window's text reaches Claude only when the user chose Claude, or
    /// asked it ("Ask Claude"). In Auto with Apple off, Claude answers
    /// with the window's name and title, not its text, and the chip says so.
    @Test func aWindowsTextGoesToClaudeOnlyWhenChosen() async {
        let page = WindowText(appName: "Safari", bundleId: "com.apple.Safari", kind: .page, text: "Private page text.")
        let read = PromptContext.window(appName: "Safari", title: "Inbox", url: nil, text: page)
        let bare = PromptContext.window(appName: "Safari", title: "Inbox", url: nil)
        let scene = Scene(system: FakeAssistantSystem(apple: .unavailable(.appleIntelligenceNotEnabled), ready: [.claude]))
        defer { scene.restore() }
        scene.state.promptContext = read
        #expect(scene.service.nextRoute.engine == .claude, "Auto with Apple off: Claude")
        #expect(AssistantService.withheldNote(read, next: .claude, preference: .auto) == AssistantService.textWithheld)
        await scene.service.send("summarize this page")
        #expect(scene.claude.turns.last?.context == bare, "the text stays on the Mac")

        scene.state.assistantEngine = .claude
        #expect(AssistantService.withheldNote(read, next: .claude, preference: .claude) == nil)
        await scene.service.send("and again")
        #expect(scene.claude.turns.last?.context == read, "chosen: Claude gets it")

        // Apple answers with it; a window with no text read has nothing to hold back.
        #expect(AssistantService.withheldNote(read, next: .onDevice, preference: .auto) == nil)
        #expect(AssistantService.withheldNote(bare, next: .claude, preference: .auto) == nil)
    }

    /// Codex answers like Claude: its own engine, named on the reply, and a
    /// window's text only when the user chose it.
    @Test func codexAnswersOnItsOwnEngineAndKeepsTheSameRules() async {
        let page = WindowText(appName: "Safari", bundleId: "com.apple.Safari", kind: .page, text: "Private page text.")
        let read = PromptContext.window(appName: "Safari", title: "Inbox", url: nil, text: page)
        let bare = PromptContext.window(appName: "Safari", title: "Inbox", url: nil)
        let scene = Scene(system: FakeAssistantSystem(apple: .unavailable(.appleIntelligenceNotEnabled), ready: [.codex]))
        defer { scene.restore() }
        scene.state.promptContext = read
        #expect(scene.service.nextRoute.engine == .codex)
        await scene.service.send("summarize this page")
        #expect(scene.codex.turns.last?.context == bare, "Auto falling back to Codex: the text stays on the Mac")
        #expect(scene.claude.turns.isEmpty)
        #expect(scene.state.chatHistory.last?.engine == .codex)

        scene.state.assistantEngine = .codex
        await scene.service.send("and again")
        #expect(scene.codex.turns.last?.context == read, "chosen: Codex gets it")
    }

    /// With only Codex set up, a refusal offers Codex.
    @Test func aRefusalOffersCodexWhenOnlyCodexIsReady() async {
        let apple = FakeChatEngine { _ in .init(chunks: [], error: ChatEngineError.refused) }
        let scene = Scene(apple: apple, system: FakeAssistantSystem(ready: [.codex]))
        defer { scene.restore() }
        await scene.service.send("something")
        #expect(scene.state.chatAskOther == .codex)
        await scene.service.askOther()
        #expect(scene.codex.turns.map(\.query) == ["something"])
    }

    /// "Ask Claude" is the user asking for Claude: the window's text goes.
    @Test func askClaudeSendsTheWindowsText() async {
        let page = WindowText(appName: "Safari", bundleId: "com.apple.Safari", kind: .page, text: "Page text.")
        let read = PromptContext.window(appName: "Safari", title: "Inbox", url: nil, text: page)
        let apple = FakeChatEngine { _ in .init(chunks: [], error: ChatEngineError.refused) }
        let scene = Scene(apple: apple, system: FakeAssistantSystem(ready: [.claude]))
        defer { scene.restore() }
        scene.state.promptContext = read
        await scene.service.send("what does this say?")
        await scene.service.askOther()
        #expect(scene.claude.turns.first?.context == read)
    }

    /// Private Cloud spent mid-turn: the same question, again, on the Mac, and a line saying so.
    @Test func aSpentQuotaRetriesOnTheMac() async {
        let reset = Date(timeIntervalSince1970: 1_800_000_000)
        let apple = FakeChatEngine { turn in
            turn.engine == .privateCloud
                ? .init(chunks: [ChatChunk(text: "Par")], error: ChatEngineError.privateCloudQuota(resetDate: reset))
                : .init(chunks: [ChatChunk(text: "Done on the Mac.")])
        }
        let scene = Scene(apple: apple, system: FakeAssistantSystem(privateCloud: .available(quotaReached: false, resetDate: nil)))
        defer { scene.restore() }
        await scene.service.send(String(repeating: "long ", count: 2_000))

        #expect(apple.turns.map(\.engine) == [.privateCloud, .onDevice])
        #expect(apple.turns[0].query == apple.turns[1].query)
        let reply = scene.state.chatHistory.last
        #expect(reply?.content == "Done on the Mac.")
        #expect(reply?.engine == .onDevice)
        #expect(reply?.notice == AssistantNotice.privateCloudQuota(resetDate: reset).message)
        #expect(scene.state.chatError == nil)
    }

    /// Not approved yet, or out of reach: the Mac answers, without a word.
    @Test func privateCloudOutOfReachFallsBackQuietly() async {
        let apple = FakeChatEngine { turn in
            turn.engine == .privateCloud ? .init(chunks: [], error: ChatEngineError.privateCloudUnavailable)
                                         : .init(chunks: [ChatChunk(text: "Here.")])
        }
        let scene = Scene(apple: apple, system: FakeAssistantSystem(privateCloud: .available(quotaReached: false, resetDate: nil)))
        defer { scene.restore() }
        await scene.service.send(String(repeating: "long ", count: 2_000))
        #expect(scene.state.chatHistory.last?.engine == .onDevice)
        #expect(scene.state.chatHistory.last?.notice == nil)
    }

    // MARK: - When Apple will not answer

    @Test func aRefusalOffersClaudeWhenThereIsAKey() async {
        let apple = FakeChatEngine { _ in .init(chunks: [], error: ChatEngineError.refused) }
        let scene = Scene(apple: apple, system: FakeAssistantSystem(ready: [.claude]))
        defer { scene.restore() }
        await scene.service.send("something")

        #expect(scene.state.chatError == ChatEngineError.refused.localizedDescription)
        #expect(scene.state.chatAskOther == .claude)
        #expect(scene.state.chatHistory.map(\.role) == [.user], "nothing half-said is left")
        #expect(scene.claude.turns.isEmpty, "never sent to Claude by itself")
        #expect(!scene.state.chatWaiting)
    }

    @Test func aPDFOnAppleOffersNothingWithoutAKey() async {
        let apple = FakeChatEngine { _ in .init(chunks: [], error: ChatEngineError.needsClaude) }
        let scene = Scene(apple: apple)
        defer { scene.restore() }
        await scene.service.send("read it")
        #expect(scene.state.chatError == ChatEngineError.needsClaude.localizedDescription)
        #expect(scene.state.chatAskOther == nil)
    }

    /// "Ask Claude" sends the question that went unanswered, to Claude only.
    @Test func askClaudeResendsThatQuestion() async {
        let apple = FakeChatEngine { _ in .init(chunks: [], error: ChatEngineError.needsClaude) }
        let scene = Scene(apple: apple, system: FakeAssistantSystem(ready: [.claude]))
        defer { scene.restore() }
        scene.state.promptContext = .file(name: "a.pdf", fileURL: nil)
        await scene.service.send("read it")
        await scene.service.askOther()

        #expect(scene.claude.turns.map(\.query) == ["read it"])
        #expect(scene.claude.turns.first?.context == .file(name: "a.pdf", fileURL: nil))
        #expect(scene.claude.turns.first?.engine == .claude)
        #expect(apple.turns.count == 1)
        #expect(scene.state.chatHistory.map(\.role) == [.user, .assistant], "the question is not asked twice")
        #expect(scene.state.chatHistory.last?.engine == .claude)
        #expect(scene.state.chatError == nil && scene.state.chatAskOther == nil)
    }

    @Test func nothingToRouteToSaysWhy() async {
        let scene = Scene(system: FakeAssistantSystem(apple: .unavailable(.appleIntelligenceNotEnabled)))
        defer { scene.restore() }
        await scene.service.send("hi")
        #expect(scene.state.chatError == AssistantUnavailable.apple(.appleIntelligenceNotEnabled).message)
        #expect(scene.apple.turns.isEmpty && scene.claude.turns.isEmpty)
        #expect(!scene.state.chatWaiting)
    }

    // MARK: - What "this" reads

    private static let page = WindowText(appName: "Safari", bundleId: "com.apple.Safari", kind: .page,
                                         text: String(repeating: "A long page about Swift. ", count: 1_000))
    private static let readPage = PromptContext.window(appName: "Safari", title: "Guide", url: "https://swift.org", text: page)

    /// "Explain this file" with a file dropped: the file is what "this" is.
    /// The window in front is never read for it, nor sent in its place —
    /// to Claude chosen least of all.
    @Test func aDroppedFileIsNeverSwappedForTheWindow() async {
        let scene = Scene(system: FakeAssistantSystem(ready: [.claude]))
        defer { scene.restore() }
        let file = PromptContext.file(name: "notes.txt", fileURL: nil)
        scene.state.promptContext = file
        scene.state.assistantEngine = .claude
        let reads = scene.reads(Self.readPage)
        await scene.service.send("Explain this file", routeActions: false)
        #expect(reads.parts.isEmpty, "nothing read")
        #expect(scene.claude.turns.last?.context == file && scene.state.promptContext == file)

        scene.state.assistantEngine = .auto
        await scene.service.send("and this one?", routeActions: false)
        #expect(reads.parts.isEmpty && scene.apple.turns.last?.context == file, "nor on Apple's")
    }

    /// "this" on Apple is read before the route is chosen: a page too long
    /// for the Mac goes to Private Cloud whole, and the footer says why,
    /// instead of the Mac answering from a cut of it.
    @Test func thisIsReadBeforeTheRouteSoPrivateCloudCanTakeIt() async {
        let scene = Scene(system: FakeAssistantSystem(privateCloud: .available(quotaReached: false, resetDate: nil)))
        defer { scene.restore() }
        scene.state.promptContext = .window(appName: "Safari", title: "Guide", url: "https://swift.org")
        let reads = scene.reads(Self.readPage)
        await scene.service.send("summarize this page", routeActions: false)
        #expect(reads.parts == [.whole])
        #expect(scene.apple.turns.map(\.engine) == [.privateCloud])
        #expect(scene.apple.turns.first?.context == Self.readPage)
        let reply = try! #require(scene.state.chatHistory.last)
        #expect(NotchChat.footer(engine: reply.engine!, seconds: nil, saw: reply.saw) == "Apple Private Cloud · the page didn't fit on the Mac")
    }

    /// While "this" is read, the chat waits: Send, ⏎ and ⌘N with it, so a
    /// second message is not sent over the first, nor a new chat started
    /// for its reply to land in.
    @Test func theChatWaitsWhileThisIsRead() async {
        let scene = Scene(system: FakeAssistantSystem(ready: [.claude]))
        defer { scene.restore() }
        scene.state.assistantEngine = .claude
        let gate = Gate()
        let reads = scene.reads(nil, gate: gate)
        let first = Task { await scene.service.send("what does this say?", routeActions: false) }
        for _ in 0..<1_000 where !gate.held { await Task.yield() }
        #expect(scene.state.chatWaiting && scene.state.stateOverride == .thinking)
        await scene.service.send("and again", routeActions: false)
        scene.state.newChat()
        #expect(scene.state.chatHistory.map(\.content) == ["what does this say?"], "neither sent nor started over")
        gate.release()
        await first.value
        #expect(reads.waiting == [true])
        #expect(scene.claude.turns.map(\.query) == ["what does this say?"])
    }

    /// Auto handing the message to Claude or Codex reads nothing: they would
    /// get the window's name alone. Chosen, they get what "this" reads.
    @Test func autoFallingBackReadsNothing() async {
        let scene = Scene(system: FakeAssistantSystem(apple: .unavailable(.appleIntelligenceNotEnabled), ready: [.claude]))
        defer { scene.restore() }
        let reads = scene.reads(Self.readPage)
        await scene.service.send("summarize this", routeActions: false)
        #expect(reads.parts.isEmpty && scene.claude.turns.count == 1)
        scene.state.assistantEngine = .claude
        await scene.service.send("summarize this", routeActions: false)
        #expect(reads.parts == [.whole] && scene.claude.turns.last?.context == Self.readPage)
    }

    /// "explain this selection" asks for the selection alone, so the rest of
    /// the window never goes for it.
    @Test func aSelectionIsReadAsTheSelection() async {
        let scene = Scene(system: FakeAssistantSystem(ready: [.claude]))
        defer { scene.restore() }
        scene.state.assistantEngine = .claude
        let reads = scene.reads(nil)
        await scene.service.send("explain this selection", routeActions: false)
        #expect(reads.parts == [.selection])
    }

    /// An answer from Claude or Codex has no Inbox rows under it: only
    /// Apple's lunaStatus told it Luna's state.
    @Test func onlyApplesAnswersAboutLunaShowTheRows() async {
        let scene = Scene(system: FakeAssistantSystem(ready: [.claude]))
        defer { scene.restore() }
        await scene.service.send("What's waiting on me?", routeActions: false, about: .everything)
        let reply = try! #require(scene.state.chatHistory.last)
        #expect(reply.about == .everything)
        await scene.service.retry(reply.id)
        #expect(scene.state.chatHistory.last?.engine == .claude && scene.state.chatHistory.last?.about == nil)
    }

    // MARK: - Luna Actions

    /// What the hook was offered, and what it answers.
    @MainActor private final class Offered {
        var messages: [String] = []
    }

    /// In Do, every typed message goes to Luna Actions first: an action they
    /// take is not the chat's, a question goes on to the chat as before.
    @Test func everyTypedMessageIsOfferedToAskFirst() async {
        let scene = Scene()
        defer { scene.restore() }
        scene.state.chatMode = .do
        let offered = Offered()
        scene.service.actions = { offered.messages.append($0); return $0.hasPrefix("put") }
        await scene.service.send("put Safari on the left")
        #expect(scene.state.chatHistory.isEmpty && scene.apple.turns.isEmpty)
        await scene.service.send("what is a monad?")
        #expect(offered.messages == ["put Safari on the left", "what is a monad?"])
        #expect(scene.state.chatHistory.map(\.role) == [.user, .assistant])
        #expect(scene.apple.turns.map(\.query) == ["what is a monad?"])
    }

    /// While Ask reads a typed message the chat waits, and a second message
    /// is not sent over it (the field keeps it, as it does while a reply
    /// comes). On a fresh chat the message is not in it yet: there it grew
    /// the island to the session's height on its way to Ask's; in a
    /// conversation going, it shows. One Ask takes leaves the transcript.
    @Test func aMessageBeingUnderstoodWaitsAndShowsOnlyInAConversation() async {
        let scene = Scene()
        defer { scene.restore() }
        scene.state.chatMode = .do
        let offered = Offered()
        var release: CheckedContinuation<Void, Never>?
        var seen: (history: [String], waiting: Bool)?
        scene.service.actions = { query in
            offered.messages.append(query)
            seen = (scene.state.chatHistory.map(\.content), scene.state.chatWaiting)
            await withCheckedContinuation { release = $0 }
            return !query.hasPrefix("what")
        }
        let first = Task { await scene.service.send("put Safari on the left") }
        for _ in 0..<1_000 where release == nil { await Task.yield() }
        #expect(seen?.history == [] && seen?.waiting == true, "fresh: not in the chat while Ask reads it")
        await scene.service.send("and Mail on the right")
        #expect(offered.messages == ["put Safari on the left"], "the second waits for the first")
        release?.resume()
        await first.value
        #expect(scene.state.chatHistory.isEmpty && !scene.state.chatWaiting, "Ask took it")
        #expect(scene.apple.turns.isEmpty)

        // A question Ask hands back is in the chat, in its place.
        release = nil
        let question = Task { await scene.service.send("what is a monad?") }
        for _ in 0..<1_000 where release == nil { await Task.yield() }
        release?.resume()
        await question.value
        #expect(scene.state.chatHistory.map(\.content) == ["what is a monad?", "Hi."])

        // Going: the next message shows while Ask reads it.
        release = nil
        let going = Task { await scene.service.send("put Mail on the right") }
        for _ in 0..<1_000 where release == nil { await Task.yield() }
        #expect(seen?.history.last == "put Mail on the right")
        release?.resume()
        await going.value
        #expect(scene.state.chatHistory.map(\.content) == ["what is a monad?", "Hi."])
    }

    /// A reply landing while Ask holds the island leaves it there: the
    /// chat's answer waits in the chat.
    @Test func aReplyDoesNotTakeTheIslandFromAsk() async {
        let scene = Scene()
        defer { scene.restore() }
        let view = scene.state.view
        defer { scene.state.setView(view) }
        scene.state.setView(.ask)
        scene.service.askHoldsIsland = { true }
        await scene.service.send("what is a monad?", routeActions: false)
        #expect(scene.state.view == .ask && scene.state.chatHistory.map(\.role) == [.user, .assistant])
        scene.service.askHoldsIsland = { false }
        await scene.service.send("and a functor?", routeActions: false)
        #expect(scene.state.view == .conversation, "the chat, grown to the session's height")
    }

    /// A question Ask hands back is sent without being offered again.
    @Test func aMessageAskHandsBackIsNotOfferedAgain() async {
        let scene = Scene()
        defer { scene.restore() }
        let offered = Offered()
        scene.service.actions = { offered.messages.append($0); return true }
        await scene.service.send("what's on my calendar?", routeActions: false)
        #expect(offered.messages.isEmpty)
        #expect(scene.apple.turns.map(\.query) == ["what's on my calendar?"])
    }

    /// With no engine there is no one to understand it: the chat says why.
    @Test func nothingToRouteToOffersNothingToAsk() async {
        let scene = Scene(system: FakeAssistantSystem(apple: .unavailable(.appleIntelligenceNotEnabled)))
        defer { scene.restore() }
        scene.state.chatMode = .do
        let offered = Offered()
        scene.service.actions = { offered.messages.append($0); return true }
        await scene.service.send("put Safari on the left")
        #expect(offered.messages.isEmpty)
        #expect(scene.state.chatError == AssistantUnavailable.apple(.appleIntelligenceNotEnabled).message)
    }

    // MARK: - Ask: an action is a DO line first

    @MainActor private final class Shown {
        var words: [String] = []
    }

    /// In Ask, an action is not done: it waits in the chat as a DO line,
    /// and only Show me hands its words to Luna Actions. No engine answers it.
    @Test func inAskAnActionWaitsAsADoLine() async {
        let scene = Scene()
        defer { scene.restore() }
        let shown = Shown()
        let offer = NotchChat.Offer(words: "put Safari left and Xcode right", phrase: "that's moving windows")
        scene.service.offer = { $0.hasPrefix("put") ? .offer(offer) : .question }
        scene.service.actions = { _ in Issue.record("Do's path in Ask"); return true }
        scene.service.showOffer = { shown.words.append($0) }
        await scene.service.send("put Safari left and Xcode right")
        #expect(scene.state.chatHistory.map(\.role) == [.user, .assistant])
        #expect(scene.state.chatHistory.last?.offer == offer && scene.apple.turns.isEmpty)
        #expect(shown.words.isEmpty, "nothing handed over before Show me")
        await scene.service.show(offer)
        #expect(shown.words == [offer.words])
        await scene.service.send("what is a monad?")
        #expect(scene.apple.turns.map(\.query) == ["what is a monad?"])
    }

    /// A request Luna never does is refused in Ask's own view: not the chat's.
    @Test func inAskARefusalIsAsks() async {
        let scene = Scene()
        defer { scene.restore() }
        scene.service.offer = { _ in .taken }
        await scene.service.send("approve that request")
        #expect(scene.state.chatHistory.isEmpty && scene.apple.turns.isEmpty)
    }

    // MARK: - Under every reply

    /// A reply says how long it took; a suggestion's says what of Luna it
    /// told, and so does lunaStatus told during the turn.
    @Test func aReplyKnowsItsTimeAndWhatItTold() async {
        let scene = Scene()
        defer { scene.restore() }
        await scene.service.send("What's waiting on me?", routeActions: false, about: .everything)
        #expect(scene.state.chatHistory.last?.about == .everything)
        #expect((scene.state.chatHistory.last?.seconds ?? -1) >= 0)
        let told = Scene(apple: FakeChatEngine { _ in .init(chunks: [ChatChunk(text: "Two sessions wait.")]) })
        defer { told.restore() }
        told.apple.reply = { [unowned service = told.service] _ in
            service.told(.sessions)
            return .init(chunks: [ChatChunk(text: "Two sessions wait.")])
        }
        await told.service.send("anything for me?")
        #expect(told.state.chatHistory.last?.about == .sessions)
        await told.service.send("and pull requests?")
        #expect(told.state.chatHistory.last?.about == .sessions, "told again, tagged again")
    }

    /// "Ask Claude ↻" asks the reply's question again on Claude, and the user
    /// asked: the window's text goes with it, as `claudeAsked` says.
    @Test func askingAnotherEngineSendsWhatTheUserAsked() async {
        let scene = Scene(system: FakeAssistantSystem(ready: [.claude]))
        defer { scene.restore() }
        let text = WindowText(appName: "Safari", bundleId: "com.apple.Safari", kind: .page, text: "Swift 6 migration")
        scene.state.promptContext = .window(appName: "Safari", title: "Guide", url: "https://swift.org", text: text)
        await scene.service.send("what in this do we still need?", routeActions: false)
        let reply = try! #require(scene.state.chatHistory.last)
        #expect(reply.engine == .onDevice && scene.service.other(than: .onDevice) == .claude)
        await scene.service.retry(reply.id)
        #expect(scene.claude.turns.map(\.query) == ["what in this do we still need?"])
        #expect(scene.claude.turns.first?.context == scene.state.promptContext, "asked: the text goes")
        #expect(scene.state.chatHistory.last?.engine == .claude)
        #expect(scene.state.chatHistory.last?.saw == .whole(.page))
    }

    /// Auto falling back to Claude sends the app and title alone, and the footer says so.
    @Test func autoFallingBackSeesTheNameOnly() async {
        let scene = Scene(system: FakeAssistantSystem(apple: .unavailable(.deviceNotEligible), ready: [.claude]))
        defer { scene.restore() }
        let text = WindowText(appName: "Notes", bundleId: "com.apple.Notes", kind: .document, text: "secret plans")
        scene.state.promptContext = .window(appName: "Notes", title: "Plans", url: nil, text: text)
        await scene.service.send("summarize", routeActions: false)
        #expect(scene.claude.turns.first?.context == .window(appName: "Notes", title: "Plans", url: nil))
        let reply = try! #require(scene.state.chatHistory.last)
        #expect(NotchChat.footer(engine: reply.engine!, seconds: nil, saw: reply.saw) == "Claude · saw the app and title only")
    }

    // MARK: - A new chat, and the first open

    @Test func aNewChatResetsEveryEngine() {
        let scene = Scene()
        defer { scene.restore() }
        scene.service.resetConversations()
        #expect(scene.apple.resets == 1 && scene.claude.resets == 1 && scene.codex.resets == 1)
    }

    /// The Chat tab coming into view readies the on-device model; nothing else does.
    @Test func theChatTabPrewarmsTheMacOnly() {
        let scene = Scene()
        defer { scene.restore() }
        scene.service.prewarm()
        #expect(scene.apple.prewarms == 1 && scene.claude.prewarms == 0)

        scene.state.assistantEngine = .claude
        scene.service.prewarm()
        #expect(scene.apple.prewarms == 1, "Claude is chosen: the Mac's model is left alone")
    }

    /// What the badge says before anything is sent.
    @Test func theNextRouteIsKnownBeforeSending() {
        let scene = Scene(system: FakeAssistantSystem(apple: .unavailable(.deviceNotEligible), ready: [.claude]))
        defer { scene.restore() }
        #expect(scene.service.nextRoute == .engine(.claude, notice: nil))
    }
}

/// Counts the changes of `chatHistory` SwiftUI would see.
@MainActor
final class ChatChangeCounter {
    private(set) var changes = 0
    func watch(_ state: IslandState) {
        withObservationTracking { _ = state.chatHistory } onChange: {
            Task { @MainActor [weak self] in self?.changes += 1; self?.watch(state) }
        }
    }
}
