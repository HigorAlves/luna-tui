import AppKit

/// The Ask flow's phases and keys, as a reducer: a key and the phase in,
/// whether the island takes the key and what to do out.
///
/// Pure, so every key is tested without an event or a window: the island's
/// key monitor hands in the key code and modifier flags, `AskController`
/// carries out the action. A key the phase has no use for is not taken, so
/// the panel lets it go on to whatever it would reach anyway.
enum AskFlow {

    /// The most choices one question offers: they are keyed 1 to 4.
    static let maxOptions = 4

    enum Phase: Equatable, Sendable {
        case idle
        /// The key is held: the words heard so far, the settled ones apart.
        case listening(settled: String, volatile: String)
        /// The request is with the model.
        case thinking(heard: String)
        /// Luna needs one more thing, as up to four numbered choices.
        case asking(AskQuestion)
        /// The plan is on screen, footprints and lines, waiting for ⏎.
        /// `others` is whether ⇥ has other ways to offer.
        case preview(ActionPlan, others: Bool)
        /// The confirmed plan, a window a turn.
        case running(ActionPlan)
        /// The buddy's line, with Undo and Save as desk when they apply.
        case done(line: String, undoable: Bool, canSave: Bool)
        case refused(Refusal)
        case failed(String)

        /// Listening through running: what holds the island open on Ask.
        var isActive: Bool {
            switch self {
            case .listening, .thinking, .asking, .preview, .running: true
            case .idle, .done, .refused, .failed: false
            }
        }
    }

    enum Action: Equatable, Sendable {
        /// The option with that number.
        case choose(AskOption)
        /// Move them: the one way a plan runs.
        case confirm
        /// The question again, for another way to do it.
        case otherWays
        case cancel
        /// The group Luna just moved goes back.
        case undo
        /// The windows as they are now, as a new desk.
        case saveDesk
        case close
    }

    struct KeyResult: Equatable, Sendable {
        /// The island keeps the key; otherwise the panel lets it go.
        var taken: Bool
        var action: Action?

        static let passed = KeyResult(taken: false, action: nil)
        static func take(_ action: Action?) -> KeyResult { KeyResult(taken: true, action: action) }
    }

    /// The island heights the flow uses: read while it works, glance once
    /// it has something to say.
    enum Height: Equatable, Sendable { case read, glance }

    private typealias Key = SnapKeys.Key
    /// Z, the key of ⌃⌥Z (Snapping's Undo).
    static let undoKey: UInt16 = 6

    /// How long a preview is on screen before ⏎ moves it: the ⏎ that sent
    /// a typed request, or one pressed as the preview appears, is not a yes.
    static let armDelay: TimeInterval = 0.3

    /// `isRepeat`: the key is held, and this is its repeat — a held ⏎ says
    /// yes once at most. `shownFor`: how long the phase has been on screen.
    nonisolated static func key(_ code: UInt16, _ modifiers: NSEvent.ModifierFlags, isRepeat: Bool = false,
                                shownFor: TimeInterval = .infinity, in phase: Phase) -> KeyResult {
        // An arrow or keypad key carries the numeric-pad and function flags:
        // only these four are the user's modifiers.
        let held = modifiers.intersection([.command, .control, .option, .shift])
        let plain = held.isEmpty
        let enter = plain && (code == Key.return || code == Key.keypadEnter)
        // Taken, so it reaches nothing else, and does nothing.
        if enter, isRepeat { return phase == .idle ? .passed : .take(nil) }

        switch phase {
        case .idle:
            return .passed

        case .listening, .thinking:
            return code == Key.escape ? .take(.cancel) : .passed

        case .running:
            // A run under way can't be called back, so Esc folds nothing
            // while windows still move; Undo follows it.
            return code == Key.escape ? .take(nil) : .passed

        case .asking(let question):
            if code == Key.escape { return .take(.cancel) }
            guard plain, let n = Key.digits.firstIndex(of: code), n < maxOptions else { return .passed }
            // A digit past the options is still taken: it was meant for Luna.
            return .take(question.options.first { $0.id == n + 1 }.map(Action.choose))

        case .preview(_, let others):
            if code == Key.escape { return .take(.cancel) }
            if enter { return .take(shownFor < armDelay ? nil : .confirm) }
            if plain, code == Key.tab, others { return .take(.otherWays) }
            return .passed

        case .done(_, let undoable, let canSave):
            if code == Key.escape || enter { return .take(.close) }
            if code == Key.s, held == .command, canSave { return .take(.saveDesk) }
            if code == undoKey, held == [.control, .option], undoable { return .take(.undo) }
            return .passed

        case .refused, .failed:
            return code == Key.escape || enter ? .take(.close) : .passed
        }
    }

    /// How tall the island stands for a phase; nil when Ask shows nothing.
    nonisolated static func height(for phase: Phase) -> Height? {
        switch phase {
        case .idle: nil
        case .listening, .thinking, .asking, .preview, .running: .read
        case .done, .refused, .failed: .glance
        }
    }
}
