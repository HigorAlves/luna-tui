import Foundation

/// A long prompt in the thread (Labs: Session tools): over 12 lines or 900 characters it folds
/// to its first 6 lines, with "Show all N lines".
enum LongPrompt {
    nonisolated static let maxLines = 12
    nonisolated static let maxCharacters = 900
    nonisolated static let shownLines = 6
    /// A fold of one very long line is cut here.
    nonisolated static let shownCharacters = 600

    nonisolated static func lines(_ text: String) -> [Substring] {
        text.split(separator: "\n", omittingEmptySubsequences: false)
    }

    nonisolated static func folds(_ text: String) -> Bool {
        text.count > maxCharacters || lines(text).count > maxLines
    }

    nonisolated static func folded(_ text: String) -> String {
        let head = lines(text).prefix(shownLines).joined(separator: "\n")
        guard head.count > shownCharacters else { return head }
        return String(head.prefix(shownCharacters)).trimmingCharacters(in: .whitespaces) + "…"
    }

    nonisolated static func showAll(_ text: String) -> String {
        let n = lines(text).count
        return "Show all \(n) line\(n == 1 ? "" : "s")"
    }
}
