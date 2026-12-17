import Foundation
import LunaCore

/// What agents ask of you through Luna's MCP, at work (Labs: Session tools):
/// the steps only you can do (`needs_you`), held for Done or Not now, and
/// the keys it asks for (`secret_request`), held for Give or Refuse. Each
/// call waits for your click, up to `SessionAsks.holdFor`; past it the step
/// stays in Needs you and a later click tells the agent as a message, which
/// is your click. A closed session's steps go with it.
@MainActor
@Observable
final class SessionAskDesk {
    static let shared = SessionAskDesk()

    private(set) var steps: [SessionAsks.Step] = []
    /// Keys asked for and not yet given or refused: names only, never a value.
    private(set) var secrets: [SessionAsks.SecretRequest] = []
    @ObservationIgnored private let held: HeldAsk<SessionAsks.Outcome>
    /// A message to a session, from your click on a step whose call stopped waiting.
    @ObservationIgnored private let tell: @MainActor (UUID, String) -> Void
    @ObservationIgnored private var watching = false
    @ObservationIgnored private let sessions: AgentSessionStore
    /// Where a given key is kept: its session's own Keychain item.
    @ObservationIgnored private let vault: SessionSecrets
    /// The session now has a secret by that name, handed in at its later spawns.
    @ObservationIgnored private let noted: @MainActor (UUID, String) -> Void

    init(holdFor: Duration = SessionAsks.holdFor,
         tell: (@MainActor (UUID, String) -> Void)? = nil,
         secrets: SessionSecrets = .shared,
         noted: (@MainActor (UUID, String) -> Void)? = nil,
         sessions: AgentSessionStore = .shared,
         sleep: (@MainActor (Duration) async -> Void)? = nil) {
        held = HeldAsk(holdFor: holdFor, sleep: sleep)
        self.sessions = sessions
        self.tell = tell ?? { id, text in Task { try? await sessions.send(text, to: id) } }
        self.vault = secrets
        self.noted = noted ?? { sessions.noteSecret($1, for: $0) }
    }

    func steps(for session: UUID) -> [SessionAsks.Step] { steps.filter { $0.session == session } }
    func secrets(for session: UUID) -> [SessionAsks.SecretRequest] { secrets.filter { $0.session == session } }

    /// `needs_you`: the step joins Needs you and the call waits for your click.
    func needsYou(session: UUID, agentSessionId: String?, who: String, project: String?,
                  title: String, why: String) async -> LunaMCPHost.ToolResult {
        guard steps(for: session).count < SessionAsks.openAtMost else { return .init(text: SessionAsks.full, isError: true) }
        let step = SessionAsks.Step(id: UUID(), session: session, agentSessionId: agentSessionId, title: title, why: why,
                                    since: Date(), who: who, project: project)
        steps.append(step)
        let outcome = await held.wait(step.id, late: .stillOpen)
        return .init(text: SessionAsks.reply(outcome, title: outcome == .closed ? "" : title))
    }

    /// `secret_request`: a card in its thread with a secure field; the call waits for Give or Refuse.
    func secretRequest(session: UUID, who: String, name raw: String, why: String) async -> LunaMCPHost.ToolResult {
        guard let name = SessionAsks.secretName(raw) else { return .init(text: SessionAsks.badName, isError: true) }
        guard !secrets(for: session).contains(where: { $0.name == name }) else {
            return .init(text: "\(name) is already asked for: wait for the user.", isError: true)
        }
        let request = SessionAsks.SecretRequest(id: UUID(), session: session, name: name, why: String(why.prefix(SessionAsks.whyLimit)),
                                                since: Date(), who: who)
        secrets.append(request)
        let outcome = await held.wait(request.id, late: .stillOpen)
        return .init(text: SessionAsks.secretReply(outcome, name: name))
    }

    /// Give: the value goes to the session's Keychain item, never anywhere else; the agent hears only its name.
    func give(_ id: UUID, value: String) {
        guard let request = secrets.first(where: { $0.id == id }), !value.isEmpty else { return }
        secrets.removeAll { $0.id == id }
        vault.give(value, name: request.name, session: request.session)
        noted(request.session, request.name)
        if !held.finish(id, .done) { tell(request.session, SessionAsks.secretLater(.done, name: request.name)) }
    }

    func refuse(_ id: UUID) {
        guard let request = secrets.first(where: { $0.id == id }) else { return }
        secrets.removeAll { $0.id == id }
        if !held.finish(id, .notNow) { tell(request.session, SessionAsks.secretLater(.notNow, name: request.name)) }
    }

    /// Done or Not now, from your click: the waiting call's reply, else a message to its session.
    func resolve(_ id: UUID, _ outcome: SessionAsks.Outcome) {
        guard let step = steps.first(where: { $0.id == id }) else { return }
        steps.removeAll { $0.id == id }
        if !held.finish(id, outcome) { tell(step.session, SessionAsks.later(outcome, title: step.title)) }
    }

    /// The session closed: its steps go, and a call still waiting hears so.
    func closed(session: UUID) {
        let gone = steps(for: session).map(\.id) + secrets(for: session).map(\.id)
        steps.removeAll { $0.session == session }
        secrets.removeAll { $0.session == session }
        for id in gone { held.finish(id, .closed) }
    }

    // MARK: - From the MCP host

    /// A Luna tool asked of the desk, for the agent session `agentSessionId`:
    /// the session is Luna's, found by that id.
    static func call(_ name: String, json: String, agentSessionId: String?, desk: SessionAskDesk = .shared) async -> LunaMCPHost.ToolResult {
        await MainActor.run { desk.watchClosing() }
        guard let found = await MainActor.run(body: { () -> (UUID, String, String)? in
            guard let id = agentSessionId, let s = desk.sessions.sessions.first(where: { $0.agentSessionId == id }) else { return nil }
            return (s.id, "\(s.kind.displayName) in \(s.title)", s.cwd.lastPathComponent)
        }) else { return .init(text: SessionAsks.notOurs, isError: true) }
        switch name {
        case "needs_you":
            guard let step = SessionAsks.step(from: json) else { return .init(text: SessionAsks.noTitle, isError: true) }
            return await desk.needsYou(session: found.0, agentSessionId: agentSessionId, who: found.1, project: found.2,
                                         title: step.title, why: step.why)
        case "secret_request":
            let args = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] ?? [:]
            return await desk.secretRequest(session: found.0, who: found.1, name: args["name"] as? String ?? "",
                                              why: args["why"] as? String ?? "")
        default:
            return .init(text: "No tool named \(name).", isError: true)
        }
    }

    private func watchClosing() {
        guard !watching else { return }
        watching = true
        sessions.watch(status: { _, _ in }, closed: { [weak self] s in self?.closed(session: s.id) })
    }
}
