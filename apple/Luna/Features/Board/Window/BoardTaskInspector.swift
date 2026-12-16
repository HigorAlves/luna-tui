import SwiftUI

/// A ticket beside the board, as the Luna UI Study's TaskInspector draws it: a ticket of the machine's, nothing else.
struct BoardTaskInspector: View {
    let taskId: UUID
    let onOpenSession: (UUID) -> Void
    let onClose: () -> Void
    /// Opens the ticket's full page.
    var onOpenPage: (() -> Void)? = nil
    @Environment(BoardStore.self) private var store

    var body: some View {
        if let task = store.task(taskId), let source = store.tickets {
            TicketHost(task: task, source: source, compact: true, onOpenSession: onOpenSession, onBack: onClose, onOpenPage: onOpenPage).id(taskId)
        } else {
            ContentUnavailableView("Pick a card", systemImage: "rectangle.split.3x1",
                                   description: Text("Its fields, comments, runs and history show here."))
        }
    }
}
