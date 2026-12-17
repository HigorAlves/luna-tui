import Foundation

/// The chat tools' four priorities, P0 the most pressing.
enum ChatPriority: String, CaseIterable, Codable, Comparable, Sendable {
    case p0 = "P0", p1 = "P1", p2 = "P2", p3 = "P3"

    var rank: Int {
        switch self {
        case .p0: 0
        case .p1: 1
        case .p2: 2
        case .p3: 3
        }
    }

    var label: String { rawValue }

    static func < (a: ChatPriority, b: ChatPriority) -> Bool { a.rank < b.rank }

    /// The more pressing of two; nil is "no opinion".
    static func higher(_ a: ChatPriority?, _ b: ChatPriority?) -> ChatPriority? {
        guard let a else { return b }
        guard let b else { return a }
        return a.rank <= b.rank ? a : b
    }
}

/// Quiet hours, local time, as minutes after midnight: half open, a window
/// across midnight (20:00 – 08:00) wraps. Only notices other than P0 stay
/// quiet in it; the reply clocks keep running.
struct ChatQuietHours: Codable, Equatable, Sendable {
    var start: Int
    var end: Int

    static let standard = ChatQuietHours(start: 20 * 60, end: 8 * 60)

    func contains(_ date: Date, calendar: Calendar = .current) -> Bool {
        let c = calendar.dateComponents([.hour, .minute], from: date)
        let m = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        if start == end { return false }
        return start < end ? (m >= start && m < end) : (m >= start || m < end)
    }

    /// "20:00".
    static func clock(_ minutes: Int) -> String {
        String(format: "%02d:%02d", (minutes / 60) % 24, minutes % 60)
    }

    /// The half hours the settings panes offer.
    static let halfHours: [Int] = stride(from: 0, to: 24 * 60, by: 30).map { $0 }
}
