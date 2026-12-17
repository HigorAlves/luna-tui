import Foundation
import LunaCore
import BuddyEngine
import LunaDesign
import Observation

/// Where threads get their worktrees: the flag, the direct build, never the
/// test host; git's branches and folders, `git worktree add` through
/// `ComposerGit`. A test hands in its own.
struct ThreadWorktrees {
    var enabled: @MainActor () -> Bool
    var branches: (URL) async -> [String]
    var exists: (URL) -> Bool
    var add: (RunFolder.Worktree) async throws -> Void

    @MainActor static func live(flags: FeatureFlags = .shared) -> ThreadWorktrees {
        #if APPSTORE
        let direct = false
        #else
        let direct = true
        #endif
        return ThreadWorktrees(
            enabled: { RunFolder.enabled(flag: flags.isOn(.sessionsPro), testHost: HookServer.isTestHost, direct: direct) },
            branches: { await ComposerGit.branches($0) },
            exists: { FileManager.default.fileExists(atPath: $0.path) },
            add: { w in try await ComposerGit.run(w.args, in: w.repo) })
    }
}

/// The coordinator's tools at work: proposals held for Start N threads (in
/// memory), threads started from that click only, `thread_send` to the
/// coordinator's own threads, `thread_read`, the Work list, `thread_report`.
@MainActor
@Observable
final class CoordinatorDesk {
    static let shared = CoordinatorDesk()

    struct Proposal: Equatable, Identifiable {
        let id: UUID
        let coordinator: UUID
        var threads: [CoordinatorTools.ThreadSpec]
        let since: Date
    }

    private(set) var proposals: [UUID: Proposal] = [:]
    /// A coordinator whose threads are being started: Start shows it.
    private(set) var starting: Set<UUID> = []
    @ObservationIgnored private let store: AgentSessionStore
    @ObservationIgnored private let worktrees: ThreadWorktrees

    init(store: AgentSessionStore = .shared, worktrees: ThreadWorktrees = .live()) {
        self.store = store
        self.worktrees = worktrees
    }

    func proposal(for coordinator: UUID) -> Proposal? { proposals[coordinator] }

    private func session(_ id: UUID) -> AgentSession? { store.sessions.first { $0.id == id } }

    private func threads(of lead: UUID) -> [AgentSession] { ThreadReports.threads(of: lead, in: store.sessions) }

    /// Whether Start can make the worktrees here (the direct build, never the test host).
    var canStart: Bool { worktrees.enabled() }

    // MARK: - The tools

    func propose(from lead: UUID, json: String) -> LunaMCPHost.ToolResult {
        guard let s = session(lead), s.leads else { return .init(text: Self.notLead, isError: true) }
        switch CoordinatorTools.proposal(from: json, kind: s.kind, existing: threads(of: lead).count) {
        case .failure(let refusal): return .init(text: refusal.words, isError: true)
        case .success(let specs):
            proposals[lead] = Proposal(id: UUID(), coordinator: lead, threads: specs, since: Date())
            return .init(text: "Shown to the user as a plan of \(specs.count) thread\(specs.count == 1 ? "" : "s"). "
                + "Nothing starts until they press Start; you'll get a message when the threads start. End your turn now.")
        }
    }

    /// Start N threads, the user's click: each in its own worktree, told its
    /// job; then the coordinator hears which started. Throws on the first
    /// that couldn't start (those before it run).
    @discardableResult
    func start(_ lead: UUID) async throws -> [UUID] {
        guard let proposal = proposals[lead], let s = session(lead), !starting.contains(lead) else { return [] }
        guard threads(of: lead).count + proposal.threads.count <= CoordinatorTools.maxThreads else {
            throw StartRefused(why: "A coordinator has \(CoordinatorTools.maxThreads) threads at most.")
        }
        guard worktrees.enabled() else { throw StartRefused(why: "Threads need their own worktrees: Luna's direct build, with Session tools on.") }
        starting.insert(lead)
        defer { starting.remove(lead) }
        proposals[lead] = nil
        var started: [UUID] = []
        var done: [CoordinatorTools.ThreadSpec] = []
        for spec in proposal.threads {
            let w = CoordinatorTools.worktree(repo: s.cwd, spec: spec, branches: await worktrees.branches(s.cwd), exists: worktrees.exists)
            try await worktrees.add(w)
            let id = try await store.open(kind: spec.engine, cwd: w.folder, title: spec.name, coordinator: lead)
            try await store.send(spec.prompt, to: id, context: CoordinatorTools.threadContext(coordinator: s.title))
            started.append(id)
            done.append(CoordinatorTools.ThreadSpec(name: spec.name, prompt: spec.prompt, engine: spec.engine, branch: w.branch))
        }
        try? await store.send(CoordinatorTools.started(done), to: lead, steer: false, yours: false)
        return started
    }

    /// Change the plan: the card goes; the composer asks the coordinator for another.
    func discard(_ lead: UUID) { proposals[lead] = nil }

    struct StartRefused: LocalizedError {
        let why: String
        var errorDescription: String? { why }
    }

    func send(from lead: UUID, json: String) async -> LunaMCPHost.ToolResult {
        guard let s = session(lead), s.leads else { return .init(text: Self.notLead, isError: true) }
        let args = Self.args(json)
        let message = (args["message"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else { return .init(text: "thread_send needs a message.", isError: true) }
        guard let thread = own(args["thread"] as? String, of: lead) else { return .init(text: Self.notOwn, isError: true) }
        do {
            try await store.send(message, to: thread.id, steer: false, yours: false)
            return .init(text: "Sent to \(thread.title).")
        } catch {
            return .init(text: "Not sent: \(error.localizedDescription)", isError: true)
        }
    }

    func read(from lead: UUID, json: String) -> LunaMCPHost.ToolResult {
        guard let s = session(lead), s.leads else { return .init(text: Self.notLead, isError: true) }
        guard let thread = own(Self.args(json)["thread"] as? String, of: lead) else { return .init(text: Self.notOwn, isError: true) }
        return .init(text: CoordinatorTools.read(thread))
    }

    func workUpdate(from lead: UUID, json: String) -> LunaMCPHost.ToolResult {
        guard let s = session(lead), s.leads else { return .init(text: Self.notLead, isError: true) }
        switch WorkItems.update(s.work, with: json) {
        case .failure(let why): return .init(text: why.words, isError: true)
        case .success(let list):
            store.setWork(list, for: lead)
            return .init(text: "Work list: " + list.map { "\($0.id) \($0.status.rawValue)" }.joined(separator: ", ") + ".")
        }
    }

    func report(from thread: UUID, json: String) -> LunaMCPHost.ToolResult {
        let text = (Self.args(json)["report"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .init(text: "thread_report needs a report.", isError: true) }
        guard store.threadReported(text, from: thread) else { return .init(text: "Only a thread reports to a coordinator.", isError: true) }
        return .init(text: "Reported to your coordinator.")
    }

    /// One of the coordinator's own threads, by name or id.
    private func own(_ key: String?, of lead: UUID) -> AgentSession? {
        guard let key = key?.trimmingCharacters(in: .whitespaces), !key.isEmpty else { return nil }
        return threads(of: lead).first { $0.title.caseInsensitiveCompare(key) == .orderedSame || $0.id.uuidString == key.uppercased() }
    }

    private static func args(_ json: String) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] ?? [:]
    }

    nonisolated static let notLead = "Only a coordinator session has threads."
    nonisolated static let notOwn = "No thread of yours by that name."

    // MARK: - From the MCP host

    /// A coordinator tool asked for the agent session `agentSessionId`: the session is Luna's, found by that id.
    static func call(_ name: String, json: String, agentSessionId: String?, sessions: AgentSessionStore = .shared) async -> LunaMCPHost.ToolResult {
        guard let id = await MainActor.run(body: { () -> UUID? in
            guard let a = agentSessionId else { return nil }
            return sessions.sessions.first { $0.agentSessionId == a }?.id
        }) else { return .init(text: SessionAsks.notOurs, isError: true) }
        switch name {
        case "thread_propose": return await shared.propose(from: id, json: json)
        case "thread_send": return await shared.send(from: id, json: json)
        case "thread_read": return await shared.read(from: id, json: json)
        case "work_update": return await shared.workUpdate(from: id, json: json)
        case "thread_report": return await shared.report(from: id, json: json)
        default: return .init(text: "No tool named \(name).", isError: true)
        }
    }
}
