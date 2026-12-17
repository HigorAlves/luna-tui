import Darwin
import Foundation

/// The session tools for a Claude Code session outside Luna, through the mod
/// (`POST /v1/tools/{name}` on luna.sock; docs/notch/MODS.md). Only while both flags
/// are on: else the route isn't there and a session's start is answered as it
/// always was. A session is given one capability as it starts, kept in memory
/// by Luna and by its mod, and every call carries it: no session speaks as
/// another. What it may do is less than a session of Luna's: it reads and it
/// proposes; it holds no ticket and keeps no plan here.
@MainActor
final class OutsideTools {
    static let shared = OutsideTools()

    nonisolated static var names: Set<String> {
        SessionToolList.reads.subtracting(["plan_read"]).union(["ticket_propose", "jira_propose", "slack_propose", "github_propose", "proposal_status"])
    }
    nonisolated static var tools: [[String: Any]] { SessionToolList.tools.filter { names.contains($0["name"] as? String ?? "") } }
    nonisolated static let sessionsAtMost = 64

    /// The process on the other end of a start, as the system says.
    struct Peer {
        let pid: pid_t
        /// Claude Code itself, as Anthropic signs it.
        let isClaude: Bool
    }

    private struct Guest {
        let agentSession: String
        let capability: String
        /// The process that asked for it: the only one it is said to again.
        let pid: pid_t
        let id = UUID()
        let folder: String
    }

    private var guests: [String: Guest] = [:]
    private let desk: () -> SessionToolDesk
    private let proposals: ProposalDesk
    /// A session Luna runs has Luna's own tools, whatever its mod says.
    private let isOurs: (String) -> Bool
    private let isAlive: (pid_t) -> Bool
    /// The folder a process is in: what a start says of itself isn't asked.
    private let folder: (pid_t) -> String?

    init(desk: @escaping () -> SessionToolDesk = { .shared }, proposals: ProposalDesk? = nil,
         isOurs: @escaping (String) -> Bool = { id in AgentSessionStore.shared.sessions.contains { $0.agentSessionId == id } },
         isAlive: @escaping (pid_t) -> Bool = { kill($0, 0) == 0 || errno == EPERM },
         folder: @escaping (pid_t) -> String? = PeerProcess.folder) {
        self.folder = folder
        self.desk = desk
        self.proposals = proposals ?? .shared
        self.isOurs = isOurs
        self.isAlive = isAlive
    }

    // MARK: Whether it is there, off the main thread

    private final class Offered: @unchecked Sendable {
        private let lock = NSLock()
        private var on = false
        var value: Bool { get { lock.withLock { on } } set { lock.withLock { on = newValue } } }
    }
    private nonisolated static let offered = Offered()
    /// Read on a connection's thread: off, the socket is as if this were never built.
    nonisolated static var isOffered: Bool { offered.value }

    /// Follows the flags, once, at launch.
    func follow(_ flags: FeatureFlags = .shared) {
        func take() {
            let on = flags.isOn(.sessionsPro)
            Self.offered.value = on
            if !on { forgetAll() }
        }
        take()
        flags.onChange(of: .sessionsPro) { _ in take() }
    }

    // MARK: A session

    /// What a session's start or hello is answered with: its capability and the tools, or nothing. To Claude Code's
    /// own process alone; said once, and again only to the process it was first said to.
    func greet(_ payload: [String: Any], peer: Peer?) -> [String: Any] {
        guard let id = payload["session_id"] as? String, (8...128).contains(id.utf8.count), let peer, peer.pid > 1, peer.isClaude,
              payload["agent"] == nil, !isOurs(id) else { return [:] }
        prune()
        if let known = guests[id] { return known.pid == peer.pid ? answer(known) : [:] }
        guard guests.count < Self.sessionsAtMost, let folder = folder(peer.pid) else { return [:] }
        let guest = Guest(agentSession: id, capability: Self.capability(), pid: peer.pid, folder: folder)
        guests[id] = guest
        return answer(guest)
    }

    /// Those whose process is gone.
    func prune() { for (id, guest) in guests where !isAlive(guest.pid) { end(id) } }

    private func answer(_ guest: Guest) -> [String: Any] { ["tools": ["capability": guest.capability, "list": Self.tools]] }

    private nonisolated static func capability() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    /// The session said it ended: its own process, or nobody.
    func end(_ agentSession: String, pid: pid_t?) {
        guard let pid, guests[agentSession]?.pid == pid else { return }
        end(agentSession)
    }

    /// Its cards go with it, and its capability opens nothing.
    private func end(_ agentSession: String) {
        guard let guest = guests.removeValue(forKey: agentSession) else { return }
        proposals.closed(session: guest.id)
    }

    private func forgetAll() { for id in guests.keys { end(id) } }

    // MARK: A call

    /// The status and the body of one call: its capability, from its own process.
    func call(_ name: String, session: String, capability: String, pid: pid_t?, json: String) async -> (Int, String) {
        guard Self.names.contains(name) else { return (404, "{}") }
        guard let guest = guests[session], LunaMCPHost.same(guest.capability, capability), guest.pid == pid else { return (403, ModBridge.json(["error": "Luna gave this session no tools."])) }
        let folder = URL(fileURLWithPath: guest.folder)
        let result = await desk().call(name, json: json, caller: .init(session: guest.id, who: "Claude Code in \(folder.lastPathComponent)", folder: folder, isOurs: false))
        return (200, ModBridge.json(["text": result.text, "isError": result.isError]))
    }

    // MARK: Its cards

    /// The agent's own session id, for a session outside Luna.
    func agentSession(of session: UUID) -> String? { guests.values.first { $0.id == session }?.agentSession }
    /// Its cards' session, for the agent's own id.
    func session(of agentSession: String) -> UUID? { guests[agentSession]?.id }

    /// Where a session's cards are read, in the window: its thread, a terminal's too.
    func show(_ session: UUID) {
        BoardNavigator.shared.show(session: agentSession(of: session).map(HookServer.taskId(forSession:)) ?? session.uuidString)
    }
}
