import Foundation

/// The four priorities of an Inbox item, P0 the most pressing.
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
