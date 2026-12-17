import AppKit
import LunaDesign
import Observation

/// What shows a plan's footprints on the real screen: `PlanFootprints`, a
/// fake in tests.
@MainActor protocol FootprintShowing: AnyObject {
    func show(_ footprints: [PlanFootprints.Footprint])
    func hide()
}

extension PlanFootprints: FootprintShowing {}

/// Ask Luna end to end: a request, typed or held on ⌃⌥A, is understood,
/// asked about until Luna knows enough, shown on the screen and in the notch,
/// and carried out only when the user says so — ⏎ or Move them. Then one
/// Undo for the whole group, and Save as desk.
///
/// `phase` is all the island's views read. The decisions are the tested pure
/// types' (`RequestPlanner`, `AskFlow`); this carries them out. `confirm()`
/// is the one caller of `ActionRunner.run`, so nothing moves on a model's
/// say-so (`AskControllerTests.onlyConfirmRunsAPlan`).
///
/// Nothing runs while idle: no timer, no monitor, no panel. The microphone
/// is `AskVoice`'s and on only while the key is held; the keys are the
/// island's (`takeKeys`) and taken only while Ask shows.
///
/// It is the one microphone owner for Chat's field too: Talk to Chat's held
/// key, and ⌃⌥A while Chat shows, are takes whose words are typed into the
/// field (`dictated`) — no model asked, nothing sent until the user's ↩.
@MainActor
@Observable
final class AskController {

    /// Built at launch with the island's hooks (`AppDelegate`); tests build their own.
    static var shared = AskController.live()

    /// The app's own: the router's engine understands, the speak controller says when the mic is its.
    static func live(assistant: AssistantService = .shared, speak: SpeakController = .shared,
                     footprints: PlanFootprints = .shared) -> AskController {
        let ask = AskController(
            model: { RequestModels.pick(engine: assistant.nextRoute.engine) },
            world: { WorldSnapshot.live() }, hands: LiveActionHands(), footprints: footprints,
            voice: AskVoice(isBusy: { speak.isListening }), island: .none, chat: { _ in })
        speak.isBusy = { [unowned ask] in ask.voice.isListening }
        return ask
    }

    /// What with no engine to understand a request: neither Apple
    /// Intelligence nor a Claude key.
    static let needsEngine = "Luna Actions need Apple Intelligence or Claude."

    /// What only the island can do, handed in by `AppDelegate`.
    struct Island {
        /// Open the island on Ask's view for this height: `.ask` or `.askDone`.
        var show: @MainActor (AskFlow.Height) -> Void
        /// Fold it.
        var close: @MainActor () -> Void
        /// Take the keys: each goes to `handle`, which says whether it took
        /// it; `lost` runs if the panel stops being key first. Returns the
        /// owner to give them back with.
        var takeKeys: @MainActor (_ handle: @escaping @MainActor (UInt16, NSEvent.ModifierFlags, _ isRepeat: Bool) -> Bool,
                                  _ lost: @escaping @MainActor () -> Void) -> Int
        /// Give the keys back, if this owner still has them.
        var releaseKeys: @MainActor (Int) -> Void
        /// Whether the island's panel has the keyboard: the user is still
        /// in the chat a typed request came from.
        var hasKeyboard: @MainActor () -> Bool = { true }
        /// Whether the island shows Chat: ⌃⌥A then dictates into its field.
        var chatShows: @MainActor () -> Bool = { false }

        /// Before launch wires the island in: nothing to show on.
        static let none = Island(show: { _ in }, close: {}, takeKeys: { _, _ in 0 }, releaseKeys: { _ in })
    }

    /// Where the flow is: the one thing the island's views read. A plan
    /// previewed puts its footprints on the screen; any other phase takes
    /// them away.
    private(set) var phase: AskFlow.Phase = .idle {
        didSet { phaseChanged(from: oldValue) }
    }

    /// The held take: its words and loudness, for the listening view.
    let voice: AskVoice

    /// Ask is working and waits for the user: the island stays open.
    var holdsIsland: Bool { phase.isActive }

    /// Where a take's words go: Ask's flow (understood, a question to the
    /// chat), or Chat's field, typed there and never sent.
    enum TakeDestination: Equatable { case ask, chatField }

    /// The current take's destination.
    @ObservationIgnored private(set) var destination = TakeDestination.ask

    /// A take Chat holds is listening: one for its field, or its mic's. An
    /// outside click doesn't cut it (`IslandOutsideClick`).
    var chatTakeListening: Bool {
        guard chatTake, case .listening = phase else { return false }
        return true
    }

    /// The words of the take, live while the key is held, as the listening
    /// view shows them: settled white, volatile grey.
    var listeningWords: (settled: String, volatile: String) {
        if voice.isListening { return (voice.settled, voice.volatile) }
        if case .listening(let settled, let volatile) = phase { return (settled, volatile) }
        return ("", "")
    }

    @ObservationIgnored var island: Island
    /// A spoken question, for the chat: it opens and answers it.
    @ObservationIgnored var chat: @MainActor (String) async -> Void
    /// A take for Chat's field ended: its words (nil for a tap or silence),
    /// to be typed into the draft (`NotchChat.dictated`). Nothing is sent.
    @ObservationIgnored var dictated: @MainActor (String?) -> Void = { _ in }

    @ObservationIgnored private let model: @MainActor () -> RequestModel?
    @ObservationIgnored private let world: @MainActor () -> WorldSnapshot
    @ObservationIgnored private let hands: ActionHands
    @ObservationIgnored private let runner: ActionRunner
    @ObservationIgnored private let footprints: FootprintShowing

    /// The request so far, which an answer is merged into and Other ways
    /// asks about again.
    @ObservationIgnored private var request: LunaRequest?
    /// The chat's DO line's request, read once, for its Show me.
    @ObservationIgnored private var offered: (words: String, request: LunaRequest)?
    /// The question a take began over: its words answer it.
    @ObservationIgnored private var answering: AskQuestion?
    /// Ask's view is on the island, so another view taking it ends the flow.
    @ObservationIgnored private var presented = false
    /// The keys' owner while Ask shows.
    @ObservationIgnored private var keys: Int?
    /// Work a key or the hotkey set going, one after another: a key-up after
    /// the microphone opened, a confirm after its preview.
    @ObservationIgnored private var work: Task<Void, Never>?
    /// The microphone's own work, one after another but never behind
    /// `work`: it opens the moment the key goes down and closes the moment
    /// it comes up, whatever is still being understood.
    @ObservationIgnored private var voiceWork: Task<Void, Never>?
    /// Which take is the current one: each ⌃⌥A down starts the next. A take
    /// whose words arrive after Esc, another take or another view is not acted on.
    @ObservationIgnored private var take = 0
    /// The take is Chat's: for its field, or from its mic. Leaving Chat drops
    /// it (`dropTake`); an Ask take from outside Chat is not Chat's to drop.
    @ObservationIgnored private var chatTake = false
    /// Which take each held key started, so its release ends that take and
    /// no other: ⌃⌥A let go during a Talk take ends nothing, and the reverse.
    @ObservationIgnored private var heldBy: [HeldKey: Int] = [:]
    private enum HeldKey { case ask, talk }
    /// The request being carried is one typed into the chat: its keys are
    /// taken only while the user is still there (`Island.hasKeyboard`).
    @ObservationIgnored private var typed = false
    /// When the phase came on screen: ⏎ waits `AskFlow.armDelay` on a preview.
    @ObservationIgnored private var shownAt = Date.distantPast
    @ObservationIgnored private let now: @MainActor () -> Date

    init(model: @escaping @MainActor () -> RequestModel?, world: @escaping @MainActor () -> WorldSnapshot,
         hands: ActionHands, footprints: FootprintShowing, voice: AskVoice, island: Island,
         chat: @escaping @MainActor (String) async -> Void,
         pause: @escaping @MainActor () async -> Void = { await Task.yield() },
         now: @escaping @MainActor () -> Date = { Date() }) {
        self.now = now
        self.model = model
        self.world = world
        self.hands = hands
        self.runner = ActionRunner(hands: hands, pause: pause)
        self.footprints = footprints
        self.voice = voice
        self.island = island
        self.chat = chat
        // The cap ended a take the key never let go of: as a key-up.
        voice.onEnded = { [weak self] words in
            guard let self else { return }
            let take = self.take
            self.enqueue { [weak self] in
                guard let self, self.isListening(take) else { return }
                await self.heard(words)
            }
        }
    }

    // MARK: - Voice

    /// ⌃⌥A went down: listen, in the notch. Over a question, the take is its
    /// answer. From the chat's mic (`inChat`) the chat stays, its field
    /// showing the words, and only what the take comes to opens Ask.
    /// True when a take started.
    @discardableResult
    func voiceDown(inChat: Bool = false) -> Bool {
        guard !voice.isListening else { return false }
        // A run under way finishes first.
        if case .running = phase { return false }
        if case .asking(let question) = phase { answering = question } else { answering = nil }
        typed = false
        take += 1
        destination = .ask
        chatTake = inChat
        phase = .listening(settled: "", volatile: "")
        if !inChat { present(.read) }
        return listen()
    }

    /// Talk to Chat went down: listen for Chat's field, Chat staying on the
    /// island (`AppDelegate` opens it first). The same guards as ⌃⌥A's, and
    /// no Ask view: the words are typed into the field on release.
    func talkDown() {
        heldBy[.talk] = nil
        if startTalk() { heldBy[.talk] = take }
    }

    /// Talk to Chat came up: the take it started, ended as ⌃⌥A's is.
    func talkUp() {
        guard heldBy.removeValue(forKey: .talk) == take else { return }
        voiceUp()
    }

    /// The Carbon ⌃⌥A went down: while Chat shows, a take for its field, as
    /// Talk's; anywhere else, Ask's own.
    func askKeyDown() {
        heldBy[.ask] = nil
        guard !voice.isListening else { return }
        let started = island.chatShows() ? startTalk() : voiceDown()
        if started { heldBy[.ask] = take }
    }

    /// The chat's mic button went down: a take for Chat's field, as its keys'
    /// are, never sent until ↩. Ended by `voiceUp`; a click latches it.
    @discardableResult
    func micDown() -> Bool { startTalk() }

    /// The Carbon ⌃⌥A came up: the take it started, ended.
    func askKeyUp() {
        guard heldBy.removeValue(forKey: .ask) == take else { return }
        voiceUp()
    }

    /// A take for Chat's field: true when it started. One microphone owner,
    /// so refused while a take runs here or in Writing.
    private func startTalk() -> Bool {
        guard !voice.isListening else { return false }
        if case .running = phase { return false }
        // Chat takes the island from Ask's view: its flow ends here, so
        // Ask leaving the island doesn't end this take with it.
        if presented { end() }
        answering = nil
        typed = false
        take += 1
        destination = .chatField
        chatTake = true
        phase = .listening(settled: "", volatile: "")
        return listen()
    }

    /// The microphone opening for the take just begun, now, not after a take
    /// still being understood. True when it is opening.
    private func listen() -> Bool {
        let take = self.take
        guard voice.open() else {
            // A take already running in Writing: the microphone is theirs.
            fail(voice.failure ?? "The microphone is busy.")
            return false
        }
        enqueueVoice { [weak self] in
            guard let self else { return }
            let on = await self.voice.opened()
            guard self.isListening(take) else {
                // Esc, or another view, while it opened: off again, its words nowhere.
                if on { await self.voice.cancel() }
                return
            }
            if !on { self.fail(self.voice.failure ?? "The microphone is busy.") }
        }
        return true
    }

    /// ⌃⌥A came up: the microphone off at once, then the take's words are
    /// understood, or the island goes back to what it was.
    func voiceUp() {
        let take = self.take
        enqueueVoice { [weak self] in
            guard let self, self.isListening(take) else { return }
            let words = await self.voice.end()
            self.enqueue { [weak self] in
                guard let self, self.isListening(take) else { return }
                if words == nil, let failure = self.voice.failure {
                    self.fail(failure)
                    return
                }
                await self.heard(words)
            }
        }
    }

    /// The chat's mic was clicked, not held: the take listens until the
    /// next click, a minute at most (`AskVoice.latchedLongest`).
    func latchTake() {
        guard case .listening = phase else { return }
        voice.latch()
    }

    /// The take is still the one listening: no Esc, other take or other view since.
    private func isListening(_ take: Int) -> Bool {
        guard take == self.take, case .listening = phase else { return false }
        return true
    }

    /// The words of a take: understood, and a question asked of the chat;
    /// a take for Chat's field, typed into it.
    /// None (a tap, silence) leaves a question as it was, or folds Ask's
    /// view — the one the take opened, or the line it was taken over — so
    /// no empty Ask is left on the island. From the chat, the chat stays.
    private func heard(_ words: String?) async {
        // A take for Chat's field: typed there, nothing asked or sent.
        if destination == .chatField {
            end()
            dictated(words)
            return
        }
        guard let words else {
            if let question = answering {
                answering = nil
                phase = .asking(question)
            } else if presented {
                close()
            } else {
                end()
            }
            return
        }
        if await !handle(words, spoken: true) { await chat(words) }
    }

    // MARK: - A request

    /// A request, typed into the chat or spoken: understood, then asked
    /// about, previewed or refused. False when it is a question, which is
    /// the chat's to answer (a typed one goes back to it, a spoken one to
    /// `chat`); a typed message Luna could not read goes back to the chat
    /// too, so what was typed is still answered.
    @discardableResult
    func handle(_ text: String, spoken: Bool = false) async -> Bool {
        let answering = self.answering
        self.answering = nil
        typed = !spoken
        let thinking = AskFlow.Phase.thinking(heard: text)
        phase = thinking
        guard let model = model() else {
            fail(Self.needsEngine)
            return true
        }
        let world = world()
        let vocabulary = RequestVocabulary(apps: world.appNames, desks: world.desks.map(\.name))
        let understood: LunaRequest
        do {
            understood = try await model.understand(text, vocabulary: vocabulary)
        } catch {
            // Overtaken while the model read it: a typed message is the chat's.
            guard phase == thinking else { return spoken }
            guard spoken else {
                end()
                return false
            }
            fail(error.localizedDescription)
            return true
        }
        // Esc, or another take, while the model read it. What was typed
        // goes back to the chat, to be answered there.
        guard phase == thinking else { return spoken }
        var request = understood
        if let answering, understood.intent != .forbidden { request = answering.request.merging(understood) }
        let outcome = RequestPlanner.plan(request, world: world)
        guard outcome != .chat else {
            end()
            return false
        }
        self.request = request
        step(outcome)
        return true
    }

    /// The chat's Ask: what a typed message is, read without acting on it.
    /// An action comes back as a DO line for the chat, and waits there for
    /// Show me; a request Luna never does is refused in Ask's own view, as
    /// always; a question, or a message it could not read, is the chat's.
    func offer(_ text: String) async -> AssistantService.ActionOffer {
        guard let model = model() else { return .question }
        let world = world()
        let vocabulary = RequestVocabulary(apps: world.appNames, desks: world.desks.map(\.name))
        guard let understood = try? await model.understand(text, vocabulary: vocabulary) else { return .question }
        if understood.intent == .forbidden {
            typed = true
            request = nil
            step(RequestPlanner.plan(understood, world: world))
            return .taken
        }
        guard understood.isAction, let intent = understood.intent, let phrase = NotchChat.phrase(intent) else { return .question }
        offered = (text, understood)
        return .offer(NotchChat.Offer(words: text, phrase: phrase))
    }

    /// Show me, on the chat's DO line: the request it was read as, planned
    /// and shown in the notch (asked about, previewed or refused). Nothing
    /// moves before ⏎ or Move them, as for any request.
    func show(_ words: String) async {
        guard let held = offered, held.words == words else {
            await handle(words)
            return
        }
        offered = nil
        typed = true
        answering = nil
        let outcome = RequestPlanner.plan(held.request, world: world())
        guard outcome != .chat else { return }
        request = held.request
        step(outcome)
    }

    /// One of Luna's choices, by click or its number: merged into the request
    /// and planned again.
    func answer(_ option: AskOption) async {
        guard case .asking(let question) = phase else { return }
        let request = question.request.merging(option.answer)
        self.request = request
        step(RequestPlanner.plan(request, world: world()))
    }

    /// ⇥ on a preview: the question again, for another way to arrange them.
    func otherWays() {
        guard case .preview(_, true) = phase, var request else { return }
        request.style = nil
        request.desk = nil
        step(RequestPlanner.plan(request, world: world()))
    }

    /// ⏎ or Move them: the plan on screen, carried out, a window a turn —
    /// the one way anything Luna Actions plan ever moves.
    func confirm() async {
        guard case .preview(let plan, _) = phase else { return }
        let running = AskFlow.Phase.running(plan)
        phase = running
        if plan.undo {
            let undone = await runner.undo()
            guard phase == running else { return }
            done(undone ? plan.done : "There's nothing to undo.", undoable: false, canSave: false)
            return
        }
        let result = await runner.run(plan)
        // Another view took the island meanwhile: the run is done, and ⌃⌥Z
        // still puts it back, but its line does not take the island back.
        guard phase == running else { return }
        var line = plan.done
        // A focus that began since the preview is the user's, not this run's.
        if case .start? = plan.focus, !result.focusStarted { line = RequestPlanner.focusAlreadyRunning }
        done(Self.doneLine(line, failed: result.failed), undoable: runner.canUndo,
             canSave: result.moved > 0 && plan.saveDesk == nil)
    }

    /// The group Luna just moved, put back: ⌃⌥Z or the done view's Undo.
    func undo() async {
        guard runner.canUndo else {
            // The done view's Undo, after the windows moved on.
            if case .done = phase { done("There's nothing to undo.", undoable: false, canSave: false) }
            return
        }
        _ = await runner.undo()
        done("Put back.", undoable: false, canSave: false)
    }

    /// Save as desk, after a run: the windows as they are now, on the next free key.
    func saveDesk() async {
        guard case .done(_, let undoable, true) = phase else { return }
        let line = hands.saveDesk(name: nil).map { "Saved as \($0)." } ?? "The desk couldn't be saved."
        done(line, undoable: undoable && runner.canUndo, canSave: false)
    }

    /// Esc while Ask works: the take dropped, the footprints gone, nothing
    /// moved, and the island folded.
    func cancel() {
        end()
        stopVoice()
        island.close()
    }

    /// Esc or ⏎ on the done line, a refusal or a failure.
    func close() {
        end()
        island.close()
    }

    /// Whether ⌃⌥Z has a group of Luna's to put back now, for Snapping's
    /// Undo to hand it over (`SnapCoordinator.onUndo`).
    var canUndo: Bool { runner.canUndo }

    /// A window moved by anything else: the group's undo no longer applies.
    func windowMoved() {
        runner.invalidate()
    }

    /// Another view took the island, or it closed: a live flow ends there,
    /// its footprints and keys with it. The island is no longer Ask's to fold.
    func islandLeft() {
        guard presented else { return }
        end()
        stopVoice()
    }

    /// What the island shows now (`IslandWindowController`'s observer): Ask's
    /// two views keep the flow; any other, or the island closing, ends one
    /// Ask showed. A typed message being read, before Ask showed, is the chat's.
    func islandShows(_ view: IslandView, open: Bool) {
        guard presented, !open || (view != .ask && view != .askDone) else { return }
        islandLeft()
    }

    /// Chat left mid-take (another tab, the island closed; `ChatDeck`): a
    /// take of Chat's — its field's or its mic's — dropped, its words
    /// nowhere. Only while it still listens — once it came to something (a
    /// failure, a plan in the notch), that is Ask's.
    func dropTake() {
        guard chatTake, case .listening = phase else { return }
        end()
        stopVoice()
    }

    /// The microphone off, at once, if a take has it.
    private func stopVoice() {
        guard voice.isListening else { return }
        enqueueVoice { [voice] in await voice.cancel() }
    }

    // MARK: - Keys

    /// A key while Ask has the island's keys: whether it is taken (`AskFlow.key`).
    func key(_ code: UInt16, _ modifiers: NSEvent.ModifierFlags, isRepeat: Bool = false) -> Bool {
        let result = AskFlow.key(code, modifiers, isRepeat: isRepeat, shownFor: now().timeIntervalSince(shownAt), in: phase)
        if let action = result.action { perform(action) }
        return result.taken
    }

    private func perform(_ action: AskFlow.Action) {
        switch action {
        case .choose(let option): enqueue { [weak self] in await self?.answer(option) }
        case .confirm:            enqueue { [weak self] in await self?.confirm() }
        case .otherWays:          otherWays()
        case .cancel:             cancel()
        case .undo:               enqueue { [weak self] in await self?.undo() }
        case .saveDesk:           enqueue { [weak self] in await self?.saveDesk() }
        case .close:              close()
        }
    }

    /// The panel lost the keys to a click in another app: a question or a
    /// preview is let go of, as the palette's is. A take or a model at work
    /// carries on.
    private func keysLost() {
        switch phase {
        case .listening, .thinking, .running: break
        default: close()
        }
    }

    // MARK: - Helpers

    /// A planner's outcome as the flow's next phase, in the notch.
    private func step(_ outcome: PlannerOutcome) {
        switch outcome {
        case .ask(let question):
            phase = .asking(question)
            present(.read)
        case .plan(let plan):
            // An arrangement can be another style or a desk; the rest has one way.
            phase = .preview(plan, others: request?.intent == .arrange)
            present(.read)
        case .refuse(let refusal):
            phase = .refused(refusal)
            present(.glance)
        case .nothing(let line):
            fail(line)
        case .chat:
            end()
        }
    }

    private func done(_ line: String, undoable: Bool, canSave: Bool) {
        phase = .done(line: line, undoable: undoable, canSave: canSave)
        present(.glance)
    }

    private func fail(_ line: String) {
        phase = .failed(line)
        present(.glance)
    }

    /// Ask's view on the island, at this height, with the keys.
    private func present(_ height: AskFlow.Height) {
        presented = true
        island.show(height)
        guard keys == nil else { return }
        // Typed, and the user has gone back to their app since: the keyboard
        // stays theirs, and the preview waits for a click.
        if typed, !island.hasKeyboard() { return }
        keys = island.takeKeys({ [weak self] code, modifiers, isRepeat in self?.key(code, modifiers, isRepeat: isRepeat) ?? false },
                               { [weak self] in self?.keysLost() })
    }

    /// Idle again: the keys back, the request forgotten.
    private func end() {
        phase = .idle
        request = nil
        answering = nil
        presented = false
        destination = .ask
        chatTake = false
        if let keys { island.releaseKeys(keys) }
        keys = nil
    }

    private func phaseChanged(from old: AskFlow.Phase) {
        if phase != old { shownAt = now() }
        if case .preview(let plan, _) = phase {
            footprints.show(plan.moves.map { PlanFootprints.Footprint(rect: $0.to, label: $0.window.appName) })
        } else if case .preview = old {
            footprints.hide()
        }
    }

    /// Runs `body` after the work before it: a take's words after the
    /// request before them, a confirm after its preview.
    private func enqueue(_ body: @escaping @MainActor () async -> Void) {
        let previous = work
        work = Task { @MainActor in
            await previous?.value
            await body()
        }
    }

    /// Runs `body` after the microphone's work before it, not after `work`.
    private func enqueueVoice(_ body: @escaping @MainActor () async -> Void) {
        let previous = voiceWork
        voiceWork = Task { @MainActor in
            await previous?.value
            await body()
        }
    }

    /// For tests: everything a key or the hotkey set going, finished.
    func settle() async {
        while true {
            if let current = voiceWork {
                await current.value
                if voiceWork == current { voiceWork = nil }
            } else if let current = work {
                await current.value
                if work == current { work = nil }
            } else {
                return
            }
        }
    }

    /// The plan's line, and the apps whose window would not go.
    nonisolated static func doneLine(_ line: String, failed: [String]) -> String {
        var names: [String] = []
        for name in failed where !names.contains(name) { names.append(name) }
        guard let last = names.last else { return line }
        let who = names.count == 1 ? last : names.dropLast().joined(separator: ", ") + " and " + last
        return "\(line) \(who) didn't move."
    }
}
