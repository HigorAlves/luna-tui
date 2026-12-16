import SwiftUI

/// A polish as a proofreader marks it: the words that go, struck; the words
/// that come, marked; a fix the user dropped leaves the words as they were.
enum DiffText {
    struct Run: Equatable {
        enum Role: Equatable { case plain, removed, inserted }
        var text: String
        var role: Role
    }

    nonisolated static func runs(_ text: String, fixes: [Fix]) -> [Run] {
        let ns = text as NSString
        var out: [Run] = []
        var cursor = 0
        for fix in fixes.filter(\.isOn).sorted(by: { $0.range.location < $1.range.location })
        where fix.range.location >= cursor && NSMaxRange(fix.range) <= ns.length {
            if fix.range.location > cursor {
                out.append(Run(text: ns.substring(with: NSRange(location: cursor, length: fix.range.location - cursor)), role: .plain))
            }
            if fix.range.length > 0 { out.append(Run(text: ns.substring(with: fix.range), role: .removed)) }
            if !fix.replacement.isEmpty { out.append(Run(text: fix.replacement, role: .inserted)) }
            cursor = NSMaxRange(fix.range)
        }
        if cursor < ns.length { out.append(Run(text: ns.substring(from: cursor), role: .plain)) }
        return out
    }

    nonisolated static func attributed(_ text: String, fixes: [Fix], removed: Color, inserted: Color,
                                       insertedWash: Color) -> AttributedString {
        var out = AttributedString()
        for run in runs(text, fixes: fixes) {
            var piece = AttributedString(run.text)
            switch run.role {
            case .plain:
                break
            case .removed:
                piece.foregroundColor = removed
                piece.strikethroughStyle = .single
            case .inserted:
                piece.foregroundColor = inserted
                piece.backgroundColor = insertedWash
                piece.underlineStyle = .single
            }
            out += piece
        }
        return out
    }
}
