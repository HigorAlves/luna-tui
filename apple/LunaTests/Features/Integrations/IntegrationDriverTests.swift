import Testing
import LunaCore
import Foundation
@testable import Luna
import LunaDesign
@testable import BuddyEngine

/// The pollers were untestable: seven `final class ... @unchecked Sendable`
/// singletons, each owning a `DispatchSourceTimer` and calling
/// `URLSession.shared.dataTask` directly. Coverage sat at 7-10%.
///
/// `IntegrationDriver` takes its fetch as a closure, so a whole poll cycle runs
/// here with no network and no timer.
@MainActor
@Suite(.serialized, .tags(.process))
struct IntegrationDriverTests {

    private func reset() {
        IslandState.shared.vercelDeployments = []
        IslandState.shared.vercelError = nil
        IslandState.shared.vercelLoaded = false
    }

    private nonisolated func json(_ s: String) -> Data { Data(s.utf8) }

    /// One finished deployment, as `GET /v6/deployments` lists it.
    private nonisolated func deployment(_ id: String, message: String = "Ship it") -> Data {
        json("""
        {"deployments":[{"uid":"\(id)","name":"site","state":"READY","url":"site.vercel.app",
          "createdAt":1767261600000,"meta":{"githubCommitMessage":"\(message)"}}]}
        """)
    }

    // MARK: - The status ladder that was copy-pasted into every poller

    @Test func theStatusLadderCoversUnauthorizedOfflineAndOther() {
        #expect(IntegrationDriver<VercelSource>.message(for: 401) == "Invalid API key (401)")
        #expect(IntegrationDriver<VercelSource>.message(for: 0)   == "No connection")
        #expect(IntegrationDriver<VercelSource>.message(for: 500) == "API error 500")
        #expect(IntegrationDriver<VercelSource>.message(for: 418) == "API error 418")
    }

    // MARK: - A full poll cycle

    @Test func a200CommitsItemsAndClearsTheError() async {
        reset()
        IslandState.shared.vercelError = "stale error from a previous poll"

        let body = deployment("abc")
        let driver = IntegrationDriver<VercelSource>(respond: { _ in (body, 200) })
        await driver.poll(token: "fake-token")

        #expect(IslandState.shared.vercelError == nil, "a good poll must clear the previous error")
        #expect(IslandState.shared.vercelLoaded == true)
        #expect(IslandState.shared.vercelDeployments.count == 1)
        #expect(IslandState.shared.vercelDeployments.first?.projectName == "site")
    }

    @Test func a401ReportsTheErrorAndLeavesDataAlone() async {
        reset()
        let body = deployment("keep")
        await IntegrationDriver<VercelSource>(respond: { _ in (body, 200) }).poll(token: "t")
        #expect(IslandState.shared.vercelDeployments.count == 1)

        await IntegrationDriver<VercelSource>(respond: { _ in (Data(), 401) }).poll(token: "t")
        #expect(IslandState.shared.vercelError == "Invalid API key (401)")
        #expect(IslandState.shared.vercelDeployments.count == 1, "a failed poll must not wipe good data")
    }

    @Test func aThrownTransportErrorIsReported() async {
        reset()
        struct Boom: Error, LocalizedError { var errorDescription: String? { "socket closed" } }
        let driver = IntegrationDriver<VercelSource>(respond: { _ in throw Boom() })
        await driver.poll(token: "t")
        #expect(IslandState.shared.vercelError == "socket closed")
    }

    @Test func anUnrecognisedBodyLeavesTheLastGoodDataInPlace() async {
        reset()
        let good = deployment("g")
        await IntegrationDriver<VercelSource>(respond: { _ in (good, 200) }).poll(token: "t")
        #expect(IslandState.shared.vercelDeployments.count == 1)

        await IntegrationDriver<VercelSource>(respond: { _ in (json("{\"nonsense\":true}"), 200) })
            .poll(token: "t")
        #expect(IslandState.shared.vercelDeployments.count == 1,
                "an unparseable 200 must not clear the list — matches the old early return")
    }

    @Test func pollNowSkipsEntirelyWhenNoCredentialIsStored() async {
        // Tests never read the real Keychain, so there is no Vercel token: the fetch must never run.
        let ran = Flag()
        let driver = IntegrationDriver<VercelSource>(respond: { _ in ran.set(); return (Data(), 200) })
        await driver.pollNow()
        #expect(ran.isSet == false)
    }

    // MARK: - A poll that changes nothing

    /// Most polls bring back what the last one did. Writing it again would
    /// notify every observer of the list, the error and the loaded flag.
    @Test func anUnchangedPollDoesNotNotifyObservers() async {
        reset()
        let body = deployment("same")
        let driver = IntegrationDriver<VercelSource>(respond: { _ in (body, 200) })
        await driver.poll(token: "t")
        #expect(IslandState.shared.vercelDeployments.count == 1)

        let told = Flag()
        withObservationTracking {
            _ = IslandState.shared.vercelDeployments
            _ = IslandState.shared.vercelLoaded
            _ = IslandState.shared.vercelError
        } onChange: { told.set() }

        await driver.poll(token: "t")
        #expect(told.isSet == false, "an identical poll must not invalidate the card")
    }

    @Test func aPollThatBringsSomethingNewStillNotifies() async {
        reset()
        // The same deployment, so no finish sound; only its commit message differs.
        let before = deployment("p", message: "Before"), after = deployment("p", message: "After")
        await IntegrationDriver<VercelSource>(respond: { _ in (before, 200) }).poll(token: "t")

        let told = Flag()
        withObservationTracking { _ = IslandState.shared.vercelDeployments } onChange: { told.set() }
        await IntegrationDriver<VercelSource>(respond: { _ in (after, 200) }).poll(token: "t")

        #expect(told.isSet)
        #expect(IslandState.shared.vercelDeployments.first?.commitMessage == "After")
    }

    // MARK: - A source with no credential

    /// Waits for `condition`, for as long as a loaded machine may need.
    private func eventually(_ what: String = "", _ condition: @MainActor () -> Bool) async {
        for _ in 0..<500 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
        if !condition() { Issue.record("never happened: \(what)") }
    }

    /// It used to be woken every `interval` to find, again, that it had no
    /// key. It is asked once, then left alone until its configuration changes.
    @Test func aSourceWithNoCredentialIsNotPolledAtItsInterval() async {
        let probe = IdleSource.probe
        probe.reset(token: nil)
        let sleeper = ManualSleeper()
        let driver = IntegrationDriver<IdleSource>(respond: { _ in (Data(), 200) }, sleep: { await sleeper.sleep(.seconds($0)) })
        await driver.start()
        await eventually("resting") { probe.credentialChecks >= 1 && sleeper.waitingCount == 1 }
        await driver.stop()

        #expect(probe.loads == 0)
        #expect(probe.credentialChecks == 1)
        #expect(sleeper.asked == [.seconds(300)], "the slow recheck of five minutes, not the 20 ms interval")
    }

    @Test func aConfigurationChangeWakesASourceWaitingForACredential() async {
        let probe = IdleSource.probe
        probe.reset(token: nil)
        let sleeper = ManualSleeper()
        let driver = IntegrationDriver<IdleSource>(respond: { _ in (Data(), 200) }, sleep: { await sleeper.sleep(.seconds($0)) })
        await driver.start()
        await eventually("resting") { probe.credentialChecks >= 1 && sleeper.waitingCount == 1 }
        #expect(probe.loads == 0)

        probe.reset(token: "saved-just-now")
        await driver.configurationChanged()
        await eventually("polled") { probe.loads >= 1 }
        await driver.stop()

        #expect(probe.loads >= 1, "it polls as soon as it is told, not at the next slow recheck")
    }

    @Test func aSourceRestsItsIntervalOrTheSlowRecheckWithNoCredential() {
        #expect(IntegrationDriver<VercelSource>.rest(configured: true) == 30)
        #expect(IntegrationDriver<VercelSource>.rest(configured: false) == 300)
        // The timer may slip by a tenth of the rest, so wake-ups can share one.
        #expect(IntegrationDriver<VercelSource>.tolerance(for: 30) == 3)
    }

}

/// A source whose credential the test controls, with a 20 ms interval, to
/// watch what the poll loop does with nothing configured.
private enum IdleSource: IntegrationSource {
    final class Probe: @unchecked Sendable {
        private let lock = NSLock()
        private var token: String?
        private var checks = 0
        private var loaded = 0

        func reset(token: String?) { lock.withLock { self.token = token; checks = 0; loaded = 0 } }
        func credential() -> String? { lock.withLock { checks += 1; return token } }
        func didLoad() { lock.withLock { loaded += 1 } }
        var credentialChecks: Int { lock.withLock { checks } }
        var loads: Int { lock.withLock { loaded } }
    }

    static let probe = Probe()
    static let integration = Integration.vercel
    static let startDelay: TimeInterval = 0
    static let interval: TimeInterval = 0.02

    static func credential() async -> String? { probe.credential() }
    static func load(token: String, fetch: IntegrationFetch) async throws -> Int? { probe.didLoad(); return 1 }
    @MainActor static func apply(_ payload: Int) {}
    @MainActor static func report(_ error: String?) {}
}

/// Carries a flag out of a `@Sendable` fetch closure.
private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.lock(); value = true; lock.unlock() }
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
}
