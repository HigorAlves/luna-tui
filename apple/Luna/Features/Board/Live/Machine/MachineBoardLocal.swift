import Foundation

/// What of the machine's board is this Mac's alone: how you look at it, the
/// focus blocks you kept, and what a session started here is run with. A project's run choices are its client on the machine. The
/// machine is never told, and it outlives the ticket's other values.
struct MachineBoardLocal: Codable, Equatable, Sendable {
    /// A ticket's: what a session started on this Mac runs on, and those it ran.
    struct Ticket: Codable, Equatable, Sendable {
        var kind: BoardTaskKind = .task
        var agent: AgentKind = .claudeCode
        var engine: HarnessChoice? = nil
        var model: String? = nil
        var mode: String? = nil
        var effort: String? = nil
        var runs: [BoardRun] = []
        var isEmpty: Bool { self == Ticket() }
    }

    var tickets: [UUID: Ticket] = [:]
    /// How each ticket made on this Mac was made; one that isn't here was made elsewhere.
    var made: [UUID: TaskSource] = [:]
    var view = BoardViewOptions()
    /// The settings the machine doesn't keep: clocks, what shows. The planner's own are the machine's.
    var settings = BoardSettings()
    var focusBlocks: [BoardFocusBlock] = []
    /// The stages folded to a rail, Done and any other.
    var collapsed: Set<String> = [BoardStage.done.rawValue]

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tickets = (try? c.decodeIfPresent([UUID: Ticket].self, forKey: .tickets)) ?? [:]
        // A source this build no longer has drops its one entry, never the whole dictionary.
        made = ((try? c.decodeIfPresent([UUID: String].self, forKey: .made)) ?? [:]).compactMapValues(TaskSource.init(rawValue:))
        view = (try? c.decodeIfPresent(BoardViewOptions.self, forKey: .view)) ?? BoardViewOptions()
        settings = (try? c.decodeIfPresent(BoardSettings.self, forKey: .settings)) ?? BoardSettings()
        focusBlocks = (try? c.decodeIfPresent([BoardFocusBlock].self, forKey: .focusBlocks)) ?? []
        collapsed = (try? c.decodeIfPresent(Set<String>.self, forKey: .collapsed)) ?? [BoardStage.done.rawValue]
    }

    /// Takes what is this Mac's of a board as it is now. A ticket that left keeps
    /// nothing: its runs' sessions are still in Sessions.
    mutating func take(from board: Board) {
        tickets = Dictionary(uniqueKeysWithValues: board.tasks.compactMap { t in
            let own = Ticket(kind: t.kind, agent: t.agent, engine: t.engine, model: t.model, mode: t.mode, effort: t.effort, runs: t.runs)
            return own.isEmpty ? nil : (t.id, own)
        })
        view = board.view
        settings = board.settings
        focusBlocks = board.focusBlocks
        collapsed = Set(board.collapsed.map(\.rawValue))
    }
}

/// Where a board's own file is kept on this Mac; in memory in tests.
protocol BoardFile: Sendable {
    func read() -> Data?
    func write(_ data: Data?)
}

/// One file, its user's only, replaced whole; nil takes it away.
struct BoardDiskFile: BoardFile {
    let url: URL

    func read() -> Data? { try? Data(contentsOf: url) }

    func write(_ data: Data?) {
        guard let data else { try? FileManager.default.removeItem(at: url); return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard (try? data.write(to: url, options: .atomic)) != nil else { return }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// Application Support/Luna/machine/<name>.
    static func live(_ name: String) -> BoardDiskFile {
        BoardDiskFile(url: FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support/Luna/machine/\(name)"))
    }
}

final class BoardMemoryFile: BoardFile, @unchecked Sendable {
    private let lock = NSLock()
    private var data: Data?
    init(_ data: Data? = nil) { self.data = data }
    func read() -> Data? { lock.withLock { data } }
    func write(_ data: Data?) { lock.withLock { self.data = data } }
}
