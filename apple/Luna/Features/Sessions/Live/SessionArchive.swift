import Foundation
import LunaCore
import SwiftData

/// A session as it is kept between launches: what the window showed and
/// what resumes it (the agent's own id, its folder, its choices). PandaCode
/// keeps its tasks in SQLite; Luna keeps them in `LunaStore`. New fields are
/// decoded with a default, never a new CloudKit attribute.
struct SavedSession: Codable, Equatable {
    struct Message: Codable, Equatable {
        var role: String
        var text: String
        var toolLabel: String?
        var toolDetail: String?
        var toolOutput: String?
        var toolError: Bool?
        /// What a write carried (an edit's strings, a whole file, a plan, the
        /// task list), so a relaunch shows Changes and Docs again with their
        /// diffs and versions; past its limit, the row alone.
        var toolWrite: DocWrite?
        /// The row's kind ("command", "edit", "read"), a command's exit and
        /// times: Shell's rows as they were. Rows saved before read theirs off the label.
        var toolKind: String?
        var toolExit: Int?
        var toolStarted: Date?
        var toolEnded: Date?
        /// What a message of the user's named with `@`: ids and tokens, never the text.
        var mentions: [SessionMention]?
        /// The tree its turn started from (`SessionCheckpoints`).
        var checkpoint: String?
        /// The images it carried, by path.
        var images: [String]?
        /// When it was sent or arrived.
        var sentAt: Date?
    }

    var id: UUID
    var kind: String
    var cwd: String
    var title: String
    var mode: String
    var agentSessionId: String?
    var chosenModel: String?
    var effort: String?
    var messages: [Message] = []
    var costUSD: Double?
    var linkedPullRequest: URL?
    var saver: TokenSaver.State?
    var lastActivity: Date
    /// A fork's first message carries the conversation it came from.
    var handoff: String?
    /// The session's deny rules (a Git agent's), kept so a relaunch keeps them.
    var denied: [String]?
    /// The engine choice (`HarnessChoice`), so a relaunch keeps who pays.
    var harness: String?
    /// The user named it: its title is theirs, not the first prompt's.
    var renamed: Bool?
    /// Its name without the user's, the names it had (Search, a week), the
    /// last `/rename` name seen in its transcript.
    var autoTitle: String?
    var previousTitles: [SessionName.Previous]?
    var seenCustomTitle: String?
    /// The agent's plan as it last said it (the plan strip).
    var plan: [PlanStep]?
    var branchGroup: UUID?
    var compareGroup: UUID?
    var compareBase: String?
    /// Prompts a rewind dropped, for ↑ recall and Sent messages.
    var rewound: [SentPrompt]?
    /// The user's note on the session: never sent.
    var note: String?
    /// Closed to Previous sessions (Labs: Session tools), and when; nil is open.
    var closedAt: Date?
    /// Its shelf in the sidebar (Labs: Session tools).
    var pinned: Bool?
    var snoozedUntil: Date?
    var parked: Bool?
    /// Close when it finishes, armed.
    var closesWhenDone: Bool?
    /// The names of the secrets the user gave it (Labs: Session tools): names only, the values are the Keychain's.
    var secretNames: [String]?
    /// A send your click armed (Continue after a limit), so a relaunch arms it again.
    var armed: ArmedSend?
    /// Its autopilot's rules and what it did (Labs: Session tools).
    var autopilot: Autopilot.Settings?
    var autopilotLog: Autopilot.Log?
    /// A coordinator, or a thread's coordinator (Labs: Session tools).
    var leads: Bool?
    var coordinator: UUID?
    var work: [WorkItem]?

    /// A tool's output is kept up to this many characters.
    static let outputLimit = 2000
    /// A doc's write is kept up to this many characters; past it, its row
    /// alone, and Docs reads the file from disk.
    static let docLimit = 64_000
    /// A code file's write, for Changes' diff: an edit is a few lines, a
    /// whole file can be long, and a session keeps two hundred rows.
    static let codeLimit = 16_000

    /// The write kept for a row, within its limit: a doc's, a plan, the task list, code's.
    nonisolated static func kept(_ tool: ToolRecord?) -> DocWrite? {
        guard let tool, let write = tool.write else { return nil }
        let limit = SessionDocs.isDoc(tool.detail) ? docLimit : codeLimit
        switch write {
        case .whole(let text): return text.count <= limit ? write : nil
        case .replace(let old, let new, _): return old.count + new.count <= limit ? write : nil
        case .plan(let text), .tasks(let text): return text.count <= docLimit ? write : nil
        }
    }

    nonisolated static func roleName(_ role: AgentMessage.Role) -> String {
        switch role {
        case .user: "user"
        case .assistant: "assistant"
        case .tool: "tool"
        case .thought: "thought"
        case .marker: "marker"
        }
    }

    /// A saved row's role; one a newer Luna wrote reads as a tool row, as before.
    nonisolated static func role(named name: String) -> AgentMessage.Role {
        switch name {
        case "user": .user
        case "assistant": .assistant
        case "thought": .thought
        case "marker": .marker
        default: .tool
        }
    }

    nonisolated static func kindName(_ kind: ToolRecord.Kind) -> String {
        switch kind {
        case .command: "command"
        case .edit: "edit"
        case .read: "read"
        case .other: "other"
        }
    }

    /// A saved row's kind: as saved, else read off its label ("Run · …").
    nonisolated static func kind(named name: String?, label: String) -> ToolRecord.Kind {
        switch name {
        case "command": return .command
        case "edit": return .edit
        case "read": return .read
        case "other": return .other
        default:
            if label.hasPrefix("Run · ") { return .command }
            if label.hasPrefix("Edit · ") || label.hasPrefix("Write · ") { return .edit }
            if label.hasPrefix("Read · ") { return .read }
            return .other
        }
    }

    init(_ s: AgentSession) {
        id = s.id; kind = s.kind.rawValue; cwd = s.cwd.path; title = s.title; mode = s.mode
        agentSessionId = s.agentSessionId; chosenModel = s.chosenModel; effort = s.effort
        costUSD = s.costUSD; linkedPullRequest = s.linkedPullRequest; saver = s.saver
        lastActivity = s.lastActivity; handoff = s.handoff
        denied = s.denied.isEmpty ? nil : s.denied
        harness = s.harness?.rawValue
        renamed = s.renamed ? true : nil
        autoTitle = s.autoTitle
        previousTitles = s.previousTitles.isEmpty ? nil : s.previousTitles
        seenCustomTitle = s.seenCustomTitle
        plan = s.plan.isEmpty ? nil : s.plan
        branchGroup = s.branchGroup
        compareGroup = s.compareGroup
        compareBase = s.compareBase?.path
        rewound = s.rewound.isEmpty ? nil : s.rewound
        note = s.note
        pinned = s.pinned ? true : nil
        snoozedUntil = s.snoozedUntil
        parked = s.parked ? true : nil
        closesWhenDone = s.closesWhenDone ? true : nil
        secretNames = s.secretNames.isEmpty ? nil : s.secretNames
        armed = s.armed
        autopilot = s.autopilot == Autopilot.Settings() ? nil : s.autopilot
        autopilotLog = s.autopilotLog == Autopilot.Log() ? nil : s.autopilotLog
        leads = s.leads ? true : nil
        coordinator = s.coordinator
        work = s.work.isEmpty ? nil : s.work
        messages = s.messages.filter { $0.waiting == nil }.map { m in
            Message(role: Self.roleName(m.role), text: m.text,
                    toolLabel: m.tool?.label, toolDetail: m.tool?.detail,
                    toolOutput: m.tool?.output.map { String($0.prefix(Self.outputLimit)) }, toolError: m.tool?.isError,
                    toolWrite: Self.kept(m.tool), toolKind: m.markerKind?.rawValue ?? m.tool.map { Self.kindName($0.kind) },
                    toolExit: m.tool?.exitCode, toolStarted: m.tool?.startedAt, toolEnded: m.tool?.endedAt,
                    mentions: m.mentions.isEmpty ? nil : m.mentions, checkpoint: m.checkpoint,
                    images: m.images.isEmpty ? nil : m.images.map(\.path), sentAt: m.sentAt)
        }
    }

    /// The session again, at rest: no process until the next message.
    @MainActor var session: AgentSession? { restored() }

    /// The same, with the models the CLIs last reported read from `catalog`.
    @MainActor func restored(catalog: AgentCatalog = .shared) -> AgentSession? {
        guard let kind = AgentKind(rawValue: kind) else { return nil }
        var s = AgentSession(id: id, kind: kind, cwd: URL(fileURLWithPath: cwd), title: title, mode: mode, agentSessionId: agentSessionId)
        s.status = .idle
        s.chosenModel = chosenModel; s.effort = effort; s.costUSD = costUSD; s.linkedPullRequest = linkedPullRequest
        if let saver { s.saver = saver }
        s.lastActivity = lastActivity
        s.handoff = handoff
        s.renamed = renamed ?? false
        s.autoTitle = autoTitle
        s.previousTitles = previousTitles ?? []
        s.seenCustomTitle = seenCustomTitle
        s.plan = plan ?? []
        s.branchGroup = branchGroup
        s.compareGroup = compareGroup
        s.compareBase = compareBase.map { URL(fileURLWithPath: $0) }
        s.rewound = rewound ?? []
        s.note = note
        s.pinned = pinned ?? false
        s.snoozedUntil = snoozedUntil
        s.parked = parked ?? false
        s.closesWhenDone = closesWhenDone ?? false
        s.secretNames = secretNames ?? []
        s.armed = armed
        s.autopilot = autopilot ?? Autopilot.Settings()
        s.autopilotLog = autopilotLog ?? Autopilot.Log()
        s.leads = leads ?? false
        s.coordinator = coordinator
        s.work = work ?? []
        s.denied = denied ?? []
        s.harness = HarnessChoice.lenient(harness).flatMap { $0.agentKind == kind ? $0 : nil }
        s.models = catalog.models(for: kind)
        s.messages = messages.map { m in
            let role = Self.role(named: m.role)
            var tool: ToolRecord?
            if role == .tool {
                let label = m.toolLabel ?? m.text, detail = m.toolDetail ?? ""
                tool = ToolRecord(id: UUID().uuidString, kind: Self.kind(named: m.toolKind, label: label), label: label, detail: detail,
                                  output: m.toolOutput, isError: m.toolError ?? false, finished: true)
                tool?.exitCode = m.toolExit; tool?.startedAt = m.toolStarted; tool?.endedAt = m.toolEnded
                // The diff again from what the write carried; without it (saved
                // before, or past its limit) the row stands, and Docs reads the file.
                switch m.toolWrite {
                case .whole(let text)?: tool?.diff = Diff.lines(old: "", new: text)
                case .replace(let old, let new, _)?: tool?.diff = Diff.lines(old: old, new: new)
                case .plan?, .tasks?, nil: break
                }
                tool?.write = m.toolWrite
            }
            var message = AgentMessage(role: role, text: m.text, tool: tool, mentions: m.mentions ?? [])
            message.checkpoint = m.checkpoint
            message.images = (m.images ?? []).map { URL(fileURLWithPath: $0) }
            message.sentAt = m.sentAt
            if role == .marker { message.markerKind = m.toolKind.flatMap(ThreadMarker.Kind.init(rawValue:)) }
            return message
        }
        return s
    }
}

/// Every session Luna ran, kept in `LunaStore` a record each (`AgentSessionRecord`).
/// A session's save waits a moment, so a busy turn writes once;
/// `flush()` is the synchronous path for quitting and tests.
@MainActor
final class SessionArchive {
    static let shared = SessionArchive(context: LunaStore.shared.mainContext)

    private let context: ModelContext
    private var dirty: [UUID: SavedSession] = [:]
    private var pending: Task<Void, Never>?

    init(context: ModelContext) { self.context = context }

    func load() -> [SavedSession] {
        let records = (try? context.fetch(FetchDescriptor<AgentSessionRecord>())) ?? []
        // Two Macs wrote one session: the newer wins.
        var newest: [UUID: AgentSessionRecord] = [:]
        for r in records where (newest[r.id]?.updatedAt ?? .distantPast) < r.updatedAt { newest[r.id] = r }
        return newest.values.compactMap { try? JSONDecoder().decode(SavedSession.self, from: $0.payload) }
            .sorted { $0.lastActivity > $1.lastActivity }
    }

    func save(_ session: AgentSession) { save(SavedSession(session)) }

    /// A session as already made (a closed one, kept in Previous).
    func save(_ saved: SavedSession) {
        dirty[saved.id] = saved
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    func delete(_ id: UUID) {
        dirty[id] = nil
        for r in (try? context.fetch(FetchDescriptor<AgentSessionRecord>(predicate: #Predicate { $0.id == id }))) ?? [] { context.delete(r) }
        try? context.save()
    }

    func flush() {
        pending?.cancel()
        let saving = dirty
        dirty = [:]
        guard !saving.isEmpty else { return }
        let encoder = JSONEncoder()
        for (id, saved) in saving {
            guard let data = try? encoder.encode(saved) else { continue }
            let existing = (try? context.fetch(FetchDescriptor<AgentSessionRecord>(predicate: #Predicate { $0.id == id }))) ?? []
            if let record = existing.first {
                record.payload = data; record.updatedAt = Date()
                existing.dropFirst().forEach(context.delete)
            } else {
                context.insert(AgentSessionRecord(id: id, payload: data, updatedAt: Date()))
            }
        }
        try? context.save()
    }
}
