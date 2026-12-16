import Foundation

/// What a key asked before it acts: a question, what answers it, and a body
/// (nothing, words, a list, rows). The surface owns what it acts on: its
/// target rides in the prompt and nowhere else, so closing one drops it whole
/// (luna-tui kept a design request beside its picker, and the next pick ran
/// it). A prompt is made by the surface, shown by its desk, and answered once,
/// only while what it was opened on still holds.
///
///     KeyPrompt.destroy(PullTarget(repo: …, number: …, head: …), question: "Merge acme/luna #3?", verb: "Merge", as: account, tone: .plain,
///                       stillValid: { store.head(of: $0) == $0.head }) { store.merge($0) }
///
/// Yes or no: `destroy` (y, red), `approve` (y or ↩), `approveAll` (y), or the
/// whole initialiser (a base image to approve: y alone, not red). Words: a
/// `.text` body. One of several: `.pick`, filtered, searched by the surface
/// (`onQuery`, then `KeyDesk.offer`), or with keys of its own. Several, or one
/// value per row: `.rows`.
struct KeyPrompt: Identifiable, Equatable {
    /// y alone, or ↩ too. A list that is `yOnly` takes its rows' own keys alone.
    enum Accepts: Hashable, Sendable { case yOnly, yOrReturn }
    enum Tone: Hashable, Sendable { case plain, red }

    struct Fact: Hashable, Sendable {
        let label: String
        let value: String
    }

    enum Step: Equatable {
        case stay, cancelled
        /// Not the prompt's: ⌘W is the window's, ⇥ its desk's.
        case pass
        case answered(Reply)
    }

    enum Reply: Hashable, Sendable {
        case yes
        case text(String)
        case pick(String)
        /// Each row's value by its id; a tick's is "on" or "off".
        case rows([String: String])

        var ticked: [String] {
            guard case .rows(let values) = self else { return [] }
            return values.filter { $0.value == "on" }.keys.sorted()
        }
    }

    struct Words: Hashable, Sendable {
        var value = ""
        let hint: String
        /// Why there must be some: said when there are none.
        var needed: String?
    }

    struct Option: Identifiable, Hashable, Sendable {
        let id: String
        let title: String
        var detail: String?
        /// The key that picks it, where the list has its own.
        var key: Character?
        /// Its button's words, where a list of two has a button each.
        var verb: String?
        /// Why it can't be picked.
        var off: String?
    }

    /// What a list's field does: nothing (no field), narrow the rows, or ask the surface.
    enum Search: Hashable, Sendable {
        case none
        case filter(String)
        case asks(String)

        var prompt: String? {
            switch self {
            case .none: nil
            case .filter(let p), .asks(let p): p
            }
        }
    }

    struct Pick: Hashable, Sendable {
        var options: [Option]
        var cursor = 0
        var search = Search.none
        var query = ""
        /// Under the field: "Searching…", "Offline".
        var status: String?
    }

    /// A tick, or with `values` one of them, h and l walking.
    struct Row: Identifiable, Hashable, Sendable {
        let id: String
        let title: String
        var detail: String?
        var values: [Option] = []
        /// A tick's is 1 when it is on.
        var chosen = 0

        var value: String {
            if values.isEmpty { return chosen == 0 ? "off" : "on" }
            return values.indices.contains(chosen) ? values[chosen].id : ""
        }
    }

    struct Rows: Hashable, Sendable {
        var rows: [Row]
        var cursor = 0
        /// Why at least one must be ticked.
        var needed: String?
    }

    enum Body: Hashable, Sendable {
        case none
        case text(Words)
        case pick(Pick)
        case rows(Rows)
    }

    let id = UUID()
    let question: String
    /// Under the question, a label and its value each: Method, Branch, As, the Dockerfile's line.
    let facts: [Fact]
    let verb: String
    let accepts: Accepts
    let tone: Tone
    var body: Body
    /// What the last answer lacked.
    var problem: String?
    let payload: AnyHashable
    private let isNothing: Bool
    /// Answers for what still holds, and says what didn't.
    private let settle: @MainActor (Reply) -> String?
    private let onQuery: (@MainActor (String) -> Void)?

    /// `stillValid` is asked just before the answer, with what it was opened
    /// on: false, and nothing is sent. `account` is who it is sent as, where
    /// it leaves the Mac: the "As" line.
    init<Target: KeyTarget>(_ target: Target, question: String, facts: [Fact] = [], verb: String, as account: String? = nil, accepts: Accepts,
                            tone: Tone = .plain, body: Body = .none, stillValid: @escaping @MainActor (Target) -> Bool,
                            onQuery: (@MainActor (String) -> Void)? = nil, answer: @escaping @MainActor (Target, Reply) -> Void) {
        self.init(payload: AnyHashable(target), isNothing: false, question: question, facts: facts, verb: verb, account: account, accepts: accepts,
                  tone: tone, body: body, onQuery: onQuery) { reply in
            guard stillValid(target) else { return "\(target.name) moved on; nothing was sent" }
            answer(target, reply)
            return nil
        }
    }

    /// Several at once. Each is asked about just before the answer, which
    /// gets the ones that still hold; how many didn't is said. y alone,
    /// whatever the count.
    init<Target: KeyTarget>(each targets: [Target], question: String, facts: [Fact] = [], verb: String, as account: String? = nil, tone: Tone = .plain,
                            body: Body = .none, stillValid: @escaping @MainActor (Target) -> Bool,
                            answer: @escaping @MainActor ([Target], Reply) -> Void) {
        self.init(payload: AnyHashable(targets), isNothing: targets.isEmpty, question: question, facts: facts, verb: verb, account: account,
                  accepts: .yOnly, tone: tone, body: body, onQuery: nil) { reply in
            let held = targets.filter(stillValid), gone = targets.count - held.count
            guard !held.isEmpty else { return "\(Target.named(targets)) moved on; nothing was sent" }
            answer(held, reply)
            guard gone > 0 else { return nil }
            return "\(gone) of \(targets.count) \(Target.many) moved on; the other \(held.count == 1 ? "one was" : "\(held.count) were") sent"
        }
    }

    private init(payload: AnyHashable, isNothing: Bool, question: String, facts: [Fact], verb: String, account: String?, accepts: Accepts, tone: Tone,
                 body: Body, onQuery: (@MainActor (String) -> Void)?, settle: @escaping @MainActor (Reply) -> String?) {
        self.payload = payload; self.isNothing = isNothing; self.question = question; self.verb = verb; self.accepts = accepts
        self.tone = tone; self.body = body; self.onQuery = onQuery; self.settle = settle
        self.facts = facts + (account.map { [Fact(label: "As", value: $0)] } ?? [])
    }

    /// What only y does: red, or plain for one drawn as the primary (Merge).
    static func destroy<Target: KeyTarget>(_ target: Target, question: String, facts: [Fact] = [], verb: String, as account: String?, tone: Tone = .red,
                                           stillValid: @escaping @MainActor (Target) -> Bool,
                                           answer: @escaping @MainActor (Target) -> Void) -> KeyPrompt {
        KeyPrompt(target, question: question, facts: facts, verb: verb, as: account, accepts: .yOnly, tone: tone, stillValid: stillValid) { t, _ in answer(t) }
    }

    static func destroyAll<Target: KeyTarget>(_ targets: [Target], question: String, facts: [Fact] = [], verb: String, as account: String?,
                                              stillValid: @escaping @MainActor (Target) -> Bool,
                                              answer: @escaping @MainActor ([Target]) -> Void) -> KeyPrompt {
        KeyPrompt(each: targets, question: question, facts: facts, verb: verb, as: account, tone: .red, stillValid: stillValid) { t, _ in answer(t) }
    }

    static func approve(_ gate: GateTarget, question: String, facts: [Fact] = [], verb: String = "Approve", as account: String?,
                        stillValid: @escaping @MainActor (GateTarget) -> Bool, answer: @escaping @MainActor (GateTarget) -> Void) -> KeyPrompt {
        KeyPrompt(gate, question: question, facts: facts, verb: verb, as: account, accepts: .yOrReturn, stillValid: stillValid) { g, _ in answer(g) }
    }

    /// Several gates in one answer: y alone, even when only one was left.
    static func approveAll(_ gates: [GateTarget], question: String, facts: [Fact] = [], verb: String = "Approve all", as account: String?,
                           stillValid: @escaping @MainActor (GateTarget) -> Bool,
                           answer: @escaping @MainActor ([GateTarget]) -> Void) -> KeyPrompt {
        KeyPrompt(each: gates, question: question, facts: facts, verb: verb, as: account, stillValid: stillValid) { g, _ in answer(g) }
    }

    static func == (a: KeyPrompt, b: KeyPrompt) -> Bool {
        a.id == b.id && a.body == b.body && a.problem == b.problem
    }

    /// The desk's: what it was opened on is asked about now. What to say: nil when all of it was sent.
    @MainActor func send(_ answer: Reply) -> String? { settle(answer) }

    // MARK: - Its field

    var hasField: Bool {
        switch body {
        case .text: true
        case .pick(let pick): pick.search != .none
        case .none, .rows: false
        }
    }

    /// What is typed in it.
    @MainActor var text: String {
        get {
            switch body {
            case .text(let words): words.value
            case .pick(let pick): pick.query
            case .none, .rows: ""
            }
        }
        set {
            guard newValue != text else { return }
            switch body {
            case .text(var words):
                words.value = newValue
                body = .text(words)
            case .pick(var pick) where pick.search != .none:
                pick.query = newValue; pick.cursor = 0
                body = .pick(pick)
                if case .asks = pick.search { onQuery?(newValue) }
            default: return
            }
            problem = nil
        }
    }

    /// The list as its filter leaves it.
    var shownOptions: [Option] {
        guard case .pick(let pick) = body else { return [] }
        guard case .filter = pick.search, !pick.query.isEmpty else { return pick.options }
        return pick.options.filter { $0.title.localizedCaseInsensitiveContains(pick.query) }
    }

    /// What the surface found for a query; the cursor stays on its row.
    mutating func offer(_ options: [Option], status: String?) {
        guard case .pick(var pick) = body else { return }
        let shown = shownOptions
        let at = shown.indices.contains(pick.cursor) ? shown[pick.cursor].id : nil
        pick.options = options; pick.status = status
        body = .pick(pick)
        pick.cursor = shownOptions.firstIndex { $0.id == at } ?? 0
        body = .pick(pick)
    }

    // MARK: - Its keys

    mutating func take(_ input: KeyInput) -> Step {
        let stroke = input.stroke
        if stroke.command || stroke == KeyStroke(.tab) || stroke == KeyStroke(.tab, shift: true) { return .pass }
        if stroke == KeyStroke(.escape) { return .cancelled }
        if moves(stroke) { return .stay }
        // A key still held from the press that opened it, or typed with ⌥, answers nothing.
        guard !input.repeating, !input.option else { return .stay }
        if case .pick(let pick) = body, pick.search == .none, let step = pickKey(stroke, pick) { return step }
        if stroke == KeyStroke("n"), !hasField, declines { return .cancelled }
        if stroke == KeyStroke(.return) { return accepts == .yOrReturn ? submit() : .stay }
        if stroke == KeyStroke("y"), !hasField, answersYes { return submit() }
        return .stay
    }

    /// n says no to a question, not to a list of reasons.
    var declines: Bool {
        switch body {
        case .none: true
        case .pick: accepts == .yOnly
        case .text, .rows: false
        }
    }

    private var answersYes: Bool {
        switch body {
        case .none: true
        case .rows: accepts == .yOnly
        case .text, .pick: false
        }
    }

    /// A row's own key, else its digit where no row has one.
    private mutating func pickKey(_ stroke: KeyStroke, _ pick: Pick) -> Step? {
        let keyed = pick.options.contains { $0.key != nil }
        if keyed, let i = pick.options.firstIndex(where: { $0.key.map { KeyStroke($0) } == stroke }) { return choose(i) }
        guard !keyed, accepts == .yOrReturn, let digit = stroke.digit, pick.options.indices.contains(digit - 1), digit <= 9 else { return nil }
        return choose(digit - 1)
    }

    private mutating func choose(_ index: Int) -> Step {
        guard case .pick(var pick) = body else { return .stay }
        pick.cursor = index
        body = .pick(pick)
        return submit()
    }

    /// The answer as it stands: ↩, y, its button.
    mutating func submit() -> Step {
        problem = nil
        if isNothing {
            problem = "Nothing to answer for"
            return .stay
        }
        switch body {
        case .none: return .answered(.yes)
        case .text(let words):
            let text = words.value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let needed = words.needed, text.isEmpty else { return .answered(.text(text)) }
            problem = needed
        case .pick(let pick):
            let shown = shownOptions
            guard shown.indices.contains(pick.cursor) else { problem = "Nothing to pick"; return .stay }
            guard let off = shown[pick.cursor].off else { return .answered(.pick(shown[pick.cursor].id)) }
            problem = off
        case .rows(let rows):
            if let needed = rows.needed, !rows.rows.contains(where: { $0.values.isEmpty && $0.chosen != 0 }) {
                problem = needed
            } else {
                return .answered(.rows(Dictionary(rows.rows.map { ($0.id, $0.value) }) { a, _ in a }))
            }
        }
        return .stay
    }

    /// The cursor, held between the first row and the last.
    mutating func point(at index: Int) {
        switch body {
        case .pick(var pick):
            pick.cursor = max(0, min(shownOptions.count - 1, index))
            body = .pick(pick)
        case .rows(var rows):
            rows.cursor = max(0, min(rows.rows.count - 1, index))
            body = .rows(rows)
        case .none, .text: return
        }
        problem = nil
    }

    var cursor: Int? {
        switch body {
        case .pick(let pick): pick.cursor
        case .rows(let rows): rows.cursor
        case .none, .text: nil
        }
    }

    /// Walks a list or a row's values; whether the stroke did.
    private mutating func moves(_ stroke: KeyStroke) -> Bool {
        guard let cursor else { return false }
        switch stroke {
        case KeyStroke(.down): point(at: cursor + 1)
        case KeyStroke(.up): point(at: cursor - 1)
        case KeyStroke(.pageDown): point(at: cursor + 8)
        case KeyStroke(.pageUp): point(at: cursor - 8)
        case KeyStroke("j") where !hasField && !isRowKey("j"): point(at: cursor + 1)
        case KeyStroke("k") where !hasField && !isRowKey("k"): point(at: cursor - 1)
        case KeyStroke(.right), KeyStroke("l"), KeyStroke(.space): return cycle(1)
        case KeyStroke(.left), KeyStroke("h"): return cycle(-1)
        case KeyStroke("a"): return tickAll()
        default: return false
        }
        return true
    }

    private func isRowKey(_ c: Character) -> Bool {
        if case .pick(let pick) = body { pick.options.contains { $0.key == c } } else { false }
    }

    private mutating func cycle(_ by: Int) -> Bool {
        guard case .rows(var rows) = body, rows.rows.indices.contains(rows.cursor) else { return false }
        let n = max(2, rows.rows[rows.cursor].values.count)
        rows.rows[rows.cursor].chosen = (rows.rows[rows.cursor].chosen + by + n) % n
        body = .rows(rows)
        problem = nil
        return true
    }

    /// A row clicked: it ticks, or takes its next value.
    mutating func toggle(_ index: Int) {
        point(at: index)
        _ = cycle(1)
    }

    private mutating func tickAll() -> Bool {
        guard case .rows(var rows) = body else { return false }
        let ticks = rows.rows.indices.filter { rows.rows[$0].values.isEmpty }
        let on = ticks.allSatisfy { rows.rows[$0].chosen != 0 } ? 0 : 1
        for i in ticks { rows.rows[i].chosen = on }
        body = .rows(rows)
        problem = nil
        return true
    }
}

extension KeyRisk {
    /// Whether a key of this risk may act through that prompt: a destructive one only where ↩ can't answer.
    func accepts(_ prompt: KeyPrompt) -> Bool { self != .destructive || prompt.accepts == .yOnly }
}
