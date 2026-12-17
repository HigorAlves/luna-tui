import AppKit
import LunaDesign
import SwiftUI

/// Code as coloured text: the lexer's runs in one theme that reads on a plain row and on the green and red of an added or removed
/// line (hues that stay clear of both: violet, blue, amber, teal). One function draws every diff and code block; the runs are
/// kept per (language, line) in a bounded cache so a long diff scrolls as it did, and are made only for the rows drawn.
public enum SyntaxText {
    /// The colours, light and dark.
    private static func colour(_ light: UInt32, _ dark: UInt32) -> Color {
        func ns(_ v: UInt32) -> NSColor { NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: 1) }
        return Color(nsColor: NSColor(name: nil) { a in a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? ns(dark) : ns(light) })
    }

    private static let keyword = colour(0x7B3FC4, 0xD2A8FF)
    private static let string = colour(0x1D5FA8, 0x8CC6FF)
    private static let number = colour(0xB45309, 0xF0B35E)
    private static let type = colour(0x0F766E, 0x5EEAD4)
    private static let function = colour(0x3F3FB8, 0xB4B9FF)
    private static let property = colour(0x8A3B6E, 0xF0A8D4)
    private static let comment = colour(0x6B7280, 0x8E96A3)
    private static let op = colour(0x6B7280, 0x9AA1AD)

    private static func ink(_ k: SyntaxKind) -> Color? {
        switch k {
        case .plain: nil
        case .keyword, .tag: keyword
        case .string: string
        case .comment: comment
        case .number: number
        case .type, .attribute: type
        case .function: function
        case .property: property
        case .op: op
        }
    }

    /// `text` coloured by `language`; `dimmed` for a removed line, the same colours a little quieter.
    public static func attributed(_ text: String, language: SyntaxLanguage, dimmed: Bool = false) -> AttributedString {
        let runs = Cache.shared.runs(text, language)
        guard !runs.isEmpty else { return AttributedString(text) }
        let chars = Array(text)
        var out = AttributedString()
        var at = 0
        func plain(_ a: Int, _ b: Int) { if b > a { out += AttributedString(String(chars[a..<b])) } }
        for run in runs where run.range.lowerBound >= at && run.range.upperBound <= chars.count {
            plain(at, run.range.lowerBound)
            var piece = AttributedString(String(chars[run.range]))
            if let c = ink(run.kind) { piece.foregroundColor = dimmed ? c.opacity(0.8) : c }
            out += piece
            at = run.range.upperBound
        }
        plain(at, chars.count)
        return out
    }

    public static func attributed(_ text: String, path: String?, dimmed: Bool = false) -> AttributedString {
        attributed(text, language: SyntaxLanguage.forPath(path), dimmed: dimmed)
    }

    /// Several lines, a block comment carried from one to the next: a code block's.
    public static func attributed(block code: String, language: SyntaxLanguage) -> AttributedString {
        guard language != .plain, code.count <= 60_000 else { return AttributedString(code) }
        var out = AttributedString()
        var state = SyntaxState.normal
        let lines = code.split(separator: "\n", omittingEmptySubsequences: false)
        for (i, line) in lines.enumerated() {
            let text = String(line)
            let (runs, next) = SyntaxHighlighter.tokens(text, language, state: state)
            state = next
            let chars = Array(text)
            var at = 0
            for run in runs where run.range.lowerBound >= at && run.range.upperBound <= chars.count {
                if run.range.lowerBound > at { out += AttributedString(String(chars[at..<run.range.lowerBound])) }
                var piece = AttributedString(String(chars[run.range]))
                if let c = ink(run.kind) { piece.foregroundColor = c }
                out += piece
                at = run.range.upperBound
            }
            if at < chars.count { out += AttributedString(String(chars[at...])) }
            if i < lines.count - 1 { out += AttributedString("\n") }
        }
        return out
    }

    /// Runs per (language, line), at most `limit` of them: past it the oldest half goes.
    public final class Cache: @unchecked Sendable {
        public static let shared = Cache()
        public nonisolated static let limit = 4_000
        private struct Key: Hashable { let language: SyntaxLanguage; let text: String }
        private var store: [Key: [SyntaxRun]] = [:]
        private var order: [Key] = []
        private let lock = NSLock()

        public var count: Int { lock.withLock { store.count } }

        public func runs(_ text: String, _ language: SyntaxLanguage) -> [SyntaxRun] {
            let key = Key(language: language, text: text)
            if let hit = lock.withLock({ store[key] }) { return hit }
            let made = SyntaxHighlighter.tokens(text, language).runs
            lock.withLock {
                if store.count >= Self.limit {
                    for old in order.prefix(Self.limit / 2) { store[old] = nil }
                    order.removeFirst(min(Self.limit / 2, order.count))
                }
                store[key] = made
                order.append(key)
            }
            return made
        }
    }
}
