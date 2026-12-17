import Testing
import AppKit
import CoreGraphics
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The Ask flow end to end, on fakes: a request is understood, asked about,
/// shown and only then carried out. No model, window, microphone or panel.
@MainActor
struct AskControllerTests {

    /// Answers each request with the next of its replies, or throws.
    final class Model: RequestModel {
        var replies: [LunaRequest]
        var error: Error?
        private(set) var heard: [String] = []
        private(set) var vocabulary: RequestVocabulary?
        init(_ r: LunaRequest...) { replies = r }
        func understand(_ u: String, vocabulary: RequestVocabulary) async throws -> LunaRequest {
            heard.append(u)
            self.vocabulary = vocabulary
            if let error { throw error }
            return replies.removeFirst()
        }
    }

    final class Footprints: FootprintShowing {
        var shown: [PlanFootprints.Footprint] = []
        var hides = 0
        func show(_ f: [PlanFootprints.Footprint]) { shown = f }
        func hide() { shown = []; hides += 1 }
    }

    @MainActor final class Island {
        var heights: [AskFlow.Height] = [], closed = 0, taken = 0, released: [Int] = []
        var lost: (@MainActor () -> Void)?
        /// Whether the island's panel has the keyboard: the chat is where the user is.
        var isKey = true
        /// Whether the island shows Chat: ⌃⌥A then dictates into its field.
        var chatShows = false
        var hooks: AskController.Island {
            .init(show: { self.heights.append($0) }, close: { self.closed += 1 },
                  takeKeys: { _, lost in self.taken += 1; self.lost = lost; return self.taken },
                  releaseKeys: { self.released.append($0) }, hasKeyboard: { self.isKey },
                  chatShows: { self.chatShows })
        }
    }

    /// A clock that moves a second each time it is read, so a preview has
    /// always been seen long enough for ⏎; tests of the wait set it by hand.
    @MainActor final class Clock {
        var now = Date(timeIntervalSince1970: 0)
        var step: TimeInterval = 1
        func read() -> Date { now += step; return now }
    }

    @MainActor final class Chat {
        var asked: [String] = []
    }

    func controller(_ model: RequestModel?, hands: ActionRunnerTests.Hands = .init(), footprints: Footprints = .init(),
                    island: Island = .init(), source: AskVoiceTests.Source = .init(), chat: Chat = .init(),
                    world: WorldSnapshot = RequestPlannerTests().world, clock: Clock = Clock(),
                    pause: @escaping @MainActor () async -> Void = {},
                    capSleep: (@Sendable (TimeInterval) async -> Void)? = nil) -> AskController {
        AskController(model: { model }, world: { world }, hands: hands, footprints: footprints,
                      // The cap's own sleep: no take here lasts five minutes.
                      voice: capSleep.map { AskVoice(source: source, isBusy: { false }, sleep: $0) }
                          ?? AskVoice(source: source, isBusy: { false }),
                      island: island.hooks, chat: { chat.asked.append($0) }, pause: pause, now: { clock.read() })
    }

    // MARK: - Ask, show, then do

    @Test func askShowThenDo() async {
        let hands = ActionRunnerTests.Hands(), fp = Footprints(), island = Island()
        let model = Model(LunaRequest(intent: .arrange))
        let ask = controller(model, hands: hands, footprints: fp, island: island)
        #expect(await ask.handle("arrange my windows"))
        guard case .asking(let q) = ask.phase else { Issue.record("\(ask.phase)"); return }
        #expect(q.options.count == 4 && island.heights.last == .read)
        #expect(model.vocabulary == RequestVocabulary(apps: ["Safari", "Xcode", "Mail"], desks: ["Writing"]))
        await ask.answer(q.options[2])
        guard case .preview(let plan, let others) = ask.phase else { Issue.record("\(ask.phase)"); return }
        #expect(plan.moves.count == 2 && fp.shown.map(\.label) == ["Safari", "Xcode"])
        #expect(fp.shown.map(\.rect) == plan.moves.map(\.to))
        #expect(others, "an arrangement can be done another way")
        #expect(hands.applied.isEmpty, "nothing moves before the user confirms")
        await ask.confirm()
        #expect(hands.applied.count == 2 && fp.shown.isEmpty)
        #expect(ask.phase == .done(line: "2 windows, side by side.", undoable: true, canSave: true))
        #expect(island.heights.last == .glance)
        #expect(island.taken == 1, "the keys are taken once for the whole flow")
    }

    /// A parked app has no window on screen, but "bring back Slack" must
    /// still be able to name it: the model is offered the parked apps too.
    @Test func aParkedAppCanBeNamed() async {
        var world = RequestPlannerTests().world
        world.parked = [.init(ticket: 1, appName: "Slack"), .init(ticket: 2, appName: "Mail"), .init(ticket: 3, appName: "Slack")]
        let model = Model(LunaRequest(intent: .bringBack, apps: ["Slack"]))
        let ask = controller(model, world: world)
        await ask.handle("bring back Slack")
        #expect(model.vocabulary?.apps == ["Safari", "Xcode", "Mail", "Slack"], "on screen first, then parked, each once")
        guard case .preview(let plan, _) = ask.phase else { Issue.record("\(ask.phase)"); return }
        #expect(plan.lines == ["Slack → back", "Slack → back"])
    }

    @Test func returnConfirmsAndEscapeMovesNothing() async {
        let hands = ActionRunnerTests.Hands(), fp = Footprints(), island = Island()
        let ask = controller(Model(LunaRequest(intent: .arrange, style: .evenGrid)), hands: hands, footprints: fp, island: island)
        await ask.handle("arrange my windows in a grid")
        #expect(!fp.shown.isEmpty)
        #expect(ask.key(53, []))
        #expect(ask.phase == .idle && fp.shown.isEmpty && hands.applied.isEmpty)
        #expect(island.closed == 1 && island.released == [1])

        let again = controller(Model(LunaRequest(intent: .arrange, style: .evenGrid)), hands: hands, footprints: fp, island: island)
        await again.handle("arrange my windows in a grid")
        #expect(again.key(36, []))
        await again.settle()
        #expect(hands.applied.count == 2 && fp.shown.isEmpty)
        guard case .done = again.phase else { Issue.record("\(again.phase)"); return }
    }

    /// A held ⏎, and one as the preview appears, move nothing; the next
    /// press does.
    @Test func returnMovesNothingUntilThePreviewIsSeen() async {
        let hands = ActionRunnerTests.Hands(), clock = Clock()
        clock.step = 0
        let ask = controller(Model(LunaRequest(intent: .arrange, style: .evenGrid)), hands: hands, clock: clock)
        await ask.handle("arrange my windows in a grid")
        #expect(ask.key(36, []), "taken, so it reaches nothing else")
        clock.now += 0.1
        #expect(ask.key(36, []))
        await ask.settle()
        guard case .preview = ask.phase else { Issue.record("\(ask.phase)"); return }
        clock.now += 1
        #expect(ask.key(36, [], isRepeat: true))
        await ask.settle()
        guard case .preview = ask.phase else { Issue.record("\(ask.phase)"); return }
        #expect(hands.applied.isEmpty)
        #expect(ask.key(36, []))
        await ask.settle()
        #expect(hands.applied.count == 2)
    }

    /// A typed request whose chat the user left for their app: its preview
    /// shows, and the keys stay with that app. A held take still takes them.
    @Test func aTypedRequestLeftForAnotherAppLeavesItTheKeys() async {
        let island = Island()
        island.isKey = false
        let ask = controller(Model(LunaRequest(intent: .arrange, style: .evenGrid)), island: island)
        await ask.handle("arrange my windows in a grid")
        guard case .preview = ask.phase else { Issue.record("\(ask.phase)"); return }
        #expect(island.heights == [.read] && island.taken == 0)

        let held = Island()
        held.isKey = false
        let spoken = controller(Model(LunaRequest(intent: .arrange, style: .evenGrid)), island: held)
        spoken.voiceDown()
        #expect(held.taken == 1, "⌃⌥A is asking Luna from wherever the user is")
        await spoken.settle()
    }

    /// Another view taking the island while the windows move: the run
    /// finishes, and its done line does not take the island back.
    @Test func aRunLeftForAnotherViewDoesNotComeBack() async {
        let island = Island(), hands = ActionRunnerTests.Hands()
        var ask: AskController?
        let made = controller(Model(LunaRequest(intent: .arrange, style: .sideBySide)), hands: hands, island: island,
                              pause: { ask?.islandShows(.inbox, open: true) })
        ask = made
        await made.handle("side by side")
        #expect(made.key(36, []))
        await made.settle()
        #expect(hands.applied.count == 2, "the run finished")
        #expect(made.phase == .idle && island.heights == [.read], "nothing came back over the approval")
        #expect(made.canUndo, "⌃⌥Z still puts it back")
    }

    @Test func otherWaysAsksHowAgain() async {
        let ask = controller(Model(LunaRequest(intent: .arrange, style: .sideBySide)))
        await ask.handle("windows side by side")
        #expect(ask.key(48, []))
        guard case .asking(let q) = ask.phase else { Issue.record("\(ask.phase)"); return }
        #expect(q.title == "How should I arrange them?")
    }

    @Test func undoPutsTheGroupBackAndSaveKeepsADesk() async {
        let hands = ActionRunnerTests.Hands()
        let ask = controller(Model(LunaRequest(intent: .arrange, style: .sideBySide)), hands: hands)
        await ask.handle("side by side")
        await ask.confirm()
        await ask.saveDesk()
        #expect(hands.saved == [nil])
        #expect(ask.phase == .done(line: "Saved as Desk 2.", undoable: true, canSave: false))
        await ask.undo()
        #expect(hands.applied.count == 4, "two moves out, two back")
        #expect(ask.phase == .done(line: "Put back.", undoable: false, canSave: false))
    }

    @Test func aWindowThatWouldNotMoveIsNamed() async {
        let hands = ActionRunnerTests.Hands()
        hands.refuse = [20]
        let ask = controller(Model(LunaRequest(intent: .arrange, style: .sideBySide)), hands: hands)
        await ask.handle("side by side")
        await ask.confirm()
        #expect(ask.phase == .done(line: "2 windows, side by side. Xcode didn't move.", undoable: true, canSave: true))
    }

    /// A focus that did not begin is not said to have.
    @Test func aFocusThatDidNotBeginSaysSo() async {
        let hands = ActionRunnerTests.Hands(); hands.focusBegins = false
        let ask = controller(Model(LunaRequest(intent: .startFocus)), hands: hands)
        await ask.handle("focus")
        await ask.confirm()
        #expect(ask.phase == .done(line: "A focus is already running.", undoable: false, canSave: false))
    }

    // MARK: - Not an action

    /// A typed question goes back to the chat that sent it.
    @Test func aTypedQuestionIsTheChats() async {
        let chat = Chat(), island = Island()
        let ask = controller(Model(LunaRequest(intent: .question)), island: island, chat: chat)
        #expect(await ask.handle("what's on my calendar?") == false)
        #expect(ask.phase == .idle && chat.asked.isEmpty && island.heights.isEmpty && island.taken == 0)
    }

    /// ⌃⌥A while a typed message was being read: the take is Ask's now,
    /// and what was typed goes back to the chat to be answered.
    @Test func aTypedMessageOvertakenByATakeIsTheChats() async {
        let model = HeldModel()
        let ask = controller(model)
        let typed = Task { await ask.handle("put Safari on the left") }
        await until { model.holding }
        ask.voiceDown()
        model.release()
        #expect(await typed.value == false, "the chat answers it")
        #expect(ask.phase == .listening(settled: "", volatile: ""))
        await ask.settle()
    }

    /// A spoken one is handed to the chat.
    @Test func aSpokenQuestionGoesToTheChat() async {
        let chat = Chat(), source = AskVoiceTests.Source()
        source.take = SpokenTake(text: "what's on my calendar?", words: [], seconds: 1.2)
        let ask = controller(Model(LunaRequest(intent: .question)), source: source, chat: chat)
        ask.voiceDown()
        await ask.settle()
        #expect(ask.phase == .listening(settled: "", volatile: ""))
        ask.voiceUp()
        await ask.settle()
        #expect(chat.asked == ["what's on my calendar?"] && ask.phase == .idle)
    }

    @Test func aForbiddenRequestIsRefused() async {
        let hands = ActionRunnerTests.Hands(), island = Island()
        let ask = controller(Model(LunaRequest(intent: .forbidden, forbidden: .closeQuitDelete)), hands: hands, island: island)
        #expect(await ask.handle("quit Safari"))
        #expect(ask.phase == .refused(RequestPlanner.refusal(for: .closeQuitDelete)))
        #expect(island.heights.last == .glance && hands.applied.isEmpty)
    }

    @Test func nothingToDoSaysWhy() async {
        var world = RequestPlannerTests().world
        world.displays = [world.displays[0]]
        let ask = controller(Model(LunaRequest(intent: .otherDisplay, app: "Safari")), world: world)
        await ask.handle("move Safari to the other display")
        #expect(ask.phase == .failed("There's only one display."))
    }

    // MARK: - Failures

    @Test func noEngineSaysWhatActionsNeed() async {
        let ask = controller(nil)
        #expect(await ask.handle("arrange my windows"))
        #expect(ask.phase == .failed(AskController.needsEngine))
        #expect(AskController.needsEngine == "Luna Actions need Apple Intelligence or Claude.")
    }

    @Test func aModelErrorFailsASpokenRequest() async {
        let model = Model()
        model.error = ChatEngineError.failed("Claude couldn't read the request: offline")
        let ask = controller(model)
        ask.voiceDown()
        ask.voiceUp()
        await ask.settle()
        #expect(ask.phase == .failed("Claude couldn't read the request: offline"))
    }

    /// The chat answers what was typed even when its understanding failed.
    @Test func aModelErrorLeavesATypedMessageToTheChat() async {
        let model = Model()
        model.error = ChatEngineError.refused
        let island = Island()
        let ask = controller(model, island: island)
        #expect(await ask.handle("hello there", spoken: false) == false)
        #expect(ask.phase == .idle && island.heights.isEmpty)
    }

    // MARK: - Voice

    @Test func aTakeIsUnderstoodOnRelease() async {
        let island = Island(), source = AskVoiceTests.Source()
        let model = Model(LunaRequest(intent: .arrange, style: .evenGrid))
        let ask = controller(model, island: island, source: source)
        ask.voiceDown()
        #expect(island.heights == [.read] && island.taken == 1)
        await ask.settle()
        #expect(ask.voice.isListening && source.started == 1)
        ask.voiceUp()
        await ask.settle()
        #expect(model.heard == ["arrange my windows"] && source.stopped == 1)
        guard case .preview = ask.phase else { Issue.record("\(ask.phase)"); return }
    }

    @Test func aTapClosesTheIslandItOpened() async {
        let island = Island(), source = AskVoiceTests.Source()
        source.take = SpokenTake(text: "", words: [], seconds: 0.1)
        let ask = controller(Model(), island: island, source: source)
        ask.voiceDown()
        ask.voiceUp()
        await ask.settle()
        #expect(ask.phase == .idle && island.closed == 1 && island.released == [1])
    }

    /// A tap over Ask's own done or failed line: no empty Ask left on the
    /// island, it folds.
    @Test func aTapOverAsksLineClosesTheIsland() async {
        let island = Island(), source = AskVoiceTests.Source()
        source.take = SpokenTake(text: "", words: [], seconds: 0.1)
        var world = RequestPlannerTests().world
        world.displays = [world.displays[0]]
        let ask = controller(Model(LunaRequest(intent: .otherDisplay, app: "Safari")), island: island, source: source, world: world)
        await ask.handle("move Safari to the other display")
        #expect(ask.phase == .failed("There's only one display."))
        ask.voiceDown()
        ask.voiceUp()
        await ask.settle()
        #expect(ask.phase == .idle && island.closed == 1 && island.released == [1])
    }

    /// While Luna asks, a take answers the question it asked.
    @Test func aTakeAnswersTheQuestion() async {
        let source = AskVoiceTests.Source()
        source.take = SpokenTake(text: "side by side", words: [], seconds: 1)
        let model = Model(LunaRequest(intent: .arrange), LunaRequest(intent: .question, style: .sideBySide))
        let ask = controller(model, source: source)
        await ask.handle("arrange my windows")
        ask.voiceDown()
        ask.voiceUp()
        await ask.settle()
        guard case .preview(let plan, _) = ask.phase else { Issue.record("\(ask.phase)"); return }
        #expect(plan.done == "2 windows, side by side.")
    }

    /// A tap while Luna asks leaves the question as it was.
    @Test func aTapWhileAskingKeepsTheQuestion() async {
        let source = AskVoiceTests.Source(), island = Island()
        source.take = SpokenTake(text: "", words: [], seconds: 0.1)
        let ask = controller(Model(LunaRequest(intent: .arrange)), island: island, source: source)
        await ask.handle("arrange my windows")
        guard case .asking(let q) = ask.phase else { Issue.record("\(ask.phase)"); return }
        ask.voiceDown()
        ask.voiceUp()
        await ask.settle()
        #expect(ask.phase == .asking(q) && island.closed == 0)
    }

    /// A model that holds each request until `release()`: a take's
    /// understanding still under way when the next one starts.
    final class HeldModel: RequestModel {
        private(set) var heard: [String] = []
        private var held: CheckedContinuation<Void, Never>?
        var reply = LunaRequest(intent: .arrange, style: .evenGrid)
        func understand(_ u: String, vocabulary: RequestVocabulary) async throws -> LunaRequest {
            heard.append(u)
            await withCheckedContinuation { held = $0 }
            return reply
        }
        var holding: Bool { held != nil }
        func release() { held?.resume(); held = nil }
    }

    /// Yields until `done` holds. At its limit it fails the test.
    func until(_ done: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async {
        for _ in 0..<2_000 where !done() { await Task.yield() }
        if !done() { Issue.record("never happened within 2,000 yields", sourceLocation: sourceLocation) }
    }

    /// ⌃⌥A down while the last take is still being understood: the
    /// microphone opens then, not after the model answers.
    @Test func theMicOpensTheMomentTheKeyGoesDown() async {
        let source = AskVoiceTests.Source(), model = HeldModel()
        let held = controller(model, source: source)
        held.voiceDown()
        await until { held.voice.isListening && source.started == 1 }
        held.voiceUp()
        await until { model.holding }
        #expect(model.holding, "the first take is being understood")
        held.voiceDown()
        await until { source.started == 2 }
        #expect(source.started == 2 && held.voice.isListening, "the microphone is on while the key is held")
        model.release()
        await held.settle()
    }

    /// Esc while the microphone was still to open: it never stays on, and
    /// nothing it heard is acted on.
    @Test func escapeWhileTheMicIsOpeningLeavesItOff() async {
        let source = AskVoiceTests.Source(), model = HeldModel(), hands = ActionRunnerTests.Hands()
        let ask = controller(model, hands: hands, source: source)
        ask.voiceDown()
        await until { ask.voice.isListening }
        ask.voiceUp()
        await until { model.holding }
        ask.voiceDown()
        #expect(ask.key(53, []), "Esc")
        model.release()
        await ask.settle()
        await until { !ask.voice.isListening }
        #expect(!ask.voice.isListening && source.started == source.stopped)
        #expect(ask.phase == .idle && model.heard.count == 1 && hands.applied.isEmpty)
        // The key-up that follows ends nothing.
        ask.voiceUp()
        await ask.settle()
        #expect(ask.phase == .idle && model.heard.count == 1)
    }

    // MARK: - The island

    @Test func anotherViewTakingTheIslandEndsTheFlow() async {
        let fp = Footprints(), island = Island()
        let ask = controller(Model(LunaRequest(intent: .arrange, style: .evenGrid)), footprints: fp, island: island)
        await ask.handle("grid")
        #expect(ask.holdsIsland)
        ask.islandLeft()
        #expect(ask.phase == .idle && fp.shown.isEmpty && island.released == [1])
        #expect(island.closed == 0, "the island is the other view's now")
        #expect(!ask.holdsIsland)
    }

    /// The island moving on — another view, or closed — ends a flow it showed.
    @Test func theIslandShowingAnotherViewEndsTheFlow() async {
        let fp = Footprints(), island = Island()
        let ask = controller(Model(LunaRequest(intent: .arrange, style: .evenGrid)), footprints: fp, island: island)
        await ask.handle("grid")
        ask.islandShows(.ask, open: true)
        #expect(ask.holdsIsland, "its own view")
        ask.islandShows(.inbox, open: true)
        #expect(ask.phase == .idle && fp.shown.isEmpty && island.released == [1])

        let done = controller(Model(LunaRequest(intent: .arrange, style: .evenGrid)), island: island)
        await done.handle("grid")
        await done.confirm()
        done.islandShows(.askDone, open: true)
        guard case .done = done.phase else { Issue.record("\(done.phase)"); return }
        done.islandShows(.askDone, open: false)
        #expect(done.phase == .idle, "folded by the idle timer")
    }

    /// Nothing of Ask's on the island: the chat's own views pass by.
    @Test func aTypedMessageIsNotEndedByTheChatShowing() async {
        let ask = controller(Model(LunaRequest(intent: .question)))
        ask.islandShows(.prompt, open: true)
        #expect(await ask.handle("what's next?") == false)
    }

    /// The chat's mic: the take is heard in the chat's field, and only what
    /// it comes to opens Ask.
    @Test func aTakeFromTheChatStaysInTheChat() async {
        let island = Island(), chat = Chat(), source = AskVoiceTests.Source()
        source.take = SpokenTake(text: "what's next today?", words: [], seconds: 1)
        let ask = controller(Model(LunaRequest(intent: .question)), island: island, source: source, chat: chat)
        ask.voiceDown(inChat: true)
        await ask.settle()
        #expect(ask.voice.isListening && island.heights.isEmpty && island.taken == 0)
        ask.voiceUp()
        await ask.settle()
        #expect(chat.asked == ["what's next today?"] && island.closed == 0)

        // An action it comes to opens Ask on the island.
        let opened = Island()
        let arrange = controller(Model(LunaRequest(intent: .arrange)), island: opened, source: AskVoiceTests.Source())
        arrange.voiceDown(inChat: true)
        arrange.voiceUp()
        await arrange.settle()
        guard case .asking = arrange.phase else { Issue.record("\(arrange.phase)"); return }
        #expect(opened.heights == [.read])

        // The chat left mid-take: the microphone goes off, the words nowhere.
        let left = controller(Model(), source: AskVoiceTests.Source())
        left.voiceDown(inChat: true)
        await left.settle()
        left.dropTake()
        await left.settle()
        #expect(!left.voice.isListening && left.phase == .idle)
    }

    /// The chat leaving after its take came to something — a failure on
    /// the island, a plan in the notch — leaves that as it is: only a take
    /// still listening is dropped.
    @Test func theChatLeavingKeepsWhatItsTakeCameTo() async {
        let source = AskVoiceTests.Source(), island = Island()
        source.startError = ChatEngineError.failed("No microphone.")
        let failed = controller(Model(), island: island, source: source)
        failed.voiceDown(inChat: true)
        await failed.settle()
        #expect(failed.phase == .failed("No microphone."))
        failed.dropTake()
        #expect(failed.phase == .failed("No microphone."), "the failure stays on the island")

        let fp = Footprints()
        let ask = controller(Model(LunaRequest(intent: .arrange, style: .evenGrid)), footprints: fp)
        await ask.handle("arrange my windows in a grid", spoken: true)
        guard case .preview = ask.phase else { Issue.record("\(ask.phase)"); return }
        ask.dropTake()
        guard case .preview = ask.phase else { Issue.record("\(ask.phase)"); return }
        #expect(!fp.shown.isEmpty, "the footprints stay with the preview")
    }

    // MARK: - Talk to Chat

    /// The draft a talk take types into, as `AppDelegate` wires it.
    @MainActor final class Draft {
        var text: String
        init(_ text: String = "") { self.text = text }
        func wire(_ ask: AskController) { ask.dictated = { [self] in text = NotchChat.dictated($0, into: text) } }
    }

    /// Held, the key listens with Chat on the island; let go, the words are
    /// typed into Chat's field. No model is asked, nothing is sent, Ask's
    /// view never shows.
    @Test func aTalkTakeFillsTheDraftAndSendsNothing() async {
        let island = Island(), chat = Chat(), source = AskVoiceTests.Source(), model = Model()
        source.take = SpokenTake(text: "what's on today", words: [], seconds: 1)
        let ask = controller(model, island: island, source: source, chat: chat)
        let draft = Draft("so"); draft.wire(ask)
        ask.talkDown()
        await ask.settle()
        #expect(ask.voice.isListening && source.started == 1)
        #expect(ask.holdsIsland && ask.chatTakeListening, "the island stays open while the key is held")
        ask.talkUp()
        await ask.settle()
        #expect(draft.text == "so what's on today")
        #expect(model.heard.isEmpty && chat.asked.isEmpty)
        #expect(island.heights.isEmpty && island.taken == 0 && island.closed == 0)
        #expect(ask.phase == .idle && !ask.voice.isListening && source.stopped == 1 && !ask.chatTakeListening)
    }

    /// The chat's mic button does what its keys do: what was said is typed
    /// into the field, nothing sent and no Ask opened, held or clicked.
    @Test func theChatsMicTypesIntoTheFieldAndSendsNothing() async {
        let island = Island(), chat = Chat(), source = AskVoiceTests.Source(), model = Model()
        source.take = SpokenTake(text: "what's on today", words: [], seconds: 1)
        let ask = controller(model, island: island, source: source, chat: chat)
        let draft = Draft(""); draft.wire(ask)
        #expect(ask.micDown())
        ask.latchTake()
        await ask.settle()
        #expect(ask.chatTakeListening)
        ask.voiceUp()
        await ask.settle()
        #expect(draft.text == "what's on today")
        #expect(model.heard.isEmpty && chat.asked.isEmpty)
        #expect(island.heights.isEmpty && island.closed == 0)
        #expect(ask.phase == .idle && !ask.voice.isListening)
    }

    /// A tap, released before a word was heard: the draft stays as it was,
    /// and Chat stays.
    @Test func aTalkTapLeavesTheDraft() async {
        let island = Island(), source = AskVoiceTests.Source(), model = Model()
        source.take = SpokenTake(text: "", words: [], seconds: 0.1)
        let ask = controller(model, island: island, source: source)
        let draft = Draft("half typed"); draft.wire(ask)
        ask.talkDown()
        ask.talkUp()
        await ask.settle()
        #expect(draft.text == "half typed" && model.heard.isEmpty)
        #expect(ask.phase == .idle && island.closed == 0 && island.heights.isEmpty)
    }

    /// A key-up that never comes: the cap ends the take into the field, as a
    /// key-up would, and the late key-up ends nothing.
    @Test func theCapEndsATalkTakeIntoTheField() async {
        let source = AskVoiceTests.Source(), model = Model()
        source.take = SpokenTake(text: "remind me at noon", words: [], seconds: 2)
        let ask = controller(model, source: source, capSleep: { _ in })
        let draft = Draft(); draft.wire(ask)
        ask.talkDown()
        await ask.settle()
        await ask.voice.waitForCap()
        await ask.settle()
        #expect(draft.text == "remind me at noon" && model.heard.isEmpty)
        #expect(ask.phase == .idle && !ask.voice.isListening && source.stopped == 1)
        ask.talkUp()
        await ask.settle()
        #expect(draft.text == "remind me at noon" && source.stopped == 1)
    }

    /// One microphone: ⌃⌥A pressed and let go during a talk take neither
    /// starts its own nor ends the talk take.
    @Test func askKeyDuringATalkTakeIsRefused() async {
        let island = Island(), source = AskVoiceTests.Source(), model = Model()
        let ask = controller(model, island: island, source: source)
        let draft = Draft(); draft.wire(ask)
        ask.talkDown()
        await ask.settle()
        ask.askKeyDown()
        await ask.settle()
        #expect(source.started == 1 && island.heights.isEmpty)
        ask.askKeyUp()
        await ask.settle()
        #expect(ask.voice.isListening, "the talk take is still the key's")
        ask.talkUp()
        await ask.settle()
        #expect(draft.text == "arrange my windows" && model.heard.isEmpty)
    }

    /// The reverse: Talk pressed and let go during an Ask take.
    @Test func talkDuringAnAskTakeIsRefused() async {
        let island = Island(), source = AskVoiceTests.Source()
        let model = Model(LunaRequest(intent: .arrange, style: .evenGrid))
        let ask = controller(model, island: island, source: source)
        let draft = Draft(); draft.wire(ask)
        ask.askKeyDown()
        await ask.settle()
        #expect(island.heights == [.read] && ask.voice.isListening && !ask.chatTakeListening)
        ask.talkDown()
        ask.talkUp()
        await ask.settle()
        #expect(ask.voice.isListening && source.started == 1 && source.stopped == 0)
        ask.askKeyUp()
        await ask.settle()
        #expect(model.heard == ["arrange my windows"] && draft.text.isEmpty)
        guard case .preview = ask.phase else { Issue.record("\(ask.phase)"); return }
    }

    /// Chat left mid-take (another tab, the island closed): the microphone
    /// off, the words nowhere. An Ask take is not Chat's to drop.
    @Test func leavingChatDropsATalkTake() async {
        let source = AskVoiceTests.Source(), model = Model()
        let ask = controller(model, source: source)
        let draft = Draft("kept"); draft.wire(ask)
        ask.talkDown()
        await ask.settle()
        ask.dropTake()
        await ask.settle()
        #expect(!ask.voice.isListening && ask.phase == .idle && source.stopped == 1)
        ask.talkUp()
        await ask.settle()
        #expect(draft.text == "kept" && model.heard.isEmpty)

        let asked = controller(Model(), source: AskVoiceTests.Source())
        asked.askKeyDown()
        await asked.settle()
        asked.dropTake()
        #expect(asked.voice.isListening, "Ask's own take, from outside Chat, carries on")
        asked.cancel()
        await asked.settle()
    }

    /// ⌃⌥A while Chat shows dictates into its field, as Talk does: Chat
    /// stays, nothing is sent.
    @Test func askKeyWhileChatShowsRoutesToTheField() async {
        let island = Island(), chat = Chat(), source = AskVoiceTests.Source(), model = Model()
        island.chatShows = true
        source.take = SpokenTake(text: "what's next", words: [], seconds: 1)
        let ask = controller(model, island: island, source: source, chat: chat)
        let draft = Draft(); draft.wire(ask)
        ask.askKeyDown()
        await ask.settle()
        #expect(ask.voice.isListening && ask.chatTakeListening && island.heights.isEmpty && island.taken == 0)
        ask.askKeyUp()
        await ask.settle()
        #expect(draft.text == "what's next" && model.heard.isEmpty && chat.asked.isEmpty && island.heights.isEmpty)
    }

    /// Talk over Ask's question: Chat takes the island, and the question's
    /// end there doesn't end the take.
    @Test func aTalkTakeOverAsksQuestionLeavesAskBehind() async {
        let island = Island(), source = AskVoiceTests.Source()
        source.take = SpokenTake(text: "tomorrow", words: [], seconds: 1)
        let ask = controller(Model(LunaRequest(intent: .arrange)), island: island, source: source)
        let draft = Draft(); draft.wire(ask)
        await ask.handle("arrange my windows")
        guard case .asking = ask.phase else { Issue.record("\(ask.phase)"); return }
        ask.talkDown()
        #expect(island.released == [1], "Ask's keys go back")
        ask.islandShows(.prompt, open: true)
        await ask.settle()
        #expect(ask.voice.isListening)
        ask.talkUp()
        await ask.settle()
        #expect(draft.text == "tomorrow" && ask.phase == .idle)
    }

    @Test func aClickInAnotherAppDropsThePreview() async {
        let fp = Footprints(), island = Island()
        let ask = controller(Model(LunaRequest(intent: .arrange, style: .evenGrid)), footprints: fp, island: island)
        await ask.handle("grid")
        island.lost?()
        #expect(ask.phase == .idle && fp.shown.isEmpty)
    }

    // MARK: - Consent

    /// `ActionRunner.run` is reached from one place: the user's confirm.
    @Test func onlyConfirmRunsAPlan() throws {
        let hits = try LunaSources.files(containing: "runner.run(")
        #expect(hits.map(\.name) == ["AskController.swift"])
        let source = try #require(hits.first).code.joined(separator: "\n")
        let confirm = try #require(source.range(of: "func confirm("))
        let run = try #require(source.range(of: "runner.run("))
        let next = source.range(of: "\n    func ", range: confirm.upperBound..<source.endIndex)
        #expect(run.lowerBound > confirm.upperBound && run.lowerBound < (next?.lowerBound ?? source.endIndex))
        #expect(try LunaSources.files(containing: "ActionRunner(").map(\.name) == ["AskController.swift"])
        #expect(try LunaSources.files(containing: ".run(plan").map(\.name) == ["AskController.swift"])
    }
}
