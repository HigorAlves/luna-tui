import Foundation

extension Date {
    /// The short "time since" ladder used by the integration cards.
    ///
    /// Under a minute some places say "just now" and some "now", so the label
    /// is a parameter.
    func shortAgo(from reference: Date = Date(), underAMinute: String = "just now") -> String {
        let seconds = Int(reference.timeIntervalSince(self))
        // The largest unit that fits at least once: 59m, then 1h … 23h, then 1d.
        for (unit, letter) in [(86_400, "d"), (3_600, "h"), (60, "m")] where seconds >= unit {
            return "\(seconds / unit)\(letter)"
        }
        return underAMinute
    }
}
