import Foundation

/// Text that goes out from here, or is shown before it does: the same value for both. Nothing is in it that
/// nobody sees: no control, format or default-ignorable scalar (zero widths, tags, variation selectors,
/// fillers, bidirectional marks), no more marks on a letter than a language writes. A joiner stays inside an
/// emoji and, between letters, in the scripts written with one.
public enum OutgoingText {
    /// Marks one base may carry.
    public static let marksAtMost = 4
    /// Blanks in a row, and line breaks: no more, so nothing is pushed out of sight by them.
    public static let blanksAtMost = 16, breaksAtMost = 3
    /// Scalars, then bytes: a count of characters says nothing of what is sent.
    public static func fits(_ text: String, scalars: Int) -> Bool { text.unicodeScalars.count <= scalars && text.utf8.count <= scalars * 4 }

    /// With its lines.
    public static func block(_ text: String) -> String {
        fold(clean(text.replacingOccurrences(of: "\r\n", with: "\n"), lines: true))
    }

    /// Whether a text holds a scalar that isn't shown: what a machine has and a card can't show as it is.
    public static func hides(_ text: String) -> Bool {
        let plain = text.replacingOccurrences(of: "\r\n", with: "\n")
        return Array(clean(plain, lines: true).unicodeScalars) != Array(plain.unicodeScalars.map { $0.properties.generalCategory == .spaceSeparator ? " " : $0 })
    }

    /// So many blanks in a row, and so many empty lines: one of blanks alone is empty.
    private static func fold(_ text: String) -> String {
        var out = "", breaks = 0
        for (i, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let empty = line.allSatisfy { $0 == " " || $0 == "\t" }
            if i > 0 {
                breaks = breaks + 1
                if breaks <= breaksAtMost { out.append("\n") }
            }
            guard !empty else { continue }
            breaks = 0
            var run = 0
            for c in line {
                run = c == " " || c == "\t" ? run + 1 : 0
                if run <= blanksAtMost { out.append(c) }
            }
        }
        return out
    }

    /// On one line, at most `max` scalars.
    public static func line(_ text: String, max: Int = .max) -> String {
        let flat = clean(text, lines: false).split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        guard flat.unicodeScalars.count > max else { return flat }
        return String(String.UnicodeScalarView(flat.unicodeScalars.prefix(Swift.max(0, max - 1)))) + "…"
    }

    private static func clean(_ text: String, lines: Bool) -> String {
        let all = Array(text.unicodeScalars)
        var out = String.UnicodeScalarView(), marks = 0, hasBase = false
        for (i, s) in all.enumerated() {
            let kind = s.properties.generalCategory
            switch s.value {
            case 0x0A, 0x0D, 0x85, 0x2028, 0x2029:
                out.append(lines && s.value != 0x85 && s.value != 0x0D ? "\n" : " ")
                (marks, hasBase) = (0, false)
                continue
            case 0x09:
                out.append(lines ? "\t" : " ")
                (marks, hasBase) = (0, false)
                continue
            // A blank that isn't a space.
            case 0x2800:
                out.append(" ")
                (marks, hasBase) = (0, false)
                continue
            case 0x200D where joinsEmoji(all, i) || spells(all, i), 0xFE0F where presentsEmoji(all, i), 0x200C where joinsLetters(all, i):
                out.append(s)
                continue
            default: break
            }
            switch kind {
            case .control, .format, .surrogate, .privateUse, .unassigned, .lineSeparator, .paragraphSeparator: continue
            default: break
            }
            guard !s.properties.isDefaultIgnorableCodePoint else { continue }
            // Every script's blank is a space.
            if kind == .spaceSeparator {
                out.append(" ")
                (marks, hasBase) = (0, false)
                continue
            }
            if kind == .nonspacingMark || kind == .enclosingMark || kind == .spacingMark {
                marks += 1
                guard hasBase, marks <= marksAtMost else { continue }
            } else {
                (marks, hasBase) = (0, kind != .spaceSeparator)
            }
            out.append(s)
        }
        return String(out)
    }

    private static func isEmoji(_ s: Unicode.Scalar) -> Bool { s.value > 0xFF && s.properties.isEmoji }
    private static func isModifier(_ s: Unicode.Scalar) -> Bool { s.value == 0xFE0F || s.properties.isEmojiModifier }

    /// Between two emoji, the first with its own selector or skin tone.
    private static func joinsEmoji(_ all: [Unicode.Scalar], _ i: Int) -> Bool {
        guard i > 0, i + 1 < all.count, isEmoji(all[i + 1]), !isModifier(all[i + 1]) else { return false }
        var at = i - 1
        while at > 0, isModifier(all[at]) { at -= 1 }
        return isEmoji(all[at])
    }

    /// After an emoji, or a digit that becomes a keycap.
    private static func presentsEmoji(_ all: [Unicode.Scalar], _ i: Int) -> Bool {
        guard i > 0 else { return false }
        if isEmoji(all[i - 1]) { return !isModifier(all[i - 1]) }
        return all[i - 1].properties.isEmoji && i + 1 < all.count && all[i + 1].value == 0x20E3
    }

    /// Between two letters (or a letter's mark) of one script written with it.
    private static func joinsLetters(_ all: [Unicode.Scalar], _ i: Int) -> Bool {
        guard i > 0, i + 1 < all.count, let before = script(all[i - 1]), let after = script(all[i + 1]) else { return false }
        return before == after
    }

    /// After a virama on a letter of its script: a half form, a chillu, a conjunct. One of them.
    private static func spells(_ all: [Unicode.Scalar], _ i: Int) -> Bool {
        guard i > 1, all[i - 1].properties.canonicalCombiningClass == .virama, let virama = script(all[i - 1]), virama >= firstVirama else { return false }
        var at = i - 2
        while at > 0, all[at].properties.generalCategory == .nonspacingMark { at -= 1 }
        return all[at].properties.generalCategory == .otherLetter && script(all[at]) == virama
    }

    /// From here on in `joining`, the scripts that have a virama.
    private static let firstVirama = 4
    private static let joining: [ClosedRange<UInt32>] = [0x0600...0x06FF, 0x0750...0x077F, 0x08A0...0x08FF, 0x0700...0x074F, 0x0900...0x097F, 0x0980...0x09FF, 0x0A00...0x0A7F,
                                                        0x0A80...0x0AFF, 0x0B00...0x0B7F, 0x0B80...0x0BFF, 0x0C00...0x0C7F, 0x0C80...0x0CFF, 0x0D00...0x0D7F, 0x0D80...0x0DFF]
    private static func script(_ s: Unicode.Scalar) -> Int? {
        switch s.properties.generalCategory {
        case .otherLetter, .nonspacingMark, .spacingMark: joining.firstIndex { $0.contains(s.value) }
        default: nil
        }
    }
}
