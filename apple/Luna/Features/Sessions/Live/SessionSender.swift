import Foundation
import LunaCore

/// The send path of the sessions (`AgentSessionStore` stays the facade): a message
/// sent, queued, steered or cancelled, the next queued turn, a failed turn's
/// quiet retries, and the tickets a message names until the agent takes it.
/// It keeps its own per-session state; the sessions themselves are the store's.
@MainActor
final class SessionSender {
    private unowned let store: AgentSessionStore
    /// A turn being handed to its agent: a message sent meanwhile waits for it.
    var handing: Set<UUID> = []
    /// What the last turn sent, words and context as they went, by session: a quiet retry sends it again.
    var lastSent: [UUID: String] = [:]
    /// Each session's next quiet retry, a one-shot sleep: Stop trying, a new message or closing cancels it.
    let retryTasks = KeyedTasks()

    init(store: AgentSessionStore) { self.store = store }

    // The store's, as this path reads them.
    private var sessions: [AgentSession] {
        get { store.sessions }
        _modify { yield &store.sessions }
    }
    private var transports: [UUID: AgentTransport] { store.transports }
    private var terminals: Set<UUID> { store.terminals }
    private func index(_ id: UUID) -> Int? { store.index(id) }
    private func agent(for id: UUID) async throws -> AgentTransport? { try await store.agent(for: id) }
    private func statusChanged(_ session: AgentSession, from before: AgentStatus) { store.statusChanged(session, from: before) }
    private func disarm(_ id: UUID) { store.disarm(id) }
    private func keep(_ id: UUID) { store.keep(id) }
    private func trim(_ idx: Int) { store.reducer.trim(idx) }

    /// Closing a session: nothing of its send path stays.
    func forget(_ id: UUID) {
        cancelRetry(id); lastSent[id] = nil
        handing.remove(id)
        spoken[id] = nil; turns[id] = nil
    }

    // MARK: - Talking

    /// At most this many messages wait for a turn, each at most this long.
    static let queueLimit = 16
    static let messageLimit = 128 << 10

    /// How many of the session's turns ended, since launch: the same number is the same turn.
    var turns: [UUID: Int] = [:]
    func turn(of id: UUID) -> Int { turns[id] ?? 0 }
    /// The ticket your own words named for the turn under way, in memory only: what `ticket_start_work` may bind
    /// with no card. It is the message's that the agent took, and it ends with that turn.
    var spoken: [UUID: Set<UUID>] = [:]
    /// What a message says of tickets until the agent takes it: the next turn's, or a steer not delivered yet.
    var toSpeak: [UUID: Words] = [:]
    struct Words { let naming: Set<UUID>; let binding: UUID? }
    /// A message of yours that binds a ticket was taken.
    var onBinds: @MainActor (_ session: UUID, _ ticket: UUID) -> Void = { _, _ in }
    func named(in id: UUID) -> Set<UUID> { spoken[id] ?? [] }
    /// The agent took it: your last words are these.
    func speak(_ words: Words?, in id: UUID) {
        spoken[id] = words.flatMap { $0.naming.isEmpty ? nil : $0.naming }
        if let ticket = words?.binding { onBinds(id, ticket) }
    }
    func endNaming(_ id: UUID) {
        turns[id, default: 0] += 1
        spoken[id] = nil
    }

    struct QueueFull: LocalizedError {
        var errorDescription: String? { "Too many messages are waiting. Send this one when the turn ends." }
    }

    /// `steer`: while the agent works, into this turn now (⌘↩); otherwise it
    /// waits for the next turn (↩), PandaCode's keys.
    /// `context` goes to the agent after the words (what `#N` and the mentions are); the thread
    /// shows the words, and the `mentions` they named as cards.
    /// `yours` false: Luna's own message (a thread's report, a coordinator's `thread_send`), which
    /// leaves a retry or an armed send as it was. `naming`: the tickets your own words name, from a
    /// composer only; any other message of yours names none (`named(in:)`). `binding`: the one it binds. Both
    /// as the agent takes the message, never before.
    func send(_ text: String, to id: UUID, steer: Bool = true, context: String = "", mentions: [SessionMention] = [],
              images: [URL] = [], yours: Bool = true, naming: Set<UUID> = [], binding: UUID? = nil) async throws {
        // Its terminal view is open: one writer to the conversation at a time.
        guard !terminals.contains(id) else { throw AgentSessionStore.TerminalOpen() }
        guard index(id) != nil, let transport = try await agent(for: id), let idx = index(id) else { return }
        if yours {
            // You spoke: whatever was going to be tried again is yours to decide now.
            cancelRetry(id)
            // And a send armed for later is no longer wanted.
            if sessions[idx].armed != nil { disarm(id) }
        }
        // A fork's first message brings the conversation it came from.
        let handoff = sessions[idx].handoff ?? ""
        let context = handoff + context
        // Busy, or a turn still being handed over: the message joins the turn
        // under way, or waits for the next.
        if sessions[idx].isBusy || handing.contains(id) {
            let waiting = sessions[idx].messages.filter { $0.waiting != nil }.count
            guard waiting < Self.queueLimit, text.utf8.count <= Self.messageLimit else { throw QueueFull() }
            let message = UUID()
            // A turn under way takes the images' paths; a queued message, too, when its turn comes.
            let context = context + SessionImages.footer(images)
            let steered = steer && !handing.contains(id) ? await transport.steer(outgoing(text, idx) + context, id: message) : false
            guard let i = index(id) else { return }
            if !handoff.isEmpty { sessions[i].handoff = nil }
            sessions[i].messages.append(AgentMessage(role: .user, text: text, waiting: steered ? .steering : .queued, mentions: mentions, id: message))
            sessions[i].messages[sessions[i].messages.count - 1].images = images
            // What `#N` are rides with it, should the agent hand it back for the next turn.
            if !context.isEmpty { sessions[i].waitingContext[message] = context }
            if !steered { sessions[i].queue.append(message) }
            // Your last words are these, whatever the ones before named; they name once the agent takes them.
            if yours {
                spoken[id] = nil
                if !naming.isEmpty || binding != nil { toSpeak[message] = Words(naming: naming, binding: binding) }
            }
            sessions[i].lastActivity = Date()
            trim(i)
            return
        }
        handing.insert(id)
        defer { handing.remove(id) }
        // Where the files stand before this turn: Rewind puts them back (Labs: Session tools).
        let checkpoint = store.flags.isOn(.sessionsPro) ? await SessionCheckpoints.snapshot(sessions[idx].cwd) : nil
        if images.isEmpty { try await transport.send(outgoing(text, idx) + context) }
        else { try await transport.send(outgoing(text, idx) + context, images: images) }
        lastSent[id] = images.isEmpty ? outgoing(text, idx) + context : nil
        // Closed while it was sent: nothing to show it in.
        guard let idx = index(id) else { return }
        if yours { speak(Words(naming: naming, binding: binding), in: id) }
        if !handoff.isEmpty { sessions[idx].handoff = nil }
        if sessions[idx].messages.isEmpty, let first = text.split(whereSeparator: \.isNewline).first {
            let auto = String(first.prefix(60))
            if sessions[idx].autoTitle == nil { sessions[idx].autoTitle = auto }
            if !sessions[idx].renamed { sessions[idx].title = sessions[idx].autoTitle ?? auto }
        }
        sessions[idx].messages.append(AgentMessage(role: .user, text: text, mentions: mentions))
        sessions[idx].messages[sessions[idx].messages.count - 1].checkpoint = checkpoint
        sessions[idx].messages[sessions[idx].messages.count - 1].images = images
        let before = sessions[idx].status
        sessions[idx].status = .working
        // The user spoke: the line behind a stop or a failure moves again.
        sessions[idx].queueHeld = false
        if before != .working { statusChanged(sessions[idx], from: before) }
        sessions[idx].streaming = false
        sessions[idx].lastActivity = Date()
        trim(idx)
        keep(id)
    }

    /// A message waiting for the next turn, sent into the turn under way
    /// instead (the thread's Steer now). It is taken out of the line first, so
    /// a turn ending meanwhile cannot send it twice; an agent that will not
    /// take it puts it back where it was, and out at once if the session rested.
    @discardableResult
    func steerNow(_ message: UUID, in id: UUID) async -> Bool {
        guard let idx = index(id), sessions[idx].isBusy,
              let place = sessions[idx].queue.firstIndex(of: message), let transport = transports[id],
              let m = sessions[idx].messages.firstIndex(where: { $0.id == message }) else { return false }
        let out = outgoing(sessions[idx].messages[m].text, idx) + (sessions[idx].waitingContext[message] ?? "")
        sessions[idx].queue.remove(at: place)
        sessions[idx].messages[m].waiting = .steering
        let steered = await transport.steer(out, id: message)
        guard let i = index(id), let n = sessions[i].messages.firstIndex(where: { $0.id == message }) else { return steered }
        if !steered {
            sessions[i].messages[n].waiting = .queued
            sessions[i].queue.insert(message, at: min(place, sessions[i].queue.count))
            if sessions[i].status == .idle, !sessions[i].queueHeld { sendNextQueued(i) }
        }
        return steered
    }

    /// A message queued for the next turn taken back before it goes (the
    /// notch's Cancel): out of the line and the thread. One already joining
    /// the turn, or sent, is the agent's and stays.
    @discardableResult
    func cancelQueued(_ message: UUID, in id: UUID) -> Bool {
        guard let idx = index(id), let place = sessions[idx].queue.firstIndex(of: message) else { return false }
        // Words taken back name nothing.
        toSpeak[message] = nil
        sessions[idx].queue.remove(at: place)
        sessions[idx].messages.removeAll { $0.id == message && $0.waiting == .queued }
        sessions[idx].waitingContext[message] = nil
        return true
    }

    /// A follow-up moved in the queue (`QueueEdit`): the thread shows the new order.
    func moveQueued(_ message: UUID, by offset: Int, in id: UUID) {
        guard let idx = index(id), sessions[idx].queue.contains(message) else { return }
        sessions[idx].queue = QueueEdit.moved(sessions[idx].queue, message, by: offset)
        sessions[idx].messages = QueueEdit.reordered(sessions[idx].messages, queue: sessions[idx].queue)
    }

    /// A follow-up's words changed before it runs; empty words take it out.
    func editQueued(_ message: UUID, text: String, in id: UUID) {
        toSpeak[message] = nil
        guard let idx = index(id), sessions[idx].queue.contains(message),
              let m = sessions[idx].messages.firstIndex(where: { $0.id == message && $0.waiting == .queued }) else { return }
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { _ = cancelQueued(message, in: id); return }
        sessions[idx].messages[m].text = words
        sessions[idx].messages[m].mentions = SessionMentions.kept(sessions[idx].messages[m].mentions, in: words)
    }

    /// A follow-up and the next one become one message: words, mentions and context together.
    func mergeQueued(_ message: UUID, in id: UUID) {
        guard let idx = index(id), let other = QueueEdit.next(sessions[idx].queue, after: message),
              let m = sessions[idx].messages.firstIndex(where: { $0.id == message }),
              let o = sessions[idx].messages.firstIndex(where: { $0.id == other }) else { return }
        sessions[idx].messages[m].text = QueueEdit.merged(sessions[idx].messages[m].text, sessions[idx].messages[o].text)
        sessions[idx].messages[m].mentions += sessions[idx].messages[o].mentions.filter { !sessions[idx].messages[m].mentions.contains($0) }
        let context = (sessions[idx].waitingContext[message] ?? "") + (sessions[idx].waitingContext[other] ?? "")
        sessions[idx].waitingContext[message] = context.isEmpty ? nil : context
        _ = cancelQueued(other, in: id)
    }

    /// Send now: the line held after a stop or a failure moves again, its
    /// oldest message first.
    func resumeQueue(_ id: UUID) {
        guard let idx = index(id) else { return }
        sessions[idx].queueHeld = false
        let before = sessions[idx].status
        guard !sessions[idx].isBusy, !handing.contains(id) else { return }
        sendNextQueued(idx)
        if sessions[idx].status != before { statusChanged(sessions[idx], from: before) }
    }

    /// What goes to the agent: the user's words, and the token saver's
    /// guidance when it is due. The thread shows the words alone.
    func outgoing(_ text: String, _ idx: Int) -> String {
        text + sessions[idx].saver.context()
    }


    /// The turn ended cleanly: the oldest waiting message is the next turn,
    /// with the context it was sent with. One the agent will not take goes
    /// back to the head of the line, and the session says why.
    func sendNextQueued(_ idx: Int) {
        let id = sessions[idx].id
        guard !sessions[idx].queue.isEmpty, let transport = transports[id] else { return }
        let message = sessions[idx].queue.removeFirst()
        spoken[id] = nil
        guard let m = sessions[idx].messages.firstIndex(where: { $0.id == message }) else { return }
        let text = sessions[idx].messages[m].text
        let context = sessions[idx].waitingContext.removeValue(forKey: message) ?? ""
        sessions[idx].messages[m].waiting = nil
        sessions[idx].status = .working
        sessions[idx].unread = false
        sessions[idx].queueHeld = false
        transport.expectTurn()
        let out = outgoing(text, idx) + context
        lastSent[id] = out
        let cwd = sessions[idx].cwd
        let checkpoints = store.flags.isOn(.sessionsPro)
        Task { [weak self] in
            // A queued message starting its turn: where the files stand first.
            if checkpoints, let tree = await SessionCheckpoints.snapshot(cwd), let self, let i = self.index(id),
               let n = self.sessions[i].messages.firstIndex(where: { $0.id == message }) {
                self.sessions[i].messages[n].checkpoint = tree
            }
            do {
                try await transport.send(out)
                // Taken now, not as it left the line.
                if let words = self?.toSpeak.removeValue(forKey: message) { self?.speak(words, in: id) }
            } catch { self?.queuedSendFailed(message, context: context, in: id, why: error.localizedDescription) }
        }
    }

    // MARK: - Quiet retries (Labs: Session tools, `RunFailure`)

    /// An overloaded API or a dropped connection, on a turn that had done nothing yet: tried
    /// again after the next delay, five times at most. Never in the test host.
    func scheduleRetry(_ idx: Int, _ why: String) {
        let id = sessions[idx].id
        guard store.flags.isOn(.sessionsPro), !HookServer.isTestHost, lastSent[id] != nil,
              RunFailure.retries(RunFailure.kind(why)), RunFailure.canRetry(sessions[idx].messages) else { return }
        let attempt = (sessions[idx].retry?.attempt ?? 0) + 1
        guard let delay = RunFailure.delay(attempt: attempt) else {
            sessions[idx].retry = RunRetry(attempt: attempt - 1, at: nil)
            return
        }
        sessions[idx].retry = RunRetry(attempt: attempt, at: Date().addingTimeInterval(delay))
        retryTasks.start(id) { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            await self?.retryNow(id)
        }
    }

    /// Try now, or the retry's time came: the turn that failed is sent again, as it went.
    func retryNow(_ id: UUID) async {
        retryTasks.cancel(id)
        guard let idx = index(id), case .failed = sessions[idx].status, !handing.contains(id),
              RunFailure.canRetry(sessions[idx].messages), let out = lastSent[id] else { return }
        sessions[idx].retry?.at = nil
        handing.insert(id)
        defer { handing.remove(id) }
        guard let transport = try? await agent(for: id) else { return }
        do { try await transport.send(out) } catch {
            if let i = index(id) { sessions[i].status = .failed(error.localizedDescription) }
            return
        }
        guard let i = index(id) else { return }
        let before = sessions[i].status
        sessions[i].status = .working
        sessions[i].queueHeld = false
        sessions[i].streaming = false
        sessions[i].lastActivity = Date()
        statusChanged(sessions[i], from: before)
    }

    /// Stop trying: the card stays, with Try now.
    func stopTrying(_ id: UUID) {
        retryTasks.cancel(id)
        if let idx = index(id) { sessions[idx].retry?.at = nil }
    }

    func cancelRetry(_ id: UUID) {
        retryTasks.cancel(id)
        if let idx = index(id) { sessions[idx].retry = nil }
    }

    func queuedSendFailed(_ message: UUID, context: String, in id: UUID, why: String) {
        guard let idx = index(id) else { return }
        spoken[id] = nil
        let before = sessions[idx].status
        if let m = sessions[idx].messages.firstIndex(where: { $0.id == message }) {
            sessions[idx].messages[m].waiting = .queued
            sessions[idx].queue.insert(message, at: 0)
            if !context.isEmpty { sessions[idx].waitingContext[message] = context }
        }
        sessions[idx].status = .failed(why)
        sessions[idx].streaming = false
        sessions[idx].queueHeld = true
        if before != sessions[idx].status { statusChanged(sessions[idx], from: before) }
    }
}
