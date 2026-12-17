import Foundation
import LunaCore
import Observation

/// The pages at work: written under Application Support/Luna/pages/<session>/
/// (an index and each option's file), read back for the window, picked from
/// Luna's button, removed when their session is deleted for good.
@MainActor
@Observable
final class LivePageStore {
    static let shared = LivePageStore(
        root: LivePages.root(appSupport: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]))

    /// The option a page's script pointed at, by page: drawn, never sent.
    private(set) var highlighted: [UUID: String] = [:]
    /// Bumped on each change: what `pages(for:)` is read under.
    private var version = 0
    @ObservationIgnored private var cache: [UUID: [LivePages.Page]] = [:]
    @ObservationIgnored private let root: URL
    @ObservationIgnored private let send: @MainActor (UUID, String) async -> Void

    /// Each page's window, opened and closed through the store: a view reaches it here.
    @ObservationIgnored private let windows: LivePageWindows

    init(root: URL, send: @escaping @MainActor (UUID, String) async -> Void, windows: LivePageWindows = .shared) {
        self.root = root
        self.send = send
        self.windows = windows
    }

    /// The store's own: a pick goes to the session through its store, read when it is sent.
    convenience init(root: URL, sessions: @escaping @MainActor () -> AgentSessionStore = { .shared }) {
        self.init(root: root, send: { session, text in try? await sessions().send(text, to: session) })
    }

    func openWindow(_ page: LivePages.Page, from session: String) { windows.open(page, from: session) }
    func closeWindow(_ page: UUID) { windows.close(page) }

    /// "Ask for another": the user's click on the page's foot.
    func askForAnother(_ session: UUID) async { await send(session, "None of these: show me other options.") }

    private func indexURL(_ session: UUID) -> URL { LivePages.folder(root: root, session: session).appendingPathComponent("index.json") }

    /// A session's pages, oldest first: read from disk once, then kept.
    func pages(for session: UUID) -> [LivePages.Page] {
        _ = version
        if let known = cache[session] { return known }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let read = (try? Data(contentsOf: indexURL(session))).flatMap { try? decoder.decode([LivePages.Page].self, from: $0) } ?? []
        cache[session] = read
        return read
    }

    func page(_ id: UUID) -> LivePages.Page? { cache.values.flatMap { $0 }.first { $0.id == id } }

    /// `page_show`: the options' files and the index, under the session's folder.
    func show(session: UUID, json: String) -> LunaMCPHost.ToolResult {
        let parsed: LivePages.Parsed
        switch LivePages.parse(json) {
        case .failure(let refusal): return .init(text: refusal.words, isError: true)
        case .success(let p): parsed = p
        }
        let id = UUID()
        let folder = LivePages.folder(root: root, session: session).appendingPathComponent(id.uuidString, isDirectory: true)
        var choices: [LivePages.Page.Choice] = []
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for (n, option) in parsed.options.enumerated() {
                let file = "\(n + 1).html"
                try Data(option.html.utf8).write(to: folder.appendingPathComponent(file), options: .atomic)
                choices.append(.init(name: option.name, file: file, recommended: option.recommended))
            }
        } catch {
            return .init(text: "Luna couldn't keep the page: \(error.localizedDescription)", isError: true)
        }
        var list = pages(for: session) + [LivePages.Page(id: id, session: session, title: parsed.title, options: choices, created: Date())]
        while list.count > LivePages.pagesLimit {
            let old = list.removeFirst()
            try? FileManager.default.removeItem(at: LivePages.folder(root: root, session: session).appendingPathComponent(old.id.uuidString))
        }
        save(list, for: session)
        return .init(text: LivePages.reply(choices.count))
    }

    /// An option's html as written, read only from under the pages' root.
    func html(_ page: LivePages.Page, option: String) -> String? {
        guard let choice = page.options.first(where: { $0.name == option }) else { return nil }
        let url = LivePages.folder(root: root, session: page.session).appendingPathComponent(page.id.uuidString)
            .appendingPathComponent(choice.file)
        guard LivePages.isInside(url, root: root) else { return nil }
        return (try? Data(contentsOf: url)).map { String(decoding: $0, as: UTF8.self) }
    }

    /// The page's script posted `pick`: at most a highlight, never a message.
    func scriptPicked(_ page: UUID, name: String) {
        guard let p = self.page(page), case .highlight(let n) = LivePages.pick(name, fromButton: false, options: p.options.map(\.name)) else { return }
        highlighted[page] = n
    }

    /// Luna's own Pick button, the user's click: "I picked <name>" to the session.
    func pick(_ page: UUID, name: String) async {
        guard let p = self.page(page), case .send(let text) = LivePages.pick(name, fromButton: true, options: p.options.map(\.name)) else { return }
        var list = pages(for: p.session)
        if let i = list.firstIndex(where: { $0.id == page }) { list[i].picked = name }
        save(list, for: p.session)
        await send(p.session, text)
    }

    /// The session is deleted for good: its pages go with it.
    func remove(session: UUID) {
        try? FileManager.default.removeItem(at: LivePages.folder(root: root, session: session))
        let ids = Set((cache[session] ?? []).map(\.id))
        cache[session] = []
        for id in ids { highlighted[id] = nil }
        version += 1
    }

    private func save(_ list: [LivePages.Page], for session: UUID) {
        cache[session] = list
        version += 1
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(list) { try? data.write(to: indexURL(session), options: .atomic) }
    }

    // MARK: - From the MCP host

    static func call(_ name: String, json: String, agentSessionId: String?, store: LivePageStore = .shared,
                     sessions: AgentSessionStore = .shared) async -> LunaMCPHost.ToolResult {
        await MainActor.run {
            guard let a = agentSessionId, let s = sessions.sessions.first(where: { $0.agentSessionId == a }) else {
                return .init(text: SessionAsks.notOurs, isError: true)
            }
            return store.show(session: s.id, json: json)
        }
    }
}
