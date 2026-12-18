import Foundation

/// The scheduling, credential gate, transport and error funnel that all seven
/// integration pollers used to each carry a copy of.
///
/// An `actor`, so the timer state is protected by the language rather than by
/// `@unchecked Sendable` and a hope. The fetch is injected, so a whole poll cycle
/// runs in a test without touching the network — the pollers sat at 7-10%
/// coverage and were untestable before this existed.
actor IntegrationDriver<S: IntegrationSource> {

    private let fetch: IntegrationFetch
    /// How the rest between two polls is waited; a test steps it.
    private let sleep: @Sendable (TimeInterval) async -> Void
    private var task: Task<Void, Never>?
    /// The rest between two polls, kept so it can be cut short.
    private var nap: Task<Void, Never>?
    /// True while resting because the source has no credential.
    private var waitingForCredential = false
    /// Set by `configurationChanged()` and cleared as each poll begins, so a
    /// change that lands while the credential is being looked for is not lost.
    private var lookAgain = false

    init(fetch: IntegrationFetch? = nil, sleep: (@Sendable (TimeInterval) async -> Void)? = nil) {
        self.fetch = fetch ?? .live
        self.sleep = sleep ?? { seconds in _ = try? await Task.sleep(for: .seconds(seconds), tolerance: .seconds(Self.tolerance(for: seconds))) }
    }

    /// Convenience for tests: drive the source from a canned response.
    init(respond: @escaping @Sendable (URLRequest) async throws -> (Data, Int), sleep: (@Sendable (TimeInterval) async -> Void)? = nil) {
        self.init(fetch: IntegrationFetch(perform: respond), sleep: sleep)
    }

    /// Starts the repeating poll loop. Idempotent.
    func start() {
        guard task == nil else { return }
        // Read the schedule out here so the Task body captures a Double
        // rather than S.Type.
        let delay = S.startDelay
        task = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            while !Task.isCancelled {
                // The rest is awaited out here, so the loop does not hold the
                // driver while it sleeps.
                guard let nap = await self?.pollThenRest() else { return }
                await nap.value
            }
        }
    }

    /// Test hook: whether the poll loop was started.
    var isRunning: Bool { task != nil }

    func stop() {
        task?.cancel()
        task = nil
        nap?.cancel()
        nap = nil
    }

    /// A credential was saved or removed. A source resting for want of one
    /// looks again now instead of at its next slow recheck; a source that has
    /// one keeps its schedule, and reads the credential afresh at its next poll.
    func configurationChanged() {
        lookAgain = true
        if waitingForCredential { nap?.cancel() }
    }

    /// One poll, then the rest that follows it, started but not awaited.
    private func pollThenRest() async -> Task<Void, Never> {
        lookAgain = false
        let configured = await pollNow()
        let seconds = !configured && lookAgain ? 0 : Self.rest(configured: configured)
        let nap = Task { [sleep] in await sleep(seconds) }
        self.nap = nap
        waitingForCredential = !configured
        return nap
    }

    /// Seconds between two polls. A source with no credential used to be woken
    /// every `interval` only to find, again, that it had none; it is asked at
    /// this slow cadence instead, and at once when `configurationChanged()` says
    /// so. The recheck stays because a credential can appear without Luna being told.
    static func rest(configured: Bool) -> TimeInterval {
        configured ? S.interval : max(S.interval, 300)
    }

    /// How late a rest may end: a tenth of it, so the system can fire the
    /// pollers' timers together with other wake-ups instead of one by one.
    static func tolerance(for rest: TimeInterval) -> TimeInterval { rest * 0.1 }

    /// One poll cycle, with the source's credential. Does nothing, and returns
    /// false, when the integration is not configured.
    @discardableResult
    func pollNow() async -> Bool {
        guard let token = await S.credential(), !token.isEmpty else { return false }
        await poll(token: token)
        // A credential that appeared without Luna being told
        // was just used: the loop need not sleep out its long wait for one.
        if waitingForCredential { nap?.cancel() }
        return true
    }

    /// One poll cycle against an explicit credential. The seam tests drive.
    func poll(token: String) async {
        do {
            // nil means an unrecognised body shape; the hand-written pollers
            // returned early there, leaving the last good data alone.
            guard let payload = try await S.load(token: token, fetch: fetch) else { return }
            await MainActor.run {
                S.report(nil)
                S.apply(payload)
            }
        } catch let IntegrationError.status(code) {
            await MainActor.run { S.report(Self.message(for: code)) }
        } catch {
            await MainActor.run { S.report(error.localizedDescription) }
        }
    }

    /// The status-to-message ladder that was copy-pasted into all seven pollers.
    static func message(for code: Int) -> String {
        switch code {
        case 401: "Invalid API key (401)"
        case 0:   "No connection"
        default:  "API error \(code)"
        }
    }
}
