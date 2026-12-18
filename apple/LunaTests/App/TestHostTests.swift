import Testing
import LunaCore
import Foundation
@testable import Luna
import LunaDesign
@testable import BuddyEngine

/// The suite runs inside Luna.app, as the user, so the app it launches is the
/// real one: its delegate used to start the usage tracker over the real
/// `~/.claude/projects` (rewriting the real `usage.json`), the five pollers
/// with the user's own tokens, and the calendar service over their calendar —
/// and every `Stop` a test sent scanned the transcripts again. None of the
/// shared services does any of it under the test host; a test that needs one
/// builds its own over an injected directory, fetch or permission.
@MainActor
@Suite(.serialized, .tags(.ui))
struct TestHostTests {

    @Test func theSuiteRunsInsideTheTestHost() {
        #expect(HookServer.isTestHost)
    }

    // MARK: - Usage

    /// Neither at launch nor when the Usage pane or the Sessions tab asks.
    @Test func theSharedTrackerScansNothing() {
        UsageTracker.shared.start()
        #expect(UsageTracker.shared.scanNow() == false)
        #expect(UsageTracker.shared.scanAndWait() == UsageTracker.ScanStats())
        #expect(UsageTracker.shared.scanCount == 0)
    }

    /// A turn ending asks for a scan: the transcript just gained its usage.
    @Test func aStopScansNothing() {
        let state = IslandState.shared
        let saved = (state.lastFinished, state.unseenFinished)
        let session: [String: Any] = ["session_id": "host-stop", "cwd": "/tmp/demo"]
        defer {
            HookServer.shared.processEvent(name: "SessionEnd", payload: session)
            (state.lastFinished, state.unseenFinished) = saved
        }
        HookServer.shared.processEvent(name: "Stop", payload: session)
        #expect(UsageTracker.shared.scanCount == 0)
    }

    /// The guard is on the shared tracker, not on scanning: one over a
    /// directory of the test's own still reads it.
    @Test func aTrackerOverItsOwnDirectoryStillScans() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("TestHostTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let projects = root.appendingPathComponent("projects/demo")
        try FileManager.default.createDirectory(at: projects, withIntermediateDirectories: true)
        let line = #"{"timestamp":"2026-09-30T12:00:00.000Z","cwd":"/tmp/demo","message":{"model":"claude-opus-5","usage":{"input_tokens":1,"output_tokens":2}}}"#
        try Data((line + "\n").utf8).write(to: projects.appendingPathComponent("one.jsonl"))

        let tracker = UsageTracker(projects: root.appendingPathComponent("projects"),
                                   storeURL: root.appendingPathComponent("usage.json"), publish: { _ in })
        #expect(tracker.scanAndWait().filesOpened == 1)
        #expect(tracker.scanCount == 1)
    }

    // MARK: - Store

    /// The user's store, and with it their iCloud, is never opened by a test.
    @Test func theSharedStoreIsInMemory() {
        #expect(LunaStore.shared.mode == .local(.testHost))
        #expect(LunaStore.shared.inMemory)
    }

    /// The focus timer's history is that store's, not `focus.json`.
    @Test func theSharedEngineKeepsItsHistoryInTheSharedStore() {
        #expect(PomodoroEngine.shared.history?.context === LunaStore.shared.mainContext)
    }

    /// The launch's import would read the user's `focus.json` and rename it.
    @Test func theLaunchImportsNothing() {
        #expect(LegacyImport.atLaunch() == 0)
    }

    // MARK: - Integrations

    /// The user's tokens are not read into the test process, so no poller
    /// has anything to call its service with.
    @Test func noSecretIsReadFromTheKeychain() {
        let held = Integration.allKeychainKeys.filter { KeychainStore.shared.get($0) != nil }
        #expect(held.isEmpty, "\(held.count) Keychain items were read")
    }

    @Test func noPollerRunsOrFetches() async throws {
        // Not started at launch…
        try #require(await VercelPoller.shared.isRunning == false)
        // …and with nothing to call its service with when Settings asks for a poll at once.
        #expect(await VercelPoller.shared.pollNow() == false)
    }

    // MARK: - Calendar

    /// The Calendar tab refreshes the shared service as it appears. What a
    /// test put on `IslandState` must still be there after: the service used to
    /// replace it with the user's own events, or empty it for want of access.
    @Test func theSharedCalendarServiceLeavesTheStoreAlone() async throws {
        let state = IslandState.shared
        let saved = (state.calendarEvents, state.calendarAccess, state.calendarLoaded, state.calendarError)
        defer { (state.calendarEvents, state.calendarAccess, state.calendarLoaded, state.calendarError) = saved }
        let start = Date(timeIntervalSince1970: 1_790_000_000)
        let mine = CalendarEventItem(id: "mine", title: "mine", startDate: start,
                                     endDate: start.addingTimeInterval(3600), isAllDay: false, colorHex: nil)
        state.calendarAccess = .authorized
        state.calendarEvents = [mine]
        state.calendarLoaded = true

        CalendarService.shared.start()
        CalendarService.shared.refresh()
        try #require(CalendarService.shared.fetching == nil, "nothing is fetched")
        try #require(state.calendarAccess == .authorized)
        #expect(state.calendarEvents == [mine])

        // Only once the service is known to stand still: a live one would put
        // the system's calendar prompt in front of whoever runs the suite.
        state.calendarAccess = .notDetermined
        CalendarService.shared.requestAccess()
        #expect(state.calendarAccess == .notDetermined, "nor is anyone asked for their calendar")
    }

    // MARK: - Chat

    /// Neither engine is asked anything: the on-device model would run on
    /// the user's Mac, and Claude would cost them money.
    @Test func noChatEngineCallsAModel() async {
        let turn = ChatTurn(query: "hi", context: nil, engine: .onDevice, persona: ChatPersona(buddy: .luna, userName: ""))
        let apple = AppleChatEngine()
        await #expect(throws: ChatEngineError.noModelInTests) { for try await _ in apple.stream(turn) {} }
        apple.prewarm(for: turn.persona)
        #expect(apple.sessionsMade == 0)

        let claude = ClaudeChatEngine(service: ClaudeService())
        var asClaude = turn
        asClaude.engine = .claude
        await #expect(throws: ChatEngineError.noModelInTests) { for try await _ in claude.stream(asClaude) {} }
    }
}
