import Foundation
import LunaCore
import BuddyEngine

/// What a transport says, read into the session (`AgentSessionStore` stays the
/// facade): the one place an `AgentEvent` changes a session. The streamed
/// reply gathers per beat and lands here too.
@MainActor
final class SessionEventReducer {
    private unowned let store: AgentSessionStore
    /// A compaction's marker and the count before it, until the next count says what it came to.
    var compactions: [UUID: (marker: UUID, before: Int?)] = [:]

    init(store: AgentSessionStore) { self.store = store }

    // The store's, as this reducer reads them.
    private var sessions: [AgentSession] {
        get { store.sessions }
        _modify { yield &store.sessions }
    }
    private var quiet: [UUID: StallWatch.Quiet] {
        get { store.quiet }
        _modify { yield &store.quiet }
    }
    private var stalls: StallTimers { store.stalls }
    private var streamer: SessionStreamer { store.streamer }
    private var sender: SessionSender { store.sender }
    private var viewing: UUID? { store.viewing }
    private var notches: [UUID: RunNotch] {
        get { store.notches }
        _modify { yield &store.notches }
    }
    private var tellNotch: ((RunNotch.Note) -> Void)? { store.tellNotch }
    private var reportedThisTurn: Set<UUID> {
        get { store.reportedThisTurn }
        _modify { yield &store.reportedThisTurn }
    }
    private var onKeySpend: ((AssistantProvider, Double) -> Void)? { store.onKeySpend }
    private var onSubscriptionLimit: ((AssistantProvider, Date?) -> Void)? { store.onSubscriptionLimit }
    private var onSubscriptionTurn: ((AssistantProvider) -> Void)? { store.onSubscriptionTurn }
    private func index(_ id: UUID) -> Int? { store.index(id) }
    private func statusChanged(_ session: AgentSession, from before: AgentStatus) { store.statusChanged(session, from: before) }
    private func followStall(_ id: UUID) { store.followStall(id) }
    private func holdInNotch(_ form: McpForm, for id: UUID) { store.holdInNotch(form, for: id) }
    private func releaseNotchForm(_ id: UUID) { store.releaseNotchForm(id) }
    private func tellAgent(_ title: String, for s: AgentSession) { store.tellAgent(title, for: s) }
    private func apply(_ names: SessionName.Names, to id: UUID) { store.apply(names, to: id) }
    private func keep(_ id: UUID) { store.keep(id) }
    private func readNames(_ id: UUID) { store.readNames(id) }
    private func mark(_ marker: ThreadMarker, at idx: Int) { store.mark(marker, at: idx) }
    private func report(_ report: ThreadReports.Report, to coordinator: UUID) { store.report(report, to: coordinator) }

    func apply(_ event: AgentEvent, to id: UUID) {
        // Any event puts quiet off (`StallWatch`): its time noted, never a timer per piece.
        stalls.noteEvent(id)
        if quiet[id] != nil { quiet[id] = nil }
        // A piece of the reply waits for the beat; anything else lands after
        // what was gathered, so the order on the wire is the order shown.
        if case .textDelta(let piece) = event {
            streamer.gather(piece, for: id) { [weak self] in self?.land($0) }
            return
        }
        land(id)
        guard let idx = index(id) else { return }
        let before = sessions[idx].status
        defer {
            if let i = index(id), sessions[i].status != before { statusChanged(sessions[i], from: before) }
            // A turn that ended and the next queued one began in one event changes no status.
            if !stalls.has(id) { followStall(id) }
        }
        sessions[idx].lastActivity = Date()
        // A limit whose time has passed has lifted.
        if sessions[idx].limited, let until = sessions[idx].limitedUntil, until <= Date() {
            sessions[idx].limited = false
            sessions[idx].limitedUntil = nil
        }
        switch event {
        case .started(let agentId):
            // Every turn's run says it again; the branch is looked up once per id.
            let known = sessions[idx].agentSessionId == agentId
            sessions[idx].agentSessionId = agentId
            if sessions[idx].status == .starting { sessions[idx].status = .idle }
            // The folder's branch for the header; a terminal session gets the same lookup from the hook.
            if !known { store.gitContext.lookup(sessionId: agentId, cwd: sessions[idx].cwd.path) }
            // Named before Codex had a thread: the name goes to it now.
            if !known, sessions[idx].kind == .codex, sessions[idx].renamed { tellAgent(sessions[idx].title, for: sessions[idx]) }
        case .models(let models):
            if !models.isEmpty { sessions[idx].models = models }
        case .commands(let commands):
            sessions[idx].commands = commands.sorted { $0.name < $1.name }
        case .catalog(let models, let commands):
            if !models.isEmpty { sessions[idx].models = models }
            store.modelCatalog.learn(models, for: sessions[idx].kind)
            if !commands.isEmpty { sessions[idx].commands = commands.sorted { $0.name < $1.name } }
        case .messageStarted:
            sessions[idx].streaming = false   // the next piece opens a bubble of its own
            // A turn Claude took itself: a background agent it waited on finished.
            if sessions[idx].status == .idle { sessions[idx].status = .working }
        case .form(let form):
            sessions[idx].pendingForm = form
            sessions[idx].status = .question
            holdInNotch(form, for: id)
        case .formClosed(let formId):
            if sessions[idx].pendingForm?.id == formId {
                releaseNotchForm(id)
                sessions[idx].pendingForm = nil
                if sessions[idx].status == .question { sessions[idx].status = .working }
            }
        case .subagent(let row):
            if let m = sessions[idx].messages.lastIndex(where: { $0.tool?.id == row.id }) {
                sessions[idx].messages[m].tool?.subagent = row
            }
        case .textDelta:
            break   // gathered above
        case .thinking(let thought):
            // Before the reply it led to: the next piece opens a bubble of its own.
            sessions[idx].messages.append(AgentMessage(role: .thought, text: thought))
            sessions[idx].streaming = false
        case .message(let text):
            if sessions[idx].streaming, let last = sessions[idx].messages.indices.last, sessions[idx].messages[last].role == .assistant {
                sessions[idx].messages[last].text = text
            } else {
                sessions[idx].messages.append(AgentMessage(role: .assistant, text: text))
            }
            sessions[idx].streaming = false
        case .toolStarted(var record):
            record.startedAt = record.startedAt ?? Date()
            sessions[idx].messages.append(AgentMessage(role: .tool, text: record.label, tool: record))
            sessions[idx].streaming = false
        case .toolUpdated(let record):
            if let m = sessions[idx].messages.lastIndex(where: { $0.tool?.id == record.id }),
               let shown = sessions[idx].messages[m].tool, !shown.finished {
                var row = record
                row.output = shown.output; row.isError = shown.isError; row.subagent = shown.subagent
                row.startedAt = shown.startedAt
                sessions[idx].messages[m].tool = row
                sessions[idx].messages[m].text = row.label
            }
        case .usage(let used, let window):
            if let (marker, before) = compactions.removeValue(forKey: id),
               let m = sessions[idx].messages.lastIndex(where: { $0.id == marker }) {
                sessions[idx].messages[m].text = ThreadMarker.compacted(before: before, after: used).words
            }
            sessions[idx].contextUsed = used
            if let window { sessions[idx].contextWindow = window }
        case .details(let d):
            sessions[idx].details = d
        case .context(let c):
            sessions[idx].breakdown = c
        case .named(let name):
            // Codex's name for its thread: a rename made there is taken, as a `/rename` is.
            apply(SessionName.Names(ai: nil, custom: name), to: id)
        case .plan(let steps):
            sessions[idx].plan = steps
        case .process(let p):
            sessions[idx].processes.removeAll { $0.id == p.id }
            sessions[idx].processes.append(p)
        case .processEnded(let pid, let status):
            if let p = sessions[idx].processes.firstIndex(where: { $0.id == pid }) {
                sessions[idx].processes[p].status = status
                sessions[idx].processes[p].endedAt = Date()
            }
        case .compacting:
            sessions[idx].compacting = true
        case .compacted:
            sessions[idx].compacting = false
            // What it came to is the next count's: the marker waits for it.
            let marker = AgentMessage(marker: .compacted(before: sessions[idx].contextUsed, after: nil))
            sessions[idx].messages.append(marker)
            sessions[idx].streaming = false
            compactions[id] = (marker.id, sessions[idx].contextUsed)
        case .promptRefused(let reason):
            mark(.refused(reason), at: idx)
        case .planLimit(let kind, let rejected, let resetsAt):
            // A key's rate limits are the API's, not the plan's.
            if sessions[idx].billing == .subscription { store.island.limitEvent(kind: kind, rejected: rejected, resetsAt: resetsAt) }
        case .accountLimits(let windows):
            // A key's limits are the API's, not the plan's.
            if sessions[idx].billing == .subscription { store.island.measuredCodexLimits(windows) }
        case .limited(let until):
            sessions[idx].limited = true
            sessions[idx].limitedUntil = until
            if sessions[idx].billing == .subscription, let p = AssistantProvider.of(sessions[idx].kind) { onSubscriptionLimit?(p, until) }
        case .toolFinished(let toolId, let output, let isError, let exitCode):
            if let m = sessions[idx].messages.lastIndex(where: { $0.tool?.id == toolId }) {
                sessions[idx].messages[m].tool?.output = output
                sessions[idx].messages[m].tool?.isError = isError
                sessions[idx].messages[m].tool?.exitCode = exitCode
                sessions[idx].messages[m].tool?.endedAt = Date()
                sessions[idx].messages[m].tool?.finished = true
                // The session opened a pull request itself: it is this session's own.
                if sessions[idx].linkedPullRequest == nil, let tool = sessions[idx].messages[m].tool, tool.kind == .command,
                   let url = SessionPullRequest.createdURL(command: tool.detail, output: output) {
                    sessions[idx].linkedPullRequest = url
                }
            }
        case .steer(let message, let delivered):
            guard let m = sessions[idx].messages.firstIndex(where: { $0.id == message }) else { break }
            if delivered {
                if let words = sender.toSpeak.removeValue(forKey: message) { sender.speak(words, in: id) }
                sessions[idx].messages[m].waiting = nil
                sessions[idx].waitingContext[message] = nil
            } else {
                // Not taken: first in line for the next turn, now if the session already rests.
                sessions[idx].messages[m].waiting = .queued
                sessions[idx].queue.insert(message, at: 0)
                if sessions[idx].status == .idle, !sessions[idx].queueHeld { sender.sendNextQueued(idx) }
            }
        case .turnEnded(let summary):
            sender.endNaming(id)
            defer { keep(id); readNames(id) }
            if sessions[idx].pendingForm != nil { releaseNotchForm(id) }
            sessions[idx].pendingForm = nil
            sessions[idx].streaming = false
            sessions[idx].compacting = false
            sessions[idx].status = .idle
            // The thread on screen has been read as it came.
            if viewing != id {
                sessions[idx].unread = true
                if sessions[idx].unseenFrom == nil {
                    sessions[idx].unseenFrom = sessions[idx].messages.last { $0.role == .user && $0.waiting == nil }?.id
                }
            }
            sessions[idx].lastTurn = summary
            sessions[idx].turnEndedAt = Date()
            // A thread's last reply is its report to its coordinator (Labs: Session tools).
            if let lead = sessions[idx].coordinator, store.flags.isOn(.sessionsPro) {
                let s = sessions[idx]
                if let report = ThreadReports.atTurnEnd(thread: id, name: s.title, messages: s.messages,
                                                        reportedThisTurn: reportedThisTurn.contains(id), at: Date()) {
                    self.report(report, to: lead)
                }
            }
            reportedThisTurn.remove(id)
            sessions[idx].retry = nil
            // A turn went through: whatever limit there was has lifted.
            sessions[idx].limited = false
            sessions[idx].limitedUntil = nil
            if let cost = summary.costUSD { sessions[idx].costUSD = cost }
            if let model = summary.model { sessions[idx].model = model }
            switch sessions[idx].billing {
            case .apiKey(let p):
                let s = sessions[idx]
                if let usd = HarnessSpendMeter.cost(summary, kind: s.kind, model: s.model ?? s.chosenModel) { onKeySpend?(p, usd) }
            case .subscription:
                if let p = AssistantProvider.of(sessions[idx].kind) { onSubscriptionTurn?(p) }
            }
            // Stopped by the user: the line waits for them.
            if !sessions[idx].queueHeld { sender.sendNextQueued(idx) }
        case .failed(let why):
            sender.endNaming(id)
            sessions[idx].status = .failed(why)
            sessions[idx].streaming = false
            sessions[idx].compacting = false
            // What was queued is offered again (Send now), not sent into whatever failed.
            sessions[idx].queueHeld = true
            sender.scheduleRetry(idx, why)
        case .exited:
            sender.endNaming(id)
            if case .failed = sessions[idx].status { break }
            sessions[idx].status = .ended
        }
        trim(idx)
        if sessions[idx].kind == .claudeCode, sessions[idx].sideOf == nil, let tellNotch {
            for note in notches[id, default: RunNotch()].notes(for: event, in: sessions[idx]) { tellNotch(note) }
        }
    }

    /// The gathered pieces reach the session: onto the reply being written,
    /// or as the start of one.
    func land(_ id: UUID) {
        guard let text = streamer.take(id), !text.isEmpty, let idx = index(id) else { return }
        sessions[idx].lastActivity = Date()
        if sessions[idx].streaming, let last = sessions[idx].messages.indices.last, sessions[idx].messages[last].role == .assistant {
            sessions[idx].messages[last].text += text
        } else {
            sessions[idx].messages.append(AgentMessage(role: .assistant, text: text))
            sessions[idx].streaming = true
        }
        trim(idx)
    }

    func trim(_ idx: Int) {
        let over = sessions[idx].messages.count - AgentSession.maxMessages
        if over > 0 { sessions[idx].messages.removeFirst(over) }
    }
}
