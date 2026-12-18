#if !APPSTORE
import AppKit
import Foundation
import LunaMachine
import Observation

// MARK: - MachineConnection
// Luna's one connection to the Luna machine, shared by its domains
// (`MachineDomains`). While any domain is on and the Mac
// awake: /health, then GET /tasks (5 s at most) for where to resume, then one /events stream
// from there (`StreamCursor`), and once it says `ready` each domain reads
// (nothing falls between the reads and the stream: what changed meanwhile
// waits for them). A dropped stream comes back after 1, 2, 4… 60 s, and 45 s
// without a word (the machine pings every 15) counts as dropped. A domain
// whose reads fail is tried again, at the same waits, on the stream that is
// open; the stream and the other domains go on.
// Off, asleep or in the test host: nothing runs and nothing is sent.

@MainActor
@Observable
final class MachineConnection {
    static let shared = MachineConnection(
        client: MachineClient(tokens: MachineTokens.live),
        host: .live, endpoint: MachineEndpointSetting.live)

    enum Status: Equatable, Sendable {
        /// No machine is set up (it has no token here), the Mac sleeps, or this is the test host.
        case off
        case connecting
        case live
        /// The machine is down or refused: in its words. Luna tries again by itself.
        case down(String)
    }

    /// The stream's: live once it is ready. A domain's own is what it is told (`statusChanged`).
    private(set) var status: Status = .off {
        didSet {
            switch status {
            case .down, .off: health = nil
            case .live, .connecting: break
            }
            // What came back is kept while Luna tries again, so a screen can say why; live or off, there is nothing to say.
            if status == .live || status == .off { problem = nil }
            for slot in slots { tell(slot) }
        }
    }
    /// What the last try came back with, kept from the failure until the connection is live or off again
    /// (`HarnessUnavailable`: the page a screen of the Harness's becomes).
    private(set) var problem: HarnessUnavailable.Problem?
    /// Where the machine is: "127.0.0.1:4318".
    private(set) var address: String
    /// The folder the machine sees, from /health.
    private(set) var reposDir: String?
    /// What it last said of itself while it is connected: its problems, its version.
    private(set) var health: MachineHealth?
    /// Whether a machine is set up here: a token for its address (Settings → Integrations → Machine), or an address
    /// that can't be used. What "Connect a Harness" keys on. The test host acts as if one were set up, so its screens draw the
    /// machine's; a test sets it to see none.
    var isSetUp: Bool
    /// Whether something is there, by the last try: a refusal is a machine running.
    private(set) var reach: MachineClient.Reach = .unknown

    /// Every area the machine serves.
    @ObservationIgnored let domains: MachineDomains
    var github: MachineGitHubDomain { domains.github }
    @ObservationIgnored let link: MachineLink
    var client: MachineClient { link.client }

    /// A domain on the stream.
    @MainActor private final class Slot {
        let domain: any MachineDomain
        /// Its reads on the stream that is open, or a ping's.
        var work: Task<Void, Never>?
        /// Reading: what the stream says waits here until it is done.
        var isReading = false
        var waiting: [StreamMessage] = []
        /// Its reads on this stream landed, or why they didn't.
        var isRead = false
        var problem: String?

        init(_ domain: any MachineDomain) { self.domain = domain }

        func stop(keepingWaiting: Bool = false) {
            work?.cancel()
            work = nil
            isReading = false
            if !keepingWaiting { waiting = [] }
            isRead = false
            problem = nil
        }
    }

    @ObservationIgnored private var slots: [Slot] = []
    @ObservationIgnored private let endpoint: @MainActor () -> Result<MachineEndpoint, MachineEndpoint.Problem>
    @ObservationIgnored private let quietLimit: TimeInterval
    @ObservationIgnored private let listLimit: Duration
    /// Where the Mac's sleep and wake are posted.
    @ObservationIgnored private let workspace: NotificationCenter
    @ObservationIgnored private let pause: @Sendable (TimeInterval) async throws -> Void
    @ObservationIgnored private let now: () -> Date
    /// How the quiet watchdog waits between two looks; a test steps it.
    @ObservationIgnored private let watch: @Sendable (TimeInterval) async throws -> Void
    /// When the health was last read, and the token the stream was opened with.
    @ObservationIgnored private var healthAt = Date.distantPast
    @ObservationIgnored private var fingerprint: Int?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var cursor = StreamCursor()
    /// The stream that is open and ready, and how to end it; nil between streams.
    @ObservationIgnored private var open: Open?
    @ObservationIgnored private var asleep = false
    @ObservationIgnored private var started = false

    @MainActor private final class Open {
        /// When the stream last said anything, for the watchdog.
        var lastWord: Date
        var isReady = false
        /// The tasks as listed before it, for the first read of the domains that hear it whole.
        var listed: MachineClient.TaskList?
        var hearing: Set<ObjectIdentifier> = []
        /// A domain's reads landed: the next wait starts over.
        var onRead: () -> Void = {}
        init(at lastWord: Date) { self.lastWord = lastWord }
    }

    /// `running` says which domains read: all of them (nil), or the ones a test is about.
    init(client: MachineClient = MachineClient(), isTestHost: Bool = HookServer.isTestHost, host: MachineHost = .live,
         running: ((MachineDomains) -> [any MachineDomain])? = nil,
         endpoint: @escaping @MainActor () -> Result<MachineEndpoint, MachineEndpoint.Problem> = { .success(.default) },
         quietLimit: TimeInterval = MachineConnection.quietLimit,
         listLimit: Duration = MachineConnection.listLimit,
         workspace: NotificationCenter = NSWorkspace.shared.notificationCenter,
         now: @escaping () -> Date = { Date() },
         pause: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) },
         watch: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }) {
        let link = MachineLink(client: client.at(endpoint()), isTestHost: isTestHost)
        self.link = link
        address = link.client.label
        self.endpoint = endpoint
        self.quietLimit = quietLimit
        self.listLimit = listLimit
        self.workspace = workspace
        self.now = now
        self.pause = pause
        self.watch = watch
        isSetUp = isTestHost
        domains = MachineDomains(link: link, host: host)
        slots = (running?(domains) ?? domains.all).map(Slot.init)
        link.onRetry = { [weak self] in self?.retry($0) ?? false }
    }

    /// Another area the machine serves; it reads on the stream if one is open.
    func register(_ domain: any MachineDomain) {
        slots.append(Slot(domain))
        guard started else { return }
        configurationChanged()
    }

    /// At launch: follows the flags and the Mac's sleep from here on.
    func start() {
        guard !started, !link.isTestHost else { return }
        started = true
        workspace.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.asleep = true; self?.configurationChanged() }
        }
        workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.asleep = false; self?.configurationChanged() }
        }
        configurationChanged()
    }

    func configurationChanged() {
        for slot in slots { slot.domain.configurationChanged() }
        // A machine is set up once there is a token for its address (Settings → Integrations → Machine), or an address that
        // can't be used: that is said, not hidden.
        var setUp = link.client.tokenFingerprint != nil
        if case .failure = link.client.endpoint { setUp = true }
        isSetUp = setUp
        let shouldRun = !link.isTestHost && isSetUp && !asleep
        if !shouldRun {
            // Hearing may send (a named task, a ticket's PR): what waited waits for the wake.
            disconnect(.keep)
            status = .off
            reach = .unknown
        } else if loop == nil {
            for slot in slots { handOn(slot) }
            connect()
        }
        for slot in slots {
            if !setUp && !asleep {
                // Off is as if never set up: what the machine read leaves with it.
                // Asleep keeps it: the lists come back as they were and the stream reads again on wake.
                slot.stop()
                open?.hearing.remove(ObjectIdentifier(slot.domain))
                slot.domain.forget()
            } else if let open, open.isReady, slot.work == nil {
                begin(slot, on: open)
            }
            tell(slot)
        }
    }

    /// The address kept for the machine may be another: everything read from the one before goes.
    func endpointChanged() {
        let now = endpoint()
        guard now != link.client.endpoint else { return }
        disconnect(.drop)
        cursor.forget()
        reposDir = nil
        health = nil
        reach = .unknown
        link.client = link.client.at(now)
        address = link.client.label
        for slot in slots { slot.domain.forget() }
        configurationChanged()
    }

    /// Connects again now, with the token as it is: one was pasted or removed, or the machine was started.
    /// A stream that is open on that token is left as it is.
    func reconnect() {
        // A token pasted for the first time sets the machine up; one taken away puts it away.
        if started { configurationChanged() }
        guard loop != nil else { return }
        if let open, open.isReady, client.tokenFingerprint == fingerprint { return }
        disconnect(.handOn)
        connect()
    }

    private func connect() {
        loop = Task { [weak self] in await self?.run() }
    }

    /// What becomes of what waits for a domain's read when its stream ends. It was said once, and no
    /// replay says it again: heard now, or at the wake; another machine's is dropped.
    private enum Waiting { case handOn, keep, drop }

    /// Ends the loop and its stream.
    private func disconnect(_ waiting: Waiting) {
        loop?.cancel()
        loop = nil
        open = nil
        link.epoch += 1
        endReads(waiting)
    }

    private func endReads(_ waiting: Waiting) {
        for slot in slots {
            slot.stop(keepingWaiting: waiting != .drop)
            if waiting == .handOn { handOn(slot) }
        }
    }

    /// What waited is heard, in order; a domain that is off hears nothing.
    private func handOn(_ slot: Slot) {
        let waiting = slot.waiting
        slot.waiting = []
        for message in waiting { slot.domain.heard(message) }
    }

    /// What a domain is told: the stream's status until it is live, then whether its reads landed.
    private func tell(_ slot: Slot) {
        let now: Status = if status != .live || slot.isRead { status }
            else if let problem = slot.problem { .down(problem) }
            else { .connecting }
        slot.domain.statusChanged(now)
    }

    private func retry(_ domain: any MachineDomain) -> Bool {
        guard loop != nil, let slot = slots.first(where: { $0.domain === domain }) else { return false }
        if let open, open.isReady {
            begin(slot, on: open)
        } else {
            disconnect(.handOn)
            connect()
        }
        return true
    }

    // MARK: The loop

    private func run() async {
        var attempt = 0
        while !Task.isCancelled {
            status = .connecting
            var answered = false
            do {
                fingerprint = client.tokenFingerprint
                let health = try await client.health()
                try Task.checkCancellation()
                heard(health)
                // Another instance is another database: nothing heard from the one before counts.
                cursor.connecting(to: health.instanceId)
                answered = true
                try await listen { attempt = 0 }
            } catch is CancellationError {
                return
            } catch let error as MachineError {
                // A request cut short by the flag going off is no machine being down.
                if Task.isCancelled { return }
                switch error {
                case .api, .unauthorized, .undecodable: reach = .answers
                // A stream that ended says nothing of whether it is still there.
                case .unreachable: reach = answered ? .unknown : .silent
                case .noAnswer, .noToken, .noRemoteToken, .badEndpoint, .unsendable: reach = .unknown
                }
                problem = HarnessUnavailable.Problem(error)
                status = .down(error.message)
            } catch {
                if Task.isCancelled { return }
                let error = MachineError.unreachable(String(describing: error), at: client.label)
                problem = HarnessUnavailable.Problem(error)
                status = .down(error.message)
            }
            if Task.isCancelled { return }
            let wait = Self.backoff(attempt: attempt)
            attempt += 1
            try? await pause(wait)
        }
    }

    /// One stream until it ends, fails or goes quiet for `quietLimit`; any of
    /// those throws, so the loop waits and connects again.
    private func listen(onRead: @escaping @MainActor () -> Void) async throws {
        // Where to resume, whichever domains are on. A list that can't be read soon holds nothing up: from now.
        for slot in slots { slot.domain.streamOpening() }
        let hearing = slots.map { ObjectIdentifier($0.domain) }
        let listed = try? await client.tasks(within: listLimit)
        try Task.checkCancellation()
        let since = cursor.since(newest: listed?.newest)
        let stream = try await client.events(since: since)
        try Task.checkCancellation()
        cursor.opened(since: since)
        let here = Open(at: now())
        here.onRead = onRead
        if since != nil {
            here.listed = listed
            // On from before the list to here, and so for every message after it.
            here.hearing = Set(hearing).intersection(slots.map { ObjectIdentifier($0.domain) })
        }
        open = here
        // Whatever ends this stream ends the reads on it; a newer stream's are its own.
        defer {
            if open === here {
                open = nil
                endReads(.handOn)
            }
        }
        let reader = Task { @MainActor [weak self, now] in
            for try await message in stream {
                here.lastWord = now()
                guard let self else { return }
                try Task.checkCancellation()
                switch message {
                case .ready: self.ready(here)
                case .ping: self.pinged()
                default: self.heard(message)
                }
            }
        }
        let limit = quietLimit
        let watchdog = Task { @MainActor [watch, now] in
            while !Task.isCancelled {
                try? await watch(limit / 3)
                if now().timeIntervalSince(here.lastWord) > limit { reader.cancel(); return }
            }
        }
        defer { watchdog.cancel() }
        try await withTaskCancellationHandler {
            do { try await reader.value }
            catch is CancellationError where !Task.isCancelled {
                // The watchdog's: a quiet stream is a dropped one, not the loop's end.
            }
        } onCancel: {
            reader.cancel()
        }
        try Task.checkCancellation()
        throw MachineError.unreachable("the event stream ended", at: client.label)
    }

    private func ready(_ open: Open) {
        open.isReady = true
        status = .live
        for slot in slots {
            begin(slot, on: open, listed: open.hearing.contains(ObjectIdentifier(slot.domain)) ? open.listed : nil)
        }
        // Theirs now: a long stream holds no list of its own.
        open.listed = nil
    }

    /// A domain's reads on this stream, tried again until they land.
    private func begin(_ slot: Slot, on open: Open, listed: MachineClient.TaskList? = nil) {
        // Reads begun again keep what waits for them.
        slot.stop(keepingWaiting: true)
        slot.isReading = true
        tell(slot)
        slot.work = Task { [weak self, pause] in
            var attempt = 0
            while !Task.isCancelled {
                guard let self else { return }
                if await self.reads(slot, on: open, listed: attempt == 0 ? listed : nil) { return }
                try? await pause(Self.backoff(attempt: attempt))
                attempt += 1
            }
        }
    }

    /// One try; answers whether there is nothing more to try.
    private func reads(_ slot: Slot, on open: Open, listed: MachineClient.TaskList?) async -> Bool {
        slot.isReading = true
        if slot.problem != nil {
            slot.problem = nil
            tell(slot)
        }
        do {
            try await slot.domain.readAfterReady(listed)
            try Task.checkCancellation()
            slot.isRead = true
            open.onRead()
        } catch {
            if Task.isCancelled { return true }
            slot.problem = (error as? MachineError)?.message ?? MachineError.unreachable(String(describing: error), at: client.label).message
        }
        caughtUp(slot)
        tell(slot)
        return slot.isRead
    }

    /// The reading is over: what the stream said meanwhile is heard now.
    private func caughtUp(_ slot: Slot) {
        slot.isReading = false
        handOn(slot)
    }

    private func heard(_ health: MachineHealth) {
        self.health = health
        healthAt = now()
        reposDir = health.reposDir
        reach = .answers
    }

    /// What the machine says of itself, read again once two minutes old; one that can't be read keeps it.
    private func readHealth() {
        guard now().timeIntervalSince(healthAt) >= Self.rereadHealth else { return }
        healthAt = now()
        let asked = link.epoch
        Task { [weak self, client] in
            guard let health = try? await client.health(), let self, asked == self.link.epoch, self.status == .live else { return }
            self.heard(health)
        }
    }

    private func pinged() {
        readHealth()
        for slot in slots where slot.isRead && !slot.isReading {
            slot.isReading = true
            slot.work = Task { [weak self] in
                await slot.domain.pinged()
                if !Task.isCancelled { self?.caughtUp(slot) }
            }
        }
    }

    func heard(_ message: StreamMessage) {
        cursor.heard(message)
        for slot in slots {
            if slot.isReading { slot.waiting.append(message) } else { slot.domain.heard(message) }
        }
    }

    /// The machine pings every 15 s; three missed is a dropped stream.
    nonisolated static let quietLimit: TimeInterval = 45

    nonisolated static let rereadHealth: TimeInterval = 120
    /// How long the list before the stream may hold it up.
    nonisolated static let listLimit: Duration = .seconds(5)

    /// 1, 2, 4, 8… 60 s between tries.
    nonisolated static func backoff(attempt: Int) -> TimeInterval {
        min(60, pow(2, Double(min(attempt, 6))))
    }
}
extension HarnessUnavailable.Problem {
    /// A failure as the page words it: what kind, in the Harness's own sentence.
    init(_ error: MachineError) {
        switch error {
        case .unreachable: self = .unreachable(error.message)
        case .unauthorized: self = .tokenRefused(error.message)
        case .noToken, .noRemoteToken: self = .noToken(error.message)
        case .badEndpoint, .unsendable: self = .badAddress(error.message)
        case .noAnswer, .api, .undecodable: self = .other(error.message)
        }
    }
}
#endif
