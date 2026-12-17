import SwiftUI
import LunaDesign
import AppKit
import BuddyEngine

/// The window's Jira mode: its sidebar, list and inspector, as `AgentsView` places them.
extension AgentsView {
    @ViewBuilder var jiraSidebar: some View {
        JiraSidebar(searchAsks: gitSearchAsks)
    }

    @ViewBuilder var jiraDetail: some View {
        JiraListView(onSearch: { gitSearchAsks += 1 }, onOpenTicket: { nav.show(task: $0) })
            .transition(.opacity)
    }

    @ViewBuilder var jiraInspector: some View {
        // Jira's inspector is the study's 400 pt, beside the list while an issue is picked.
        if jira.isSetUp, let pick = jiraPick {
            JiraInspector(row: pick, now: Date(), onOpenTicket: { nav.show(task: $0) })
                .id(pick.id)
                .frame(width: JiraInspector.width)
                .frame(maxHeight: .infinity)
                .background(SettingsTheme.page)
                .overlay(alignment: .leading) { Rectangle().fill(WindowChrome.hairline).frame(width: 1) }
                .ignoresSafeArea(edges: .top)
                .transition(.move(edge: .trailing))
        }
    }

    /// The Jira issue in the inspector: the pick, while the list shows it.
    var jiraPick: JiraIssueItem? {
        guard mode == .jira else { return nil }
        return jiraWindow.pick(in: jiraWindow.listed(board: boardStore.board))
    }
}
