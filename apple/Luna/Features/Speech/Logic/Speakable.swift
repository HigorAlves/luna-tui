import Foundation
import LunaDesign

/// A reply as words to say (Labs: Session tools, the Ghostex study's pin 34):
/// code blocks and tables named, not read; a link its words, a URL "a link";
/// a path its file name. Pure; `ReadAloud` says it on the Mac's voices.
enum Speakable {
    /// Read a reply that lands while the window is in the background: off unless the user turns it on.
    nonisolated static let backgroundDefault = false
    nonisolated static let backgroundKey = "agents.readAloud.background"

    /// How fast a voice says words, for the bar's length: about 150 a minute.
    nonisolated static let wordsPerSecond = 2.5

    nonisolated static func text(_ markdown: String) -> String {
        var lines: [String] = []
        for block in MarkdownParser.parse(markdown) {
            switch block {
            case .heading(_, let run), .paragraph(let run), .quote(let run): lines.append(sentence(run))
            case .bullets(let items), .numbered(let items): lines += items.map(sentence)
            case .code: lines.append("A code block.")
            case .table: lines.append("A table.")
            case .rule: continue
            }
        }
        return lines.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// A run as one sentence: Markdown's marks off, URLs and paths shortened, a capital and a stop.
    private nonisolated static func sentence(_ run: String) -> String {
        var words = String(MarkdownParser.inline(run).characters)
        words = words.replacing(#/https?://\S+/#) { _ in "a link" }
        words = words.replacing(#/(?:[\w.@+-]*/)+([\w@+-][\w.@+-]*\.[A-Za-z0-9]+)(?::\d+(?::\d+)?)?/#) { String($0.output.1) }
        words = words.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        // A link's words ending a sentence keep its stop; one that ended on a URL gets one.
        if words.hasSuffix("a link.") == false, let last = words.last, !".!?:".contains(last) { words += "." }
        guard let first = words.first else { return "" }
        return first.uppercased() + words.dropFirst()
    }

    /// About how long a voice takes over the words, in whole seconds.
    nonisolated static func seconds(_ words: String) -> Int {
        let count = words.split(whereSeparator: { $0.isWhitespace }).count
        return Int((Double(count) / wordsPerSecond).rounded())
    }

    nonisolated static func clock(_ seconds: Int) -> String { "\(seconds / 60):" + String(format: "%02d", seconds % 60) }

    /// "Reading the reply · 0:12 of 0:48".
    nonisolated static func progress(spoken: Int, of total: Int) -> String {
        "Reading the reply · \(clock(spoken)) of \(clock(total))"
    }

    /// A reply is said without a click only with the setting on, and only while Luna is in the background.
    nonisolated static func readsByItself(setting: Bool, appActive: Bool) -> Bool { setting && !appActive }
}
