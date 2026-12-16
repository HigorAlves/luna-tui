import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// What every surface must hold, whatever it knows: its suite says
/// `#expect(KeyAudit.problems(BoardKeys.self, facts: …) == [])`.
enum KeyAudit {
    static let longest = 40
    static let longestWord = 14

    /// What a composition must hold: the parts a view hands `KeySource`, one
    /// after another, as the desk sees them.
    static func problems(composed parts: [[KeyRow]]) -> [String] {
        var seen: [KeyRow.ID: String] = [:], out: [String] = []
        for row in parts.joined() {
            if let other = seen[row.id] { out.append("two rows share an id: \(other), \(row.label)") } else { seen[row.id] = row.label }
        }
        return out
    }

    static func problems<S: KeySurface>(_ surface: S.Type, facts: [S.Facts]) -> [String] {
        var out: [String] = []
        for action in S.Action.allCases where !S.bindings.contains(where: { $0.action == action }) {
            out.append("\(action) has no binding")
        }
        for b in S.bindings {
            if b.sequences.isEmpty { out.append("\(b.keys) is not a key") }
            if b.label.isEmpty { out.append("\(b.keys) has no label") }
            if b.label.count > longest { out.append("\(b.label) is over \(longest) characters") }
            let inMenu = b.sequences.contains { if case .menu = $0 { true } else { (b.group == .gate || b.group == .item) && $0.menuStroke != nil } }
            if inMenu, b.symbol == nil {
                out.append("\(b.label) has no glyph for the menu")
            }
            if b.group.folds, (b.word ?? "").isEmpty || (b.word ?? "").count > longestWord { out.append("\(b.label) has no short word for a legend") }
            if let command = b.command, PaletteCommands.named(command) == nil { out.append(":\(command) is not a command") }
        }
        // A prefix and a key of its own on the same letter: the second could never be pressed.
        let all = S.bindings.flatMap(\.sequences)
        for case .chord(let prefix, _) in all where all.contains(.one(prefix)) { out.append("\(prefix.keycap) is a key and a prefix") }
        for f in facts {
            var on: [KeySequence: String] = [:]
            for row in S.rows(f) {
                if case .off(let why) = row.availability, why.trimmingCharacters(in: .whitespaces).isEmpty { out.append("\(row.label) is off without a reason") }
                guard row.isOn else { continue }
                for s in row.sequences {
                    if let other = on[s] { out.append("\(s.keycap) is both \(other) and \(row.label)") }
                    on[s] = row.label
                }
            }
            let menu = KeyTable([S.rows(f)]).menu.filter(\.isOn)
            for (i, row) in menu.enumerated() {
                let strokes = row.sequences.compactMap(\.menuStroke)
                for other in menu[(i + 1)...] where other.sequences.compactMap(\.menuStroke).contains(where: strokes.contains) {
                    out.append("the menu has two rows on \(strokes.map(\.keycap).joined(separator: " ")): \(row.label), \(other.label)")
                }
            }
        }
        return Array(Set(out)).sorted()
    }
}
