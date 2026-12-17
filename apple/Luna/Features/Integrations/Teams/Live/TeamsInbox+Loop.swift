import Foundation
import LunaCore
import Observation
import AppKit

// The loop of `TeamsInbox`: sleep and wake, backoff, one pass.
@MainActor
extension TeamsInbox {
    /// Starts reading once you're signed in, and hears the Mac sleep and wake. Never in the test host.
    func start() {
        guard live else { return }
        if power.isEmpty {
            // `integrations.teams` switched in Labs: the loop follows it; a sign-in under way stops.
            flags.onChange(of: .integrationsTeams) { [weak self] on in
                if !on { self?.cancelSignIn() }
                self?.configurationChanged()
            }
            let center = NSWorkspace.shared.notificationCenter
            power = [
                center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.willSleep() }
                },
                center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.didWake() }
                },
            ]
        }
        configurationChanged()
    }

    func configurationChanged() {
        nextPoll = .distantPast
        backOffUntil = nil
        rearm()
    }

    func rearm() {
        loop?.cancel()
        loop = nil
        guard Self.mayLoop(live: live, signedIn: isSetUp, enabled: settings.enabled, asleep: asleep, refused: refused) else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, let wait = await self.pass() else { return }
                try? await Task.sleep(for: .seconds(wait), tolerance: .seconds(max(1, wait * 0.1)))
            }
        }
    }

    /// Whether the loop runs: live, signed in, on, awake, and not refused.
    nonisolated static func mayLoop(live: Bool, signedIn: Bool, enabled: Bool, asleep: Bool, refused: Bool) -> Bool {
        live && signedIn && enabled && !asleep && !refused
    }

    /// Whether the loop is running now.
    var looping: Bool { loop != nil }

    /// The Mac goes to sleep: the loop stops, nothing is read.
    func willSleep() {
        asleep = true
        loop?.cancel()
        loop = nil
    }

    /// The Mac woke: one catch-up read now, then the loop as before.
    func didWake() {
        asleep = false
        nextPoll = .distantPast
        rearm()
    }

    /// One turn: a read when due, the minute's look. Seconds until the
    /// next; nil stops the loop (signed out, or asleep).
    func pass() async -> TimeInterval? {
        guard !asleep, settings.enabled, !refused else { return nil }
        let at = clock()
        let resting = backOffUntil.map { at < $0 } ?? false
        if !resting {
            backOffUntil = nil
            if at >= nextPoll {
                guard await poll() else { return nil }
                if backOffUntil == nil {
                    let base = slow ? max(Self.slowInterval, settings.interval) : settings.interval
                    nextPoll = clock().addingTimeInterval(max(base, Self.retryDelay(failures: failures, interval: settings.interval)))
                }
            }
        }
        tick()
        return wake(clock())
    }

    /// After `failures` failed reads in a row: the interval, then twice
    /// that, and so on, never more than 5 min. 0 with none.
    nonisolated static func retryDelay(failures: Int, interval: TimeInterval) -> TimeInterval {
        guard failures > 0 else { return 0 }
        return min(max(slowInterval, interval), interval * pow(2, Double(min(failures, 10) - 1)))
    }

    func wake(_ at: Date) -> TimeInterval {
        let next = backOffUntil ?? nextPoll
        let minute = calendar.dateInterval(of: .minute, for: at)?.end ?? at.addingTimeInterval(60)
        return max(1, Swift.min(next, minute).timeIntervalSince(at))
    }

    /// Read now: at once, inside a slow-down rest too; channels waiting on
    /// your admin are tried again, and a refused sign-in is tried once
    /// more (the pane's Test): if it reads, the loop comes back.
    func refresh() async {
        let wasRefused = refused
        refused = false
        let ok = await poll(force: true)
        tick()
        if ok, wasRefused || loop == nil, live { rearm() }
    }

    @discardableResult
    func poll(force: Bool = false) async -> Bool {
        if let running = polling { return await running.value }
        guard isSetUp else {
            state = .notSetUp
            return false
        }
        guard !refused || force else { return false }
        if !force, let until = backOffUntil, clock() < until { return true }
        let task = Task { await self.read(force: force) }
        polling = task
        let ok = await task.value
        polling = nil
        return ok
    }

    func read(force: Bool) async -> Bool {
        reading = true
        defer { reading = false }
        let throttles = TeamsThrottleLog()
        let base = transport
        let watched = TeamsTransport { request in
            let answer = try await base.send(request)
            if answer.1.statusCode == 429 || answer.1.statusCode == 503 { throttles.hit() }
            return answer
        }
        let client = client(transport: watched)
        do {
            let me = try await whoAmI(client)
            try await gather(client, me: me, force: force)
            lastRead = clock()
            problem = nil
            state = .connected
            failures = 0
            slow = throttles.count > 0
            if slow { self.log("Teams: asked to slow down; reading every \(Int(Self.slowInterval / 60)) min until it's quiet") }
            await sortTheRest(me: me)
            return true
        } catch is CancellationError {
            return true
        } catch {
            take(error)
            if case TeamsError.throttled(let after, _) = error {
                slow = true
                let until = clock().addingTimeInterval(max(after, Self.slowInterval))
                backOffUntil = until
                nextPoll = until
            } else {
                failures += 1
            }
            if case TeamsError.signInNeeded = error {
                refused = true
                return false
            }
            return true
        }
    }

    func whoAmI(_ client: TeamsClient) async throws -> TeamsAccount {
        if let a = settings.account { return a }
        let me = try await client.me()
        let org = try? await client.organization()
        let domain = me.email.split(separator: "@").last.map(String.init) ?? ""
        let a = TeamsAccount(userId: me.id, name: me.name, email: me.email, tenantId: org?.id ?? "",
                             tenantName: org.map(\.name).flatMap { $0.isEmpty ? nil : $0 } ?? domain)
        settings.account = a
        saveSettings()
        return a
    }

    func take(_ error: Error) {
        guard !(error is CancellationError) else { return }
        let words = error.localizedDescription
        problem = words
        switch error {
        case TeamsError.signInNeeded:
            state = .failed(words)
            log("Teams: sign-in refused, the loop stops until you sign in again: \(TeamsLog.words(error))")
        case TeamsError.throttled:
            log("Teams: \(TeamsLog.words(error)); resting until it's quiet")
        default:
            state = .failed(words)
            log("Teams: read failed, tried again later: \(TeamsLog.words(error))")
        }
    }
}
