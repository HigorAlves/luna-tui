import Foundation

/// A line worth saying about one item: what the buddy says of it.
struct ChatNotice: Equatable, Sendable {
    enum Kind: Int, Equatable, Sendable { case reopened = 0, overdue = 1, urgent = 2 }
    var itemId: String
    var kind: Kind
    var priority: ChatPriority?
    var text: String
}
