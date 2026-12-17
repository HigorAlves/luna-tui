import SwiftUI

/// A ticket's full page, in place of the board, as the Luna UI Study's TaskDetail and TaskTimeline draw it.
struct BoardTaskPage: View {
    let taskId: UUID
    /// The board's cards in the order it shows them, for previous and next.
    let order: [UUID]
    let onOpenSession: (UUID) -> Void
    let onBack: () -> Void
    let onOpen: (UUID) -> Void
    @Environment(BoardStore.self) private var store

    static let railWidth: CGFloat = 320

    /// The neighbour a step away in the board's order, or nil at an end.
    nonisolated static func neighbour(of id: UUID, in order: [UUID], step: Int) -> UUID? {
        guard let i = order.firstIndex(of: id), order.indices.contains(i + step) else { return nil }
        return order[i + step]
    }

    /// What Copy puts on the pasteboard: "LUNA-45 Hook state hardening".
    nonisolated static func copyText(id: String?, title: String) -> String {
        [id, title].compactMap { $0 }.joined(separator: " ")
    }

    var body: some View {
        if let task = store.task(taskId), let source = store.tickets {
            TicketHost(task: task, source: source, order: order, onOpenSession: onOpenSession, onBack: onBack, onOpen: onOpen).id(taskId)
        } else {
            VStack(spacing: 12) {
                ContentUnavailableView("That ticket is gone", systemImage: "rectangle.split.3x1")
                Button("Back to the board") { onBack() }.buttonStyle(InspectorButtonStyle(tone: .grey))
            }
        }
    }
}
