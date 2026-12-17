import Foundation

struct KeySection: Hashable, Sendable {
    let heading: String
    let rows: [KeyRow]
    /// A dense group folded to a legend, each key with its word; its rows are left out.
    var strip: [KeyRow]? = nil
}

/// What a press means: nothing here, taken but nothing runs, a row to run, or a row that is off and why.
enum KeyMatch: Hashable, Sendable {
    case none, inert
    case run(KeyRow)
    case off(KeyRow, String)
}

/// The keys of what is in front, as they stand now: what dispatch, the
/// sheet, the footer, the x menu and the which-key strip all read. The first
/// surface beats the ones after it: a key it binds is its own whether it is
/// on, off or hidden, so a key never changes meaning with the state.
struct KeyTable: Hashable, Sendable {
    /// What shows, hidden rows left out.
    let rows: [KeyRow]

    init(_ surfaces: [[KeyRow]]) {
        var claimed: Set<KeySequence> = []
        var out: [KeyRow] = []
        for surface in surfaces {
            for var row in surface {
                let free = row.sequences.filter { !Self.taken($0, by: claimed) }
                if free.count < row.sequences.count {
                    guard !free.isEmpty else { continue }
                    row.sequences = free
                    row.keycap = free.map(\.keycap).joined(separator: " ")
                }
                if row.availability != .hidden { out.append(row) }
            }
            claimed.formUnion(surface.flatMap(\.sequences))
        }
        rows = out
    }

    private static func taken(_ s: KeySequence, by claimed: Set<KeySequence>) -> Bool {
        if claimed.contains(s) { return true }
        switch s {
        // A key of its own above is no prefix here, and a prefix above is no key here.
        case .chord(let prefix, _): return claimed.contains(.one(prefix))
        case .one(let stroke): return claimed.contains { if case .chord(stroke, _) = $0 { true } else { false } }
        case .menu: return false
        }
    }

    // MARK: - Dispatch

    func resolve(_ input: KeyInput) -> KeyMatch { resolve(input, as: .one(input.stroke)) }

    func resolve(_ prefix: KeyStroke, _ second: KeyInput) -> KeyMatch { resolve(second, as: .chord(prefix, second.stroke)) }

    private func resolve(_ input: KeyInput, as sequence: KeySequence) -> KeyMatch {
        guard !input.option || input.stroke.isSymbol else { return .none }
        let found = rows.filter { $0.sequences.contains(sequence) }
        guard let row = found.first(where: \.isOn) ?? found.first else { return .none }
        if input.repeating, row.group != .move { return .inert }
        if let why = row.reason { return .off(row, why) }
        return .run(row)
    }

    /// Whether a two-key sequence here starts with it.
    func isPrefix(_ stroke: KeyStroke) -> Bool {
        rows.contains { $0.sequences.contains { if case .chord(stroke, _) = $0 { true } else { false } } }
    }

    // MARK: - What the views read

    /// The strip after a prefix: the second keys and what each does.
    func whichKey(_ prefix: KeyStroke) -> [(key: String, row: KeyRow)] {
        rows.flatMap { row in
            row.sequences.compactMap { s -> (key: String, row: KeyRow)? in
                if case .chord(prefix, let second) = s { (second.keycap, row) } else { nil }
            }
        }
    }

    /// The sheet: a section per group with a row, narrowed to the rows whose
    /// keys, label, command or reason hold the query. Short, a group of many
    /// obvious keys (moving, filtering, the views, the app's) folds to one line
    /// of the ones that work; a search and the long form show every row.
    func sections(matching query: String = "", long: Bool = true) -> [KeySection] {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        let shown = needle.isEmpty ? rows : rows.filter { row in
            [row.keycap, row.label, row.command ?? "", row.reason ?? ""].contains { $0.lowercased().contains(needle) }
        }
        let scope = rows.first?.id.scope ?? .shell
        return KeyGroup.allCases.compactMap { group in
            let inGroup = shown.filter { $0.group == group }
            guard !inGroup.isEmpty else { return nil }
            let heading = group.heading(in: scope)
            let on = inGroup.filter(\.isOn)
            if !long, needle.isEmpty, group.folds, on.count > Self.foldsPast {
                return KeySection(heading: heading, rows: [], strip: on)
            }
            return KeySection(heading: heading, rows: inGroup)
        }
    }

    /// More working rows than this fold.
    static let foldsPast = 3

    /// The heaviest keys that work now; a menu-only key is not one you press,
    /// ? is the footer's own tail, and the window's ⌘1–⌘6 are the switch's.
    func footer(_ limit: Int) -> [KeyRow] {
        let pressed = rows.filter { row in
            row.isOn && row.id.scope != .window && KeyShell.action(of: row.id, part: row.id.part) != .help
                && row.sequences.contains { if case .menu = $0 { false } else { true } }
        }
        return Array(pressed.enumerated().sorted { ($1.element.weight, $0.offset) < ($0.element.weight, $1.offset) }.map(\.element).prefix(limit))
    }

    /// The x menu: its own keys first, then the keys that act on the item, off
    /// ones with why, and the ones that destroy last.
    var menu: [KeyRow] {
        let own = rows.filter { $0.sequences.contains { if case .menu = $0 { true } else { false } } }
        let all = own + rows.filter { row in
            (row.group == .gate || row.group == .item) && !own.contains(row) && row.sequences.contains { $0.menuStroke != nil }
        }
        // What destroys is set apart, last.
        return all.filter { $0.risk != .destructive } + all.filter { $0.risk == .destructive }
    }

    /// The menu's row for a key pressed while it is open.
    func menuRow(for stroke: KeyStroke) -> KeyRow? {
        let found = menu.filter { $0.sequences.contains { $0.menuStroke == stroke } }
        return found.first(where: \.isOn) ?? found.first
    }
}
