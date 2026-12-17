import Foundation

/// What the error moment is titled by: the step that failed, not the
/// "⚠ failed" marker that follows it.
enum ErrorTitle {
    static func from(steps: [String]) -> String {
        let failed = { (s: String) in s.hasPrefix("⚠") }
        if let marker = steps.lastIndex(where: failed), marker > 0, !failed(steps[marker - 1]) {
            return steps[marker - 1]
        }
        return steps.last(where: { !failed($0) }) ?? "Something went wrong."
    }
}

/// How long a turn ran, in a few words: "42 s", "6 min", "1 h 5 min".
enum TurnDuration {
    static func text(seconds: Int) -> String {
        if seconds < 60 { return "\(seconds) s" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes) min" }
        let rest = minutes % 60
        return rest == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(rest) min"
    }
}
