import SwiftUI
import AppKit
import BuddyEngine
import LunaDesign

/// The branch chip and its menu, PandaCode's (docs/design/agents/agents-page.html#composer):
/// switch, another branch, a new worktree, push and open a pull request,
/// link one, the repository on GitHub, copy the path. Each write runs only
/// from a click here, never while the agent works (`ComposerGit`).
struct BranchMenu: View {
    let folder: URL
    /// The agent is working: nothing here may move the tree under it.
    let busy: Bool
    /// The draft, for a worktree's or pull request's name.
    let draft: String
    /// A new worktree: the session that follows works there.
    let onWorktree: (URL) -> Void
    var onLinked: (URL) -> Void = { _ in }
    /// The ticket this session runs, if it does: a linked one names its
    /// worktree's branch and its pull request after its Jira issue.
    var ticket: BoardTask? = nil

    @State private var branch: String?
    @State private var branches: [String] = []
    @State private var repository: ComposerGit.Repository?
    @State private var sheet: Sheet?
    @State private var problem: String?

    enum Sheet: String, Identifiable { case worktree, pullRequest, link; var id: String { rawValue } }

    var body: some View {
        Menu {
            Button {} label: { Label(branch ?? "No branch", systemImage: "arrow.triangle.branch") }
                .disabled(true).help("Local · \(folder.path)")
            if let base = repository?.defaultBranch, let branch, branch != base {
                Button { run { try await ComposerGit.run(ComposerGit.switchArgs(folder, branch: base), in: folder) } } label: {
                    Label("Switch to \(base)", systemImage: "arrow.triangle.branch")
                }
                .disabled(busy).help(busy ? "Wait for the agent to finish." : "Uncommitted changes come along when they don't conflict.")
            }
            Menu {
                ForEach(branches.filter { $0 != branch }, id: \.self) { b in
                    Button(b + (b == repository?.defaultBranch ? " · main branch" : "")) {
                        run { try await ComposerGit.run(ComposerGit.switchArgs(folder, branch: b), in: folder) }
                    }
                }
            } label: {
                Label("Other branch… \(branches.count) local branch\(branches.count == 1 ? "" : "es")", systemImage: "arrow.triangle.branch")
            }
            .disabled(busy || branches.count < 2)
            Divider()
            Button { sheet = .worktree } label: { Label("Work in a new worktree…", systemImage: "square.on.square.dashed") }
                .disabled(busy).help("Keeps this draft; isolates its changes in a checkout of their own.")
            if let repository {
                Button { sheet = .pullRequest } label: { Label("Push & open pull request…", systemImage: "square.and.arrow.up") }
                    .disabled(busy).help("Against \(repository.defaultBranch) in \(repository.name).")
                Button { sheet = .link } label: { Label("Link pull request…", systemImage: "arrow.triangle.pull") }
                    .help("Attach an existing pull request to this session.")
                Button { NSWorkspace.shared.open(repository.url) } label: {
                    Label("Open repository on GitHub · \(repository.name)", systemImage: "globe")
                }
            }
            Divider()
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(folder.path, forType: .string)
            } label: { Label("Copy project path", systemImage: "doc.on.doc") }
        } label: {
            Label(branch ?? "branch", systemImage: "arrow.triangle.branch").font(.system(size: 12, design: .monospaced))
        }
        .menuStyle(.borderlessButton).fixedSize()
        .help(folder.path)
        .task(id: folder) { await refresh() }
        .sheet(item: $sheet) { s in
            switch s {
            case .worktree: WorktreeSheet(folder: folder, current: branch, branches: branches, draft: draft, ticket: ticket) { url in onWorktree(url) }
            case .pullRequest: PullRequestSheet(folder: folder, base: repository?.defaultBranch ?? "main", draft: draft, branch: branch ?? "",
                                                ticket: ticket)
            case .link: LinkPullRequestSheet(folder: folder) { url in onLinked(url) }
            }
        }
        .alert("Couldn't do that", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK") { problem = nil }
        } message: { Text(problem ?? "") }
    }

    private func refresh() async {
        guard !HookServer.isTestHost else { return }
        branch = await ComposerGit.current(folder)
        branches = await ComposerGit.branches(folder)
        repository = await ComposerGit.repository(folder)
    }

    private func run(_ action: @escaping () async throws -> Void) {
        Task {
            do { try await action() } catch { problem = error.localizedDescription }
            await refresh()
        }
    }
}

/// "Work in a new worktree…": a branch name and where it starts from.
struct WorktreeSheet: View {
    @Environment(JiraStore.self) private var jiraStore
    let folder: URL
    let current: String?
    let branches: [String]
    let draft: String
    var ticket: BoardTask? = nil
    let onCreated: (URL) -> Void
    @State private var name = ""
    @State private var base = ""
    @State private var problem: String?
    @State private var working = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            TextField("Branch name", text: $name)
            Picker("Start from", selection: $base) { ForEach([current ?? ""] + branches.filter { $0 != current }, id: \.self) { Text($0).tag($0) } }
            if let problem { Text(problem).foregroundStyle(Color(hex: BotState.error.hex)).font(.system(size: 12)) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Create worktree") { create() }.buttonStyle(.borderedProminent).disabled(working || name.isEmpty)
            }
        }
        .padding(16).frame(width: 420)
        .onAppear {
            // A linked ticket's branch is its issue's, by its project's pattern (Settings → Machine → Projects).
            let pattern = ticket?.projectId.map { jiraStore.settings(for: $0).branch } ?? JiraProjectSettings.defaultBranch
            name = ticket.flatMap { JiraBranch.name(for: $0, pattern: pattern, existing: branches) } ?? ComposerGit.branchName(from: draft)
            base = current ?? ""
        }
    }

    private func create() {
        working = true
        let dest = ComposerGit.worktreePath(project: folder, branch: name)
        Task {
            do {
                try await ComposerGit.run(ComposerGit.worktreeArgs(folder, branch: name, destination: dest, base: base.isEmpty ? nil : base), in: folder)
                onCreated(dest)
                dismiss()
            } catch { problem = error.localizedDescription; working = false }
        }
    }
}

/// "Push & open pull request…": a title, a description, the base.
struct PullRequestSheet: View {
    let folder: URL
    let base: String
    let draft: String
    let branch: String
    var ticket: BoardTask? = nil
    @State private var title = ""
    @State private var detail = ""
    @State private var into = ""
    /// Who the machine opens it as, read once as the sheet opens.
    @State private var login: String?
    @State private var problem: String?
    @State private var working = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            TextField("Title", text: $title)
            TextField("Description", text: $detail, axis: .vertical).lineLimit(3...8)
            TextField("Base branch", text: $into)
            // Git pushes as your own sign-in; the pull request is the machine's account's.
            if let login { LabeledContent("Opened as", value: login) }
            if let problem { Text(problem).foregroundStyle(Color(hex: BotState.error.hex)).font(.system(size: 12)) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Push & open") { open() }.buttonStyle(.borderedProminent).disabled(working || title.isEmpty)
            }
        }
        .padding(16).frame(width: 460)
        .onAppear {
            // A linked ticket's pull request is filed under its issue: "PLAT-412: …", and its page at the end.
            title = JiraBranch.pullRequestTitle(draft.split(whereSeparator: \.isNewline).first.map(String.init) ?? ticket?.title ?? branch, for: ticket)
            detail = JiraBranch.pullRequestBody(detail, for: ticket)
            into = base
            login = ComposerGit.opensAs(folder)
        }
    }

    private func open() {
        working = true
        Task {
            do {
                if let url = try await ComposerGit.openPullRequest(folder, title: title, body: detail, base: into) { NSWorkspace.shared.open(url) }
                dismiss()
            } catch { problem = error.localizedDescription; working = false }
        }
    }
}

/// "Link pull request…": a number or a link.
struct LinkPullRequestSheet: View {
    let folder: URL
    let onLinked: (URL) -> Void
    @State private var text = ""
    @State private var problem: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            TextField("Pull request number or link", text: $text)
            if let problem { Text(problem).foregroundStyle(Color(hex: BotState.error.hex)).font(.system(size: 12)) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Link") { link() }.buttonStyle(.borderedProminent).disabled(ComposerGit.pullRequestNumber(from: text) == nil)
            }
        }
        .padding(16).frame(width: 380)
    }

    private func link() {
        guard let n = ComposerGit.pullRequestNumber(from: text) else { return }
        Task {
            do {
                onLinked(try await ComposerGit.pullRequestLink(n, in: folder))
                dismiss()
            } catch { problem = error.localizedDescription }
        }
    }
}
