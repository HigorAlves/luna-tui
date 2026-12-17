import Foundation
import LunaCore
import Darwin
import Observation
import AppKit
import LunaRuntime
import BuddyEngine

/// Where Claude Code reaches Luna: the luna mod (tools/plugins/luna) speaks HTTP to
/// it over a Unix socket — see `ModBridge` and docs/notch/MODS.md. Each connection
/// is read on a thread of its own; what it says is acted on on the main actor.
/// It turns session events into the island's rows, holds permission requests
/// and questions until the user answers them, and hands each session the
/// commands typed for it in the notch.
final class HookServer: @unchecked Sendable {
    static let shared = HookServer()

    /// Luna's folder in Application Support: the socket, the mod's bundle, the drop inbox.
    static var supportDir: URL {
        URL.applicationSupportDirectory.appending(path: "Luna")
    }
    static var socketPath: String {
        #if APPSTORE
        // Sandboxed, NSHomeDirectory() is the container's Data directory.
        return (NSHomeDirectory() as NSString).appendingPathComponent("luna.sock")
        #else
        return supportDir.appendingPathComponent("luna.sock").path
        #endif
    }

    static func directSocketPath(home: String) -> String {
        home + "/Library/Application Support/Luna/luna.sock"
    }

    /// The container root, not its Application Support: that path is 112
    /// bytes for a short account name, past what a Unix socket path may hold.
    static func appStoreSocketPath(home: String) -> String {
        home + "/Library/Containers/dev.higoralves.LunaAppStore/Data/luna.sock"
    }

    /// `sun_path` holds 104 bytes, the terminating NUL included.
    static func fitsSocketPath(_ path: String) -> Bool {
        path.utf8.count < MemoryLayout.size(ofValue: sockaddr_un().sun_path)
    }


    /// How long a held request waits before it is left to the terminal. The
    /// mod gives up at 118 s on its own, in case Luna is wedged.
    static let heldReplyTimeout: TimeInterval = 115

    /// A PermissionRequest the mod is waiting on: the connection its HTTP
    /// response goes back on. The mod returns that response's body from
    /// `classic.PermissionRequest` as is.
    struct HeldReply: Sendable {
        let fd: Int32
    }

    /// A request from a session Luna runs, held the same way: its answer is
    /// the body of Claude's `can_use_tool` reply, written to that session's
    /// stdin (`ClaudeCodeTransport`). The same object as a hook's decision.
    struct StreamReply: Sendable {
        let send: @Sendable (_ body: String) -> Void
    }

    /// Every request held, oldest first, observable. Main actor only, like the queue it mirrors.
    @Observable
    final class HeldRequests: @unchecked Sendable {
        var approvals: [ApprovalInfo] = []
        var questions: [PendingQuestion] = []
        /// Sessions whose `ExitPlanMode` the user allowed, by session id: the
        /// window takes each out of plan mode, then forgets it.
        var approvedPlans: [String] = []
        /// Questions the user put off (For later, Labs: Session tools), by
        /// `PendingQuestion.id`: still held, still counted, never answered by
        /// it; the notch just doesn't open for them.
        var later: Set<String> = []
    }

    /// Where a held request's answer goes: the mod's socket (a terminal
    /// session), or the stdin of a session Luna runs. One queue, one click.
    enum Reply: Sendable {
        case socket(HeldReply)
        case stream(StreamReply)
    }

    /// Commands from the notch, waiting for each session's next poll.
    let commands: ModCommandQueue

    /// The session rows, the held requests, the event routes: the facade below
    /// delegates to them, so every caller keeps one entry point.
    let sessions: SessionTasks
    let queue: ApprovalQueue
    private let router: EventRouter

    /// The whole queue as the window reads it: each session Luna runs shows
    /// its own waiting card, not only the one at the head on the notch.
    var held: HeldRequests { queue.held }

    /// A Luna-run session's autopilot (Labs: Session tools), by the agent's
    /// session id: within its scope it answers through `decide` and
    /// `answerQuestion` here, the one path; nil asks as always.
    var autopilot: @MainActor (String) -> Autopilot.Pilot? {
        get { queue.autopilot }
        set { queue.autopilot = newValue }
    }

    /// A session that has not polled for this long is gone. The mod polls
    /// without pause, so this is how a terminal closed without SessionEnd ends.
    static let heartbeatTimeout: TimeInterval = 60

    /// How long a command poll waits before answering `[]`. Short, because
    /// Claude Code waits for the mod's in-flight poll before it takes the next
    /// queued prompt (stream-json input): the hold is the floor of that wait.
    static let pollTimeout: TimeInterval = 1


    /// The long-lived objects the queue and the router reach, as lazy handles: `HookServer.shared` is built while
    /// the others are (`IslandState` reads it), so each is looked up when it is used, never in an init.
    struct Collaborators: Sendable {
        var state: @MainActor @Sendable () -> IslandState = { .shared }
        var inbox: @MainActor @Sendable () -> InboxDeck = { .shared }
        var focus: @MainActor @Sendable () -> FocusSession = { .shared }
        var sound: @MainActor @Sendable () -> SoundEngine = { .shared }
        var flags: @MainActor @Sendable () -> FeatureFlags = { .shared }
        var sessions: @MainActor @Sendable () -> AgentSessionStore = { .shared }
        var conversations: @MainActor @Sendable () -> ConversationReader = { .shared }
        var outside: @MainActor @Sendable () -> OutsideTools = { .shared }
        var scenes: @MainActor @Sendable () -> SceneTriggers = { .shared }
        var gitContext: @MainActor @Sendable () -> SessionGitContext = { .shared }
        var usage: @MainActor @Sendable () -> UsageTracker = { .shared }
        var pomodoro: @MainActor @Sendable () -> PomodoroEngine = { .shared }
    }

    let collaborators: Collaborators

    private init() {
        let collaborators = Collaborators()
        self.collaborators = collaborators
        let commands = ModCommandQueue()
        let sessions = SessionTasks(commands: commands)
        let queue = ApprovalQueue(sessions: sessions, respond: { HookSocket.respond(fd: $0, status: $1, body: $2) },
                                  log: { HookServer.writeLog($0) }, collaborators: collaborators)
        self.commands = commands
        self.sessions = sessions
        self.queue = queue
        self.router = EventRouter(queue: queue, sessions: sessions, commands: commands, log: { HookServer.writeLog($0) }, collaborators: collaborators)
    }

    // MARK: - Starting

    /// The test suite runs inside Luna.app. Binding there would unlink the
    /// socket of the Luna the developer is running and leave it deaf.
    static let isTestHost = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    func start() {
        guard !Self.isTestHost else { return }
        LunaMCPHost.sweep()
        Task { @MainActor in
            self.collaborators.outside().follow()
            StartWork.follow()
        }
        let router = self.router
        HookSocket(path: Self.socketPath, log: { HookServer.writeLog($0) },
                   onRequest: { router.route(fd: $0, request: $1) }).start()
    }

    /// The retired luna-hook relay opened with a JSON line's `{`; the mod opens
    /// with an HTTP method.
    static func isLegacyRelay(firstByte: UInt8) -> Bool { firstByte == UInt8(ascii: "{") }

    /// A harness's read of, or report on, the ticket its run's token names.
    @MainActor
    static func answerTask(id: String, action: ModBridge.TaskAction, token: String, payload: [String: Any],
                           runs: RunController = .shared) -> (Int, String) {
        func refusal(_ error: Error) -> (Int, String) {
            switch error as? RunController.ReportError {
            case .unknownToken?: (403, ModBridge.json(["error": "This session wasn't started for a ticket."]))
            case .noSuchTask?: (404, ModBridge.json(["error": "That isn't this run's ticket."]))
            case .badValue(let why)?: (400, ModBridge.json(["error": why]))
            case nil: (500, ModBridge.json(["error": "\(error)"]))
            }
        }
        do {
            if action == .read { return (200, ModBridge.json(try runs.read(token: token, task: id))) }
            guard let report = ModBridge.taskReport(action, payload: payload) else {
                return (400, ModBridge.json(["error": "Luna couldn't read that \(action.rawValue)."]))
            }
            try runs.report(token: token, task: id, report)
            return (200, "{}")
        } catch {
            return refusal(error)
        }
    }

    // MARK: - Commands to a session

    /// Asks a live session to do something. The mod picks it up on its next poll.
    @MainActor
    func send(_ command: ModCommand, to sessionId: String) {
        guard collaborators.state().tasks.contains(where: { $0.id == Self.taskId(forSession: sessionId) }) else { return }
        commands.enqueue(command, for: sessionId)
    }

    /// The hooks Claude Code fires, and the ones the mod adds (`Luna…`).
    enum HookEvent: String {
        case sessionStart = "SessionStart", sessionEnd = "SessionEnd"
        case userPromptSubmit = "UserPromptSubmit", preCompact = "PreCompact"
        case preToolUse = "PreToolUse", postToolUse = "PostToolUse", postToolUseFailure = "PostToolUseFailure"
        case notification = "Notification", stop = "Stop", stopFailure = "StopFailure"
        case subagentStart = "SubagentStart", subagentStop = "SubagentStop"
        case lunaHello = "LunaHello", lunaMeasure = "LunaMeasure", lunaTurn = "LunaTurn"
        case lunaNotify = "LunaNotify", lunaAction = "LunaAction"
        /// Codex's: Esc in a Codex terminal (`CodexHooks`).
        case interrupt = "Interrupt"
    }

    /// Who an event or a permission request is about, as every one of them says.
    struct SessionFields {
        let sessionId: String
        let cwd: String
        /// The folder's name, aliased (`aliasProjectName`); "Session" for none.
        let projectName: String
        let bundleId: String
        /// The terminal, as the session's environment names it.
        let terminal: String
        let transcript: String
        /// Codex in a terminal (`CodexHooks.agent`), else Claude Code.
        let kind: AgentKind

        init(_ payload: [String: Any]) {
            let text = { (key: String) in payload[key] as? String ?? "" }
            sessionId = payload["session_id"] as? String ?? "unknown"
            cwd = text("cwd")
            let folder = URL(filePath: cwd).lastPathComponent
            projectName = HookServer.aliasProjectName(folder.isEmpty ? "Session" : folder)
            bundleId = text("bundle_id")
            terminal = text("term_program").isEmpty ? bundleId : text("term_program")
            kind = text("agent") == CodexHooks.agent ? .codex : .claudeCode
            // Codex's rollout isn't Claude Code's transcript: the conversation reader never reads it.
            transcript = kind == .codex ? "" : text("transcript_path")
        }
    }

    // MARK: - Delegates

    /// Internal rather than private so the terminal-agnostic routing can be
    /// driven directly from tests.
    @MainActor
    func processEvent(name: String, payload: [String: Any]) { router.processEvent(name: name, payload: payload) }

    @MainActor
    func answerQuestion(_ answer: String, for id: String? = nil) { queue.answerQuestion(answer, for: id) }

    @MainActor
    func markForLater(_ id: String) { queue.markForLater(id) }

    @MainActor
    func dismissQuestion() { queue.dismissQuestion() }

    /// Test hook: answers everything held with no decision.
    @MainActor
    func releaseAllHeldReplies() { queue.releaseAllHeldReplies() }

    /// Internal rather than private so tests can hold a request on a socket pair.
    @MainActor
    func processPermissionRequest(reply held: HeldReply, payload: [String: Any]) {
        queue.processPermissionRequest(reply: .socket(held), payload: payload)
    }

    @MainActor
    @discardableResult
    func processPermissionRequest(reply held: Reply, payload: [String: Any]) -> UUID? {
        queue.processPermissionRequest(reply: held, payload: payload)
    }

    @MainActor
    func cancelStream(_ token: UUID) { queue.cancelStream(token) }

    @MainActor
    func cancelHeld(lunaRequest id: String) { queue.cancelHeld(lunaRequest: id) }

    @MainActor
    func surfaceHeld() { queue.surfaceHeld() }

    @MainActor
    func decide(_ decision: Decision, for id: UUID? = nil, message: String? = nil) {
        queue.decide(decision, for: id, message: message)
    }

    static func parseQuestion(from payload: [String: Any], sessionId: String) -> PendingQuestion? {
        ApprovalQueue.parseQuestion(from: payload, sessionId: sessionId)
    }
    static func isReadablePermission(_ payload: [String: Any]) -> Bool { ApprovalQueue.isReadablePermission(payload) }
    @MainActor static func viewedSession(_ state: IslandState) -> String? { ApprovalQueue.viewedSession(state) }
    @MainActor static func pins(stillHeld: Bool) -> Bool { ApprovalQueue.pins(stillHeld: stillHeld) }
    nonisolated static func reason(_ payload: [String: Any]) -> String? { ApprovalQueue.reason(payload) }
    nonisolated static func planText(tool: String, input: [String: Any]) -> String? { ApprovalQueue.planText(tool: tool, input: input) }
    static func streamDecision(_ decision: String, payload: [String: Any], message: String? = nil) -> [String: Any] {
        ApprovalQueue.streamDecision(decision, payload: payload, message: message)
    }
    nonisolated static func inboxArrival(mode: IslandMode, view: IslandView, viewingAsker: Bool) -> InboxArrival {
        ApprovalQueue.inboxArrival(mode: mode, view: view, viewingAsker: viewingAsker)
    }

    /// What a held request does to the island as it comes up.
    enum InboxArrival: Equatable, Sendable {
        /// The island opens on the Inbox's card.
        case open
        /// The open island shows the Inbox's card.
        case takeOver
        /// The island stays as it is: the request is counted, and docks in its session.
        case waits
    }

    /// What a click or a key on the Inbox's card answers.
    enum Decision: String {
        case allow, always, deny
        /// Not answered here: Claude Code asks in the terminal.
        case ask
    }

    /// Whether a session still showing Finished rests to idle: not when a new
    /// turn, an approval or a question took its place meanwhile.
    nonisolated static func restsAfterFinished(_ state: BotState) -> Bool { state == .finished }

    /// The first meaningful line of a reply, for the ticker and the finished view.
    static func summaryLine(_ text: String) -> String? {
        let line = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "#*->` ")) }
            .first { !$0.isEmpty }
        return line.map { String($0.prefix(80)) }
    }

    // MARK: - Stale sessions

    /// A session that never polled is dropped after this long without a word.
    /// One that polls is judged by `heartbeatTimeout` instead: closing a
    /// terminal window sends no SessionEnd.
    static let sessionIdleTimeout: TimeInterval = 30 * 60

    /// How much scrollback a session keeps.
    static let maxSteps = 60

    /// How far a session's `lastActivity` may lag its last event. What reads
    /// it by the clock is the stale sweep (a minute, half an hour) and the
    /// "3m" label; the order of sessions never lags (`ensureSessionTask`).
    static let activityGranularity: TimeInterval = 1

    @MainActor
    static func pruneStaleSessions(now: Date = Date(),
                                   timeout: TimeInterval = HookServer.sessionIdleTimeout,
                                   state: IslandState = .shared, server: HookServer = .shared) {
        let dead = state.tasks.filter {
            guard AgentTask.isClaudeSession($0.id) else { return false }
            let sessionId = String($0.id.dropFirst("claude_".count))
            if let polled = server.commands.lastPoll(for: sessionId) {
                // The mod polls without pause, so silence means the session is gone.
                return now.timeIntervalSince(max(polled, $0.lastActivity)) > heartbeatTimeout
            }
            // Never polled: Luna restarted under it, or the poll cannot get
            // through. Its events still prove it alive.
            return now.timeIntervalSince($0.lastActivity) > timeout
        }
        server.collaborators.outside().prune()
        guard !dead.isEmpty else { return }
        let deadIds = Set(dead.map(\.id))
        state.tasks.removeAll { deadIds.contains($0.id) }
        for task in dead {
            let sessionId = String(task.id.dropFirst("claude_".count))
            // Its terminal is gone; nothing will act on an answer.
            server.queue.releaseHeld(for: sessionId)
            server.sessions.forgetSession(sessionId)
        }

        if let focus = state.focusId, deadIds.contains(focus) {
            state.focusId = state.claudeSessions.first?.id
            state.focusPinnedAt = nil
        }
        // No `syncMode()`: a terminal that went silent is no sign of anyone
        // being there, and a hidden island must not come out for it.
        state.syncView()
    }

    // MARK: - Sessions

    /// Task id for a Claude Code session.
    ///
    /// Each concurrent session gets its own pill. Before this, every session
    /// wrote to one shared `integration_claude` row, so two sessions fought
    /// over the same name, state and ticker — last write won and the other
    /// session was invisible.
    static func taskId(forSession sessionId: String) -> String { "claude_\(sessionId)" }

    // MARK: - Project names

    /// Shared with `UsageTracker` so a project is spelled the same way in the
    /// pill and in the spend chart.
    static func aliasProjectName(_ name: String) -> String {
        ["luna": "Luna"][name.lowercased()] ?? name
    }

    // MARK: - Step labels

    /// What the ticker calls each tool; any other goes by its own name.
    private static let toolVerbs = [
        "Bash": "Run", "Read": "Read", "Write": "Write", "Edit": "Edit", "MultiEdit": "Edit",
        "Glob": "Find", "Grep": "Search", "LS": "List", "WebSearch": "Web search", "WebFetch": "Fetch",
        "TodoWrite": "Tasks", "Task": "Agent", "NotebookEdit": "Notebook",
    ]

    /// A tool call as one ticker line: "Run · npm test", "Edit · IslandState.swift".
    /// The detail is the first the call has of a command, a path's file name or
    /// a query, cut to 40 characters.
    static func stepLabel(tool: String, input: [String: Any]) -> String {
        let verb = toolVerbs[tool] ?? tool
        let fileName = { (path: String) in URL(filePath: path).lastPathComponent }
        let details: [(String, (String) -> String)] = [
            ("command", { String($0.prefix(40)) }), ("path", fileName), ("file_path", fileName), ("query", { String($0.prefix(40)) }),
        ]
        for (field, shorten) in details {
            if let value = input[field] as? String { return "\(verb) · \(shorten(value))" }
        }
        return verb
    }

    /// Claude Code's word that it is waiting on a usage limit. "limite d" is
    /// how a French-speaking terminal session put it.
    static func saysRateLimited(_ message: String) -> Bool {
        let lower = message.lowercased()
        return lower.contains("rate limit") || lower.contains("limite d")
    }


    // MARK: - Luna's log

    /// Luna's own log, `~/Library/Logs/Luna/nb.log`, for other services too.
    func log(_ message: String) { Self.writeLog(message) }

    private static let logFile = LogFile(
        url: FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs/Luna/nb.log"))

    static func writeLog(_ message: String) {
        guard !isTestHost else { return }
        logFile.write(message)
    }

    // MARK: - Legacy luna-hook cleanup
    // Luna used to wire a relay script, luna-hook, into ~/.claude/settings.json.
    // The luna mod replaced it; all that is left is removing it.

    /// Only the relay is ours: a user's lunar-lander.sh must survive cleanup.
    static func isOwnHookCommand(_ command: String?) -> Bool {
        guard let command else { return false }
        return command.contains("/luna-hook")
    }

    /// True when any hook in this settings.json matcher belongs to us.
    static func matcherIsOurs(_ matcher: [String: Any]) -> Bool {
        (matcher["hooks"] as? [[String: Any]])?
            .contains { isOwnHookCommand($0["command"] as? String) } ?? false
    }

    /// The hook events luna-hook is still wired into, sorted. Empty: nothing to clean.
    static func legacyHookEvents(in settings: [String: Any]) -> [String] {
        guard let hooks = settings["hooks"] as? [String: Any] else { return [] }
        return hooks.compactMap { event, matchers in
            (matchers as? [[String: Any]] ?? []).contains(where: matcherIsOurs) ? event : nil
        }.sorted()
    }

    /// The settings with luna-hook taken out and everything else as it was.
    static func removingLegacyHooks(from settings: [String: Any]) -> [String: Any] {
        guard var hooks = settings["hooks"] as? [String: Any] else { return settings }
        for (event, value) in hooks {
            guard var matchers = value as? [[String: Any]] else { continue }
            matchers.removeAll(where: matcherIsOurs)
            hooks[event] = matchers.isEmpty ? nil : matchers
        }
        var settings = settings
        settings["hooks"] = hooks.isEmpty ? nil : hooks
        return settings
    }

    /// `settings.json.bak-yyyyMMdd-HHmmss`, beside the file.
    static func backupURL(for settingsURL: URL, now: Date = Date()) -> URL {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return settingsURL.deletingLastPathComponent()
            .appendingPathComponent("settings.json.bak-\(formatter.string(from: now))")
    }

    /// The hook events luna-hook is wired into in `claudeDirectory`/settings.json.
    static func legacyHookEvents(claudeDirectory: URL) -> [String] {
        guard let data = try? Data(contentsOf: claudeDirectory.appendingPathComponent("settings.json")),
              let settings = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return [] }
        return legacyHookEvents(in: settings)
    }

    /// Where the relay script was written: beside the direct build's socket,
    /// or into ~/.claude/luna by the App Store build.
    static func legacyRelayScripts(claudeDirectory: URL) -> [URL] {
        [supportDir.appendingPathComponent("luna-hook"),
         claudeDirectory.appendingPathComponent("luna/luna-hook")]
    }

    /// What removing luna-hook would do to a settings.json: the file as it is,
    /// as it would be, and the lines that change, for the user to see before
    /// saying yes. Nil when there is nothing to remove, or the file isn't JSON.
    struct LegacyHookRemoval: Equatable {
        let original: Data
        let cleaned: Data
        let events: [String]
        /// Only the lines that change, as `Diff.lines` marks them.
        var changes: [DiffLine] {
            Diff.lines(old: String(decoding: original, as: UTF8.self), new: String(decoding: cleaned, as: UTF8.self))
                .filter { $0.mark != .same }
        }
    }

    enum LegacyHookError: LocalizedError {
        /// settings.json changed between the diff shown and the click.
        case changedSinceShown
        /// The entries could not be cut out with the rest kept as written.
        case layoutNotKept

        var errorDescription: String? {
            switch self {
            case .changedSinceShown: "settings.json changed since it was shown. Nothing was written; look again."
            case .layoutNotKept: "Luna couldn't take its hooks out and keep the rest of settings.json as written. Nothing was written."
            }
        }
    }

    /// luna-hook cut out of `data` as text: the matchers that run it, an event
    /// left with none, and `hooks` left empty go, with their commas; every
    /// other byte stays (key order, spacing, `\/`). Checked against
    /// `removingLegacyHooks(from:)` before it is offered.
    static func legacyHookRemoval(of data: Data) throws -> LegacyHookRemoval? {
        guard let settings = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        let events = legacyHookEvents(in: settings)
        guard !events.isEmpty else { return nil }
        let bytes = [UInt8](data)
        guard case .object(let rootRange, let members) = try JSONSpans.parse(bytes),
              let hooksAt = members.firstIndex(where: { $0.key == "hooks" }),
              case .object(let hooksRange, let hookMembers) = members[hooksAt].value
        else { throw LegacyHookError.layoutNotKept }

        var cuts: [Range<Int>] = []
        var emptied = Set<Int>()
        for (e, member) in hookMembers.enumerated() {
            guard case .array(let arrayRange, let matchers) = member.value else { continue }
            let ours = Set(matchers.indices.filter { i in
                let matcher = (try? JSONSerialization.jsonObject(with: Data(bytes[matchers[i].range]))) as? [String: Any]
                return matcher.map(matcherIsOurs) ?? false
            })
            if !ours.isEmpty, ours.count == matchers.count { emptied.insert(e) }
            else { cuts += JSONSpans.cuts(container: arrayRange, items: matchers.map(\.range), removed: ours) }
        }
        if emptied.count == hookMembers.count {
            cuts += JSONSpans.cuts(container: rootRange, items: members.map(\.range), removed: [hooksAt])
        } else {
            cuts += JSONSpans.cuts(container: hooksRange, items: hookMembers.map(\.range), removed: emptied)
        }
        let cleaned = Data(JSONSpans.cutting(bytes, cuts))
        guard let reread = (try? JSONSerialization.jsonObject(with: cleaned)) as? [String: Any],
              NSDictionary(dictionary: reread).isEqual(to: removingLegacyHooks(from: settings))
        else { throw LegacyHookError.layoutNotKept }
        return LegacyHookRemoval(original: data, cleaned: cleaned, events: events)
    }

    /// What removing would change in `claudeDirectory`/settings.json, to show first.
    static func legacyHookRemoval(claudeDirectory: URL) throws -> LegacyHookRemoval? {
        guard let data = try? Data(contentsOf: claudeDirectory.appendingPathComponent("settings.json")) else { return nil }
        return try legacyHookRemoval(of: data)
    }

    /// Backs settings.json up, cuts luna-hook out of it, and deletes the
    /// scripts. Call only after the user saw `shown`'s diff and confirmed:
    /// a file changed since is not written.
    static func removeLegacyHooks(claudeDirectory: URL, shown: LegacyHookRemoval? = nil) throws {
        try removeLegacyHooks(claudeDirectory: claudeDirectory,
                              scripts: legacyRelayScripts(claudeDirectory: claudeDirectory), shown: shown)
    }

    static func removeLegacyHooks(claudeDirectory: URL, scripts: [URL], shown: LegacyHookRemoval? = nil) throws {
        let settingsURL = claudeDirectory.appendingPathComponent("settings.json")
        let data = try Data(contentsOf: settingsURL)
        if let shown, shown.original != data { throw LegacyHookError.changedSinceShown }
        guard (try? JSONSerialization.jsonObject(with: data)) is [String: Any] else { return }
        if let removal = try legacyHookRemoval(of: data) {
            try FileManager.default.copyItem(at: settingsURL, to: backupURL(for: settingsURL))
            try removal.cleaned.write(to: settingsURL, options: .atomic)
        }
        // Only once settings.json no longer runs it: a missing script would
        // make every hook event fail in the terminal.
        for script in scripts {
            try? FileManager.default.removeItem(at: script)
        }
    }

    static var claudeDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude")
    }
}

// MARK: - LogFile

/// A log written off the caller's thread: one formatter and one open file,
/// both owned by a serial queue, so a line costs its caller an enqueue. Most
/// lines come from the main actor in the middle of a hook event, where a
/// `DateFormatter` built and a file opened per line were paid on every tool use.
final class LogFile: @unchecked Sendable {
    /// Past this the log becomes `<name>.1`, replacing the one before, and
    /// starts again: two files at most, however long Luna runs.
    static let maxBytes = 2 << 20

    private let url: URL
    private let maxBytes: Int
    private let queue = DispatchQueue(label: "dev.higoralves.Luna.log", qos: .utility)

    // Everything below belongs to `queue`.
    private var handle: FileHandle?
    private var size = 0
    private let formatter: DateFormatter = {
        let formatter = DateFormatter()
        // Long-lived, so it follows the zone and locale as one built per line did.
        formatter.locale = .autoupdatingCurrent
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    init(url: URL, maxBytes: Int = LogFile.maxBytes) {
        self.url = url
        self.maxBytes = maxBytes
    }

    /// `date` is when it happened, not when the queue got to it.
    func write(_ message: String, at date: Date = Date()) {
        queue.async { self.append(message, at: date) }
    }

    /// Test hook: returns once every line written so far is in the file.
    func flush() { queue.sync {} }

    private func append(_ message: String, at date: Date) {
        guard let data = "\(formatter.string(from: date)) \(message)\n".data(using: .utf8) else { return }
        if !isOpen { openFile() }
        if size >= maxBytes {
            closeFile()
            // rename(2) replaces the last `.1` in the same step.
            if rename(url.path, url.path + ".1") != 0 { try? FileManager.default.removeItem(at: url) }
            openFile()
        }
        guard let handle else { return }
        do {
            try handle.write(contentsOf: data)
            size += data.count
        } catch {
            closeFile()
        }
    }

    /// Open, and on a file that still has its name: one deleted underneath
    /// would take every later line with it.
    private var isOpen: Bool {
        guard let handle else { return false }
        var info = stat()
        return fstat(handle.fileDescriptor, &info) == 0 && info.st_nlink > 0
    }

    private func openFile() {
        closeFile()
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        // O_APPEND: a line lands at the end whoever else wrote in between.
        let fd = Darwin.open(url.path, O_WRONLY | O_APPEND | O_CREAT, 0o644)
        guard fd >= 0 else { return }
        var info = stat()
        size = fstat(fd, &info) == 0 ? Int(info.st_size) : 0
        handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    private func closeFile() {
        try? handle?.close()
        handle = nil
        size = 0
    }
}

