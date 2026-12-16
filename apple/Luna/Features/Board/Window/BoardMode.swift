import SwiftUI
import LunaDesign
import AppKit
import BuddyEngine

/// The window's Board and Inbox modes: the sidebar, the board or a ticket's page, and the card's inspector.
extension AgentsView {
    @ViewBuilder var boardSidebar: some View {
        BoardSidebar(filter: $boardFilter, query: $boardQuery)
    }

    @ViewBuilder var boardDetail: some View {
        if mode == .inbox {
            BoardView(selectedTask: $boardTask, filter: $boardFilter, onOpenSession: openSession, inspector: $inspector, inboxMode: true)
                .transition(.opacity)
        } else if let page = nav.pageTask {
            // A ticket's full page, in place of the board; back and esc return.
            BoardTaskPage(taskId: page, order: boardOrder, onOpenSession: openSession,
                          onBack: { nav.pageTask = nil }, onOpen: { nav.pageTask = $0 })
                .transition(.opacity)
        } else {
            BoardView(selectedTask: $boardTask, filter: $boardFilter, onOpenSession: openSession, inspector: $inspector)
                .transition(.opacity)
        }
    }

    @ViewBuilder var boardInspector: some View {
        if let task = boardTask {
            BoardTaskInspector(taskId: task, onOpenSession: openSession, onClose: { boardTask = nil },
                               onOpenPage: { nav.pageTask = task; boardTask = nil })
        } else {
            ContentUnavailableView("Pick a card", systemImage: "rectangle.split.3x1",
                                   description: Text("Its fields, comments, runs and history show here."))
        }
    }

    /// The board's cards in the order it shows them: the page's previous and next.
    var boardOrder: [UUID] {
        runs.boardOrder(filter: boardFilter)
    }
}
