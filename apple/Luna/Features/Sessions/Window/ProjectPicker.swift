import SwiftUI
import AppKit

/// The project chip's popover, before the first message only
/// (docs/design/agents/agents-page.html#composer): search, "No project", the
/// projects Luna knows, "Open project…". The App Store build's: the direct
/// build opens the sessions' Open project sheet in its place.
struct ProjectPicker: View {
    @Environment(ProjectFolders.self) private var projectFolders
    @Environment(BoardStore.self) private var boardStore
    @Environment(AgentSessionStore.self) private var sessionStore
    let current: URL?
    let onPick: (URL) -> Void

    @State private var query = ""
    @State private var highlighted = 0
    @FocusState private var searching: Bool

    private var all: [ProjectList.Entry] {
        let board = projectFolders.all.map { (name: boardStore.board.project($0.project)?.name ?? $0.folder.lastPathComponent, folder: $0.folder) }
        let sessions = sessionStore.sessions.map(\.cwd)
        let recent = (UserDefaults.standard.stringArray(forKey: ProjectList.recentKey) ?? []).map { URL(fileURLWithPath: $0) }
        return ProjectList.make(board: board, sessions: sessions, recent: recent)
    }

    private var visible: [ProjectList.Entry] { ProjectList.search(all, query) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search projects…", text: $query).textFieldStyle(.plain).focused($searching)
                    .onSubmit { if visible.indices.contains(highlighted) { pick(visible[highlighted].folder) } }
                    .onKeyPress(.upArrow) { highlighted = ModelPicker.move(highlighted, by: -1, count: visible.count); return .handled }
                    .onKeyPress(.downArrow) { highlighted = ModelPicker.move(highlighted, by: 1, count: visible.count); return .handled }
                    .onChange(of: query) { _, _ in highlighted = 0 }
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    if query.isEmpty {
                        row(name: "No project", detail: "Chat in its own folder", on: false) { pick(Self.newChatFolder()) }
                    }
                    if visible.isEmpty { Text("No matching projects.").font(.system(size: 12)).foregroundStyle(.secondary).padding(10) }
                    ForEach(Array(visible.enumerated()), id: \.element.id) { i, entry in
                        row(name: entry.name, detail: (entry.folder.path as NSString).abbreviatingWithTildeInPath,
                            on: i == highlighted, current: entry.folder.standardizedFileURL == current?.standardizedFileURL) { pick(entry.folder) }
                    }
                }
                .padding(5)
            }
            .frame(maxHeight: 280)
            Divider()
            Button { openProject() } label: {
                Label("Open project…", systemImage: "plus").frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
            }
            .buttonStyle(.plain).padding(.horizontal, 12).padding(.vertical, 9)
        }
        .font(.system(size: 13))
        .frame(width: 440)
        .onAppear { searching = true }
    }

    private func row(name: String, detail: String, on: Bool, current: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "folder").foregroundStyle(.secondary)
                Text(name).fontWeight(.semibold)
                Text(detail).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                if current { Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold)) }
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(on ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 6))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private func pick(_ folder: URL) {
        Self.remember(folder)
        onPick(folder)
    }

    /// A folder picked goes first in the recents (a chat's own folder never does).
    static func remember(_ folder: URL) {
        guard !HookServer.isTestHost, !isChatFolder(folder) else { return }
        var recent = UserDefaults.standard.stringArray(forKey: ProjectList.recentKey) ?? []
        recent.removeAll { $0 == folder.path }
        recent.insert(folder.path, at: 0)
        UserDefaults.standard.set(Array(recent.prefix(20)), forKey: ProjectList.recentKey)
    }

    /// Luna's folder in Application Support, where each chat gets its own.
    nonisolated static var supportRoot: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Luna")
    }

    /// A new chat's folder in Luna's Application Support: named now, made
    /// only when its first message is sent (`prepare`), so "No project"
    /// clicked and left behind leaves nothing on disk.
    nonisolated static func newChatFolder(root: URL = supportRoot) -> URL {
        ProjectList.chatFolder(id: UUID(), root: root)
    }

    /// Whether a folder is a chat's own ("No project"), not the user's.
    nonisolated static func isChatFolder(_ folder: URL) -> Bool { folder.path.contains("/Luna/Chats/") }

    /// The folder a session starts in, ready: a chat's own is made now; any
    /// other is the user's, already there.
    nonisolated static func prepare(_ folder: URL) throws {
        guard isChatFolder(folder) else { return }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func openProject() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = false
        panel.prompt = "Open project"
        panel.message = "Choose the project folder the agent works in"
        if panel.runModal() == .OK, let url = panel.url { pick(url) }
    }
}
