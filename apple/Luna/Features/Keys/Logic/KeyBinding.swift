import Foundation

/// Where a key is read. The sheet and the rows are named after it.
enum KeyScope: String, CaseIterable, Hashable, Sendable {
    case board, ticket, inbox, pulls, slack, watches, jira
    case tickets, backlog, economy, compliance, floor, running, digest, design, repos, log
    /// Settings → Machine → Projects, and a project's modal.
    case projects, project
    /// The views' own keys (F I P …), under the surface in front.
    case views
    /// The keys that open the registry's own surfaces: ? : x (`KeyShell`).
    case shell
    /// Luna's window's modes, ⌘1–⌘6 (`WindowModeKeys`).
    case window

    var title: String {
        switch self {
        case .board: "Board"
        case .ticket: "Ticket"
        case .inbox: "Inbox"
        case .pulls: "Pulls"
        case .slack: "Slack"
        case .watches: "Watches"
        case .jira: "Jira"
        case .tickets: "Tickets"
        case .backlog: "Backlog"
        case .economy: "Economy"
        case .compliance: "Compliance"
        case .floor: "Floor"
        case .running: "Running"
        case .digest: "Digest"
        case .design: "Design report"
        case .repos: "Repositories"
        case .log: "Log"
        case .projects: "Projects"
        case .project: "Project"
        case .views: "Views"
        case .shell: "App"
        case .window: "Window"
        }
    }
}

/// The sheet's headings, in its order.
enum KeyGroup: Int, CaseIterable, Hashable, Sendable {
    case gate, item, move, filter, views, marks, app

    /// Dense groups whose keys are obvious: a line of them is enough.
    var folds: Bool {
        switch self {
        case .move, .filter, .views, .app: true
        case .gate, .item, .marks: false
        }
    }

    /// The item group is named after what the surface holds.
    func heading(in scope: KeyScope) -> String {
        switch self {
        case .gate: "Gate"
        case .item:
            switch scope {
            case .pulls: "Pull request"
            case .backlog: "Item"
            case .economy: "Row"
            case .compliance: "Draft"
            case .slack: "Message"
            case .watches: "Watch"
            case .jira: "Issue"
            case .repos: "Repository"
            case .design: "Report"
            default: "Ticket"
            }
        case .move: "Move"
        case .filter: "Filter and order"
        case .views: "Views"
        case .marks: "Marks"
        case .app: "App"
        }
    }
}

/// Whether a key works right now: yes, no and why, or it isn't this state's and isn't shown.
enum KeyAvailability: Hashable, Sendable {
    case on
    case off(String)
    case hidden
}

/// What a key asks before it acts: nothing, a prompt, or a prompt only y answers (`KeyPrompt`).
enum KeyRisk: Hashable, Sendable {
    case none, confirm, destructive
}

/// One meaning of a key on a surface. One per meaning, not per key: `a` has
/// one entry per gate, with `when`s that never hold at once, so the sheet
/// and the footer say the one that applies.
struct KeyBinding<Action: Hashable & Sendable, Facts>: Sendable {
    let action: Action
    /// `"a"`, `"h / left"`, `"gg"`, `"1-8"`, `"ctrl+d"`, `"x P"` (`KeySequence.parse`).
    let keys: String
    /// At most 40 characters: the sheet, the footer and the menu show it whole.
    let label: String
    let group: KeyGroup
    /// What the footer shows first.
    let weight: Int
    /// The `:` command that does the same, by its name in `PaletteCommands`.
    let command: String?
    let risk: KeyRisk
    /// Its glyph in the x menu, an SF Symbol: every key that acts on the item has one.
    let symbol: String?
    /// A word or two for a legend ("by stage", "next"): the keys of a group
    /// that folds have one, or a reader sees a bare "gs".
    let word: String?
    let when: @Sendable (Facts) -> KeyAvailability
    /// `keys`, parsed once; empty when they are not keys (an audit fails on it).
    let sequences: [KeySequence]

    init(_ action: Action, _ keys: String, _ label: String, _ group: KeyGroup, weight: Int = 0, command: String? = nil,
         risk: KeyRisk = .none, symbol: String? = nil, word: String? = nil,
         when: @escaping @Sendable (Facts) -> KeyAvailability = { _ in .on }) {
        self.action = action; self.keys = keys; self.label = label; self.group = group; self.weight = weight
        self.command = command; self.risk = risk; self.symbol = symbol; self.word = word; self.when = when
        sequences = KeySequence.parse(keys) ?? []
    }
}

/// A surface's keys: what each does, as data. `Facts` is what their `when`s read.
protocol KeySurface {
    associatedtype Action: CaseIterable & Hashable & Sendable
    associatedtype Facts
    static var scope: KeyScope { get }
    static var bindings: [KeyBinding<Action, Facts>] { get }
}

extension KeySurface {
    /// Every binding as it stands for these facts, hidden ones too: a hidden
    /// key is still the surface's (`KeyTable`).
    /// `part` is which of the surfaces in front it is (`KeySource`), so two of
    /// them never share a row's id, whatever scope they are in.
    static func rows(_ facts: Facts, part: Int = 0) -> [KeyRow] {
        bindings.enumerated().map { i, b in
            KeyRow(id: .init(part: part, scope: scope, index: i), keycap: KeySequence.keycap(b.keys), sequences: b.sequences, label: b.label,
                   group: b.group, weight: b.weight, command: b.command, risk: b.risk, symbol: b.symbol, word: b.word, availability: b.when(facts))
        }
    }

    static func action(of id: KeyRow.ID, part: Int = 0) -> Action? {
        id.part == part && id.scope == scope && bindings.indices.contains(id.index) ? bindings[id.index].action : nil
    }
}

/// A binding with its surface's types erased, as it stands now.
struct KeyRow: Identifiable, Hashable, Sendable {
    struct ID: Hashable, Sendable {
        let part: Int
        let scope: KeyScope
        let index: Int
    }

    let id: ID
    var keycap: String
    var sequences: [KeySequence]
    let label: String
    let group: KeyGroup
    let weight: Int
    let command: String?
    let risk: KeyRisk
    var symbol: String?
    var word: String?
    let availability: KeyAvailability

    var isOn: Bool { availability == .on }

    /// Beside its key in a legend.
    var legend: String { word ?? label }

    /// The label as a row's title: sentence case, and one that asks first
    /// ends in "…". A legend has its word.
    var title: String { label.sentence + (risk == .none || label.hasSuffix("…") ? "" : "…") }

    /// Why it is off; nil when it isn't.
    var reason: String? { if case .off(let why) = availability { why } else { nil } }
}

extension String {
    /// Its first letter in upper case, the rest as written.
    var sentence: String { prefix(1).uppercased() + dropFirst() }
}
