import Foundation

/// The Floor's numbers in words: "–" when there is none.
public enum OpsNumbers {
    public static let none = "–"

    /// "450 ms", "1.2 s", "34 m", "1.5 h".
    public static func duration(_ ms: Double?) -> String {
        guard let ms, ms.isFinite else { return none }
        if ms < 1000 { return "\(Int(ms.rounded())) ms" }
        let (value, unit) = ms < 60_000 ? (ms / 1000, "s") : ms < 3_600_000 ? (ms / 60_000, "m") : (ms / 3_600_000, "h")
        return trimmed(value) + " " + unit
    }

    /// "83%".
    public static func percent(_ share: Double?) -> String { share.map { $0.isFinite ? "\(Int(($0 * 100).rounded()))%" : none } ?? none }
    /// "$1.23".
    public static func dollars(_ usd: Double?) -> String { usd.map { $0.isFinite ? String(format: "$%.2f", $0) : none } ?? none }
    public static func count(_ n: Double?) -> String { n.map { $0.isFinite ? trimmed($0) : none } ?? none }

    /// "48K", "1.2M".
    public static func compact(_ n: Double) -> String {
        guard n.isFinite else { return none }
        return n >= 1_000_000 ? trimmed(n / 1_000_000) + "M" : n >= 1000 ? trimmed(n / 1000) + "K" : "\(Int(n.rounded()))"
    }

    private static func trimmed(_ value: Double) -> String {
        let text = value < 10 ? String(format: "%.1f", value) : String(format: "%.0f", value)
        return text.hasSuffix(".0") ? String(text.dropLast(2)) : text
    }
}
