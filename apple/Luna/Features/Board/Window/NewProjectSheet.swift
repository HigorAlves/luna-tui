import SwiftUI
import LunaDesign
import AppKit

/// Open project, as the Luna UI Study's Repo discovery draws it: the
/// repositories found under one root on this Mac (`RepoDiscovery`, read when
/// the sheet opens), grouped by their folder, the machine's projects marked.
/// "Or a folder elsewhere…" is the open panel. Sessions opens it to choose a
/// session's project; a repository that is no project is opened for the
/// session alone: a project is added in Settings → Machine → Projects.
struct NewProjectSheet: View {
    @Environment(ProjectFolders.self) private var folders
    /// The folder already chosen, picked first when it is among the repositories.
    var current: URL? = nil
    /// Sessions' "No project": a chat in its own folder. Shown when set.
    var onNoProject: (() -> Void)? = nil
    /// Sessions: a plain folder opened for the session alone, no project made.
    var onFolder: ((URL) -> Void)? = nil
    /// The project picked, and its folder.
    let onAdded: (UUID, URL) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(BoardStore.self) private var store
    @State private var root = RepoDiscovery.root(defaults: HookServer.isTestHost ? nil : .standard)
    @State private var repos: [RepoDiscovery.Repo]? = nil
    @State private var query = ""
    @State private var picked: String?

    /// The rows by group, in the order found: (nil, directly in the root), then each group folder.
    nonisolated static func groups(_ repos: [RepoDiscovery.Repo], query: String) -> [(group: String?, repos: [RepoDiscovery.Repo])] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let shown = q.isEmpty ? repos : repos.filter { $0.name.lowercased().contains(q) || ($0.remote?.lowercased().contains(q) ?? false) }
        var order: [String?] = []
        for r in shown where !order.contains(r.group) { order.append(r.group) }
        return order.map { g in (g, shown.filter { $0.group == g }) }
    }

    /// The group that holds your projects whose folder the scan did not find.
    nonisolated static let elsewhereGroup = "Projects elsewhere"

    /// Opening a project: the projects you have whose folder sits outside
    /// the root, so every one can be picked here, first.
    nonisolated static func elsewhere(_ known: [(name: String, folder: URL)], found: [RepoDiscovery.Repo]) -> [RepoDiscovery.Repo] {
        let paths = Set(found.map { URL(fileURLWithPath: $0.path).standardizedFileURL.path })
        var seen = Set<String>()
        return known.compactMap { k in
            let path = k.folder.standardizedFileURL.path
            guard !paths.contains(path), seen.insert(path).inserted else { return nil }
            return RepoDiscovery.Repo(path: path, name: k.name, group: elsewhereGroup, remote: nil, branch: nil, changed: nil)
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// The row picked as the sheet opens: the current folder when listed, else the first that can be.
    nonisolated static func firstPick(_ repos: [RepoDiscovery.Repo], current: URL?) -> String? {
        if let current = current?.standardizedFileURL.path, let r = repos.first(where: { URL(fileURLWithPath: $0.path).standardizedFileURL.path == current }) { return r.path }
        return repos.first?.path
    }

    /// Its primary button: "Open luna-tui".
    nonisolated static func action(_ name: String?) -> String { name.map { "Open \($0)" } ?? "Open" }

    /// Opening a folder for a session: the machine's project it is, else the folder alone:
    /// a project is the machine's (Settings → Machine → Projects).
    static func open(_ folder: URL, in store: BoardStore) -> (project: UUID?, folder: URL) {
        if let id = store.folders.project(at: folder), store.board.project(id) != nil { return (id, store.folder(of: id) ?? folder) }
        return (nil, folder)
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Text("Open project").font(.system(size: 14, weight: .bold))
                    Spacer()
                    Text("Looking in").font(.system(size: 11.5)).foregroundStyle(.secondary)
                    Text((root.path as NSString).abbreviatingWithTildeInPath).font(.system(size: 11.5, design: .monospaced))
                    Button("Change") { changeRoot() }.buttonStyle(.plain).font(.system(size: 11.5)).foregroundStyle(SettingsTheme.accent)
                }
                SidebarSearchField(text: $query, prompt: "Find a repository")
            }
            .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 10)
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    if let repos {
                        if repos.isEmpty {
                            Text("No repositories in \((root.path as NSString).abbreviatingWithTildeInPath). Change where to look, or pick a folder elsewhere.")
                                .font(.system(size: 12)).foregroundStyle(.secondary).padding(10)
                        }
                        ForEach(Array(Self.groups(repos, query: query).enumerated()), id: \.offset) { _, g in
                            if let group = g.group {
                                Text(group == Self.elsewhereGroup ? group : "\(group)/").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                                    .padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 4)
                            }
                            ForEach(g.repos) { r in row(r) }
                        }
                    } else {
                        HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Looking…").foregroundStyle(.secondary) }
                            .font(.system(size: 12)).padding(10)
                    }
                }
                .padding(.horizontal, 6).padding(.bottom, 6)
            }
            .frame(minHeight: 260, maxHeight: 420)
            HStack(spacing: 8) {
                if let onNoProject {
                    Button { dismiss(); onNoProject() } label: {
                        Label("No project", systemImage: "bubble.left").font(.system(size: 11.5))
                    }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .help("Chat in its own folder, with no project")
                }
                Button("Or a folder elsewhere…") { pickElsewhere() }.buttonStyle(.plain).font(.system(size: 11.5)).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(InspectorButtonStyle(tone: .grey))
                    .keyboardShortcut(.cancelAction)
                Button(Self.action(pickedRepo?.name)) { add() }
                    .buttonStyle(InspectorButtonStyle(tone: .primary))
                    .keyboardShortcut(.defaultAction)
                    .disabled(pickedRepo == nil)
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .overlay(alignment: .top) { Rectangle().fill(WindowChrome.hairline).frame(height: 1) }
        }
        .frame(width: 600)
        .background(SettingsTheme.page)
        .task(id: root) { await scan() }
    }

    private var pickedRepo: RepoDiscovery.Repo? { repos?.first { $0.path == picked } }

    private func isProject(_ r: RepoDiscovery.Repo) -> Bool {
        folders.project(at: URL(fileURLWithPath: r.path)).flatMap { store.board.project($0) } != nil
    }

    private func row(_ r: RepoDiscovery.Repo) -> some View {
        let on = picked == r.path
        let detail = isProject(r) ? "a project · \(RepoDiscovery.line(r))" : RepoDiscovery.line(r)
        return Button { picked = r.path } label: {
            HStack(spacing: 10) {
                Image(systemName: "folder").font(.system(size: 13)).foregroundStyle(on ? SettingsTheme.accent : Color.secondary)
                Text(r.name).font(.system(size: 12.5, weight: on ? .semibold : .regular))
                Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 6)
                if on { Image(systemName: "checkmark").font(.system(size: 12, weight: .semibold)).foregroundStyle(SettingsTheme.accent) }
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(on ? SettingsTheme.accentWash : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(r.path)
    }

    private func scan() async {
        repos = nil
        let at = root
        var found = await Task.detached(priority: .userInitiated) { RepoDiscovery.scan(at) }.value
        let known = folders.all.map { (name: store.board.project($0.project)?.name ?? $0.folder.lastPathComponent, folder: $0.folder) }
        found = Self.elsewhere(known, found: found) + found
        repos = found
        if picked == nil { picked = Self.firstPick(found, current: current) }
    }

    private func changeRoot() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = false
        panel.message = "Where your repositories live: directly in it, or one or two folders down"
        panel.prompt = "Look here"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if !HookServer.isTestHost { RepoDiscovery.setRoot(url) }
        picked = nil
        root = url
    }

    private func pickElsewhere() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = false
        panel.message = "Choose the project folder the agent works in"
        panel.prompt = "Use folder"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        dismiss()
        choose(url)
    }

    private func add() {
        guard let r = pickedRepo else { return }
        dismiss()
        choose(URL(fileURLWithPath: r.path))
    }

    private func choose(_ folder: URL) {
        let chosen = Self.open(folder, in: store)
        if let project = chosen.project { onAdded(project, chosen.folder) } else { onFolder?(chosen.folder) }
    }
}
