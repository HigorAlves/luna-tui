import SwiftUI
import LunaDesign
import AppKit
import BuddyEngine

/// The window's Git mode: its sidebar, list, inspector and confirmations, as `AgentsView` places them.
extension AgentsView {
    enum GitSheet: Identifiable {
        case merge(GitPull), close(GitPull), clone(GitPull, GitAction)
        var id: String {
            switch self {
            case .merge(let p): "merge:" + p.id
            case .close(let p): "close:" + p.id
            case .clone(let p, let a): "clone:\(a.rawValue):" + p.id
            }
        }
    }

    @ViewBuilder var gitSidebar: some View {
        GitSidebar(searchAsks: gitSearchAsks)
    }

    @ViewBuilder var gitDetail: some View {
        GitListView(onRun: runGit, onSearch: { gitSearchAsks += 1 })
            .transition(.opacity)
    }

    @ViewBuilder var gitInspector: some View {
            // Git's inspector is the study's 400 pt, beside the list while a pull request is picked.
            if let pick = git.pick {
                GitInspector(pull: pick, now: Date(), onRun: { runGit($0, pick) },
                             onOpenTicket: { nav.show(task: $0) })
                    .id(pick.id)
                    .frame(width: GitInspector.width)
                    .frame(maxHeight: .infinity)
                    .background(SettingsTheme.page)
                    .overlay(alignment: .leading) { Rectangle().fill(WindowChrome.hairline).frame(width: 1) }
                    // Up under the title bar, beside the list's band, as the study draws it
                    // (and as the other modes' inspector column runs).
                    .ignoresSafeArea(edges: .top)
                    .transition(.move(edge: .trailing))
            }
    }

    @ViewBuilder func gitSheetContent(_ sheet: GitSheet) -> some View {
        switch sheet {
        case .merge(let p): GitMergeSheet(pull: p, onDone: { gitSheet = nil })
        case .close(let p): GitCloseSheet(pull: p, onDone: { gitSheet = nil })
        case .clone(let p, let a):
            GitCloneSheet(pull: p, action: a, onCloned: { cloned in gitSheet = nil; startGit(a, cloned) }, onCancel: { gitSheet = nil })
        }
    }

    /// An action on a pull request, from its row's menu, a key or the
    /// inspector: Merge and Close ask first; an agent's job starts a task on the machine
    /// (after a clone when the machine has no checkout of the repository).
    func runGit(_ action: GitAction, _ pull: GitPull) {
        guard GitInbox.blocker(pull, action, directBuild: GitStore.directBuild) == nil else { return }
        switch action {
        case .openOnGitHub:
            if !HookServer.isTestHost { NSWorkspace.shared.open(pull.pr.url) }
        case .merge: gitSheet = .merge(pull)
        case .close: gitSheet = .close(pull)
        case .fixCI, .answerThreads, .review:
            if GitInbox.needsClone(pull, action) { gitSheet = .clone(pull, action) } else { startGit(action, pull) }
        }
    }

    /// An agent's task on a pull request, on the machine; the row wears its tag.
    func startGit(_ action: GitAction, _ pull: GitPull) {
        Task {
            do { try await gitActions.start(action, pull) }
            catch { errorTitle = "Could not start"; self.error = error.localizedDescription }
        }
    }
}
