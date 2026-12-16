import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// Focus puts a desk out: the first focus of a run keeps the windows as they
/// are in memory, puts out the desk chosen in Settings → Focus and hides the
/// apps chosen there; a break shows them again and the next focus hides them
/// again; Stop or Reset shows them and has Up next offer the windows back as
/// they were — nothing moves until that is pressed. A real engine drives it;
/// the desks and the apps are fakes.
@MainActor
@Suite(.serialized)
struct FocusDeskTests {

    private let coding = UUID()
    private let slack = "com.tinyspeck.slackmacgap", mail = "com.apple.mail"
    private let luna = "dev.higoralves.Luna"

    /// The windows before focus, and after it: what the fake captures.
    private let before = DeskSnapshot(displayShape: "1512x982@0,0", windows: [
        .init(bundleId: "com.apple.Safari", appName: "Safari", orderInApp: 0, displayIndex: 0, x: 0.1, y: 0.1, w: 0.5, h: 0.5),
    ])
    private let later = DeskSnapshot(displayShape: "1512x982@0,0", windows: [
        .init(bundleId: "com.apple.dt.Xcode", appName: "Xcode", orderInApp: 0, displayIndex: 0, x: 0, y: 0, w: 2.0 / 3, h: 1),
    ])

    final class FakeDesks: FocusDesks {
        var saved: Set<UUID>
        var now: DeskSnapshot
        /// What it was asked, in order.
        var calls: [String] = []
        /// The windows Up next offers back, while it does.
        var offered: DeskSnapshot?

        init(saved: Set<UUID>, now: DeskSnapshot) {
            self.saved = saved
            self.now = now
        }

        func has(_ id: UUID) -> Bool { saved.contains(id) }
        func capture() -> DeskSnapshot {
            calls.append("capture")
            return now
        }
        func putOut(_ id: UUID) { calls.append("put out") }
        func offerRestore(_ snapshot: DeskSnapshot) {
            calls.append("offer")
            offered = snapshot
        }
        func takeRestore() -> DeskSnapshot? {
            defer { offered = nil }
            return offered
        }
    }

    final class FakeApps: AppHiding {
        var running: Set<String>
        var hidden: Set<String>
        var asked: [String] = []

        init(running: Set<String>, hidden: Set<String> = []) {
            self.running = running
            self.hidden = hidden
        }

        func hide(_ bundleId: String) -> Bool {
            asked.append("hide \(bundleId)")
            guard running.contains(bundleId), !hidden.contains(bundleId) else { return false }
            hidden.insert(bundleId)
            return true
        }
        func unhide(_ bundleId: String) {
            asked.append("unhide \(bundleId)")
            hidden.remove(bundleId)
        }
    }

    private struct Rig {
        let engine: PomodoroEngine
        let focus: FocusDesk
        let desks: FakeDesks
        let apps: FakeApps
        let deskID: Box<UUID?>
        let hide: Box<[String]>
        let enabled: Box<Bool>
    }

    private func rig(desk: UUID?? = nil, hide: [String]? = nil, running: Set<String>? = nil,
                     hiddenAlready: Set<String> = []) -> Rig {
        let engine = PomodoroEngine(history: nil)
        let desks = FakeDesks(saved: [coding], now: before)
        let apps = FakeApps(running: running ?? [slack, mail, luna], hidden: hiddenAlready)
        let deskID = Box<UUID?>(desk ?? coding)
        let list = Box(hide ?? [slack, mail])
        let enabled = Box(true)
        let focus = FocusDesk(desks: desks, apps: apps, deskID: { deskID.value }, hide: { list.value }, own: luna,
                              enabled: { enabled.value })
        focus.attach(to: engine)
        return Rig(engine: engine, focus: focus, desks: desks, apps: apps, deskID: deskID, hide: list, enabled: enabled)
    }

    // MARK: - Focus begins

    @Test func theFirstFocusKeepsTheWindowsPutsTheDeskOutAndHidesTheApps() {
        let r = rig()
        r.engine.start()
        #expect(r.desks.calls == ["capture", "put out"], "the windows are kept before the desk moves them")
        #expect(r.apps.hidden == [slack, mail])
        r.engine.stop()
    }

    /// With window snapping off, focus moves no window and hides no app;
    /// turned on again, the next focus does both.
    @Test func withSnappingOffFocusPutsNothingOutAndHidesNothing() {
        let r = rig()
        r.enabled.value = false
        r.engine.start()
        #expect(r.desks.calls.isEmpty)
        #expect(r.apps.asked.isEmpty)
        r.engine.stop()
        #expect(r.desks.offered == nil, "nothing was moved, so nothing is offered back")

        r.enabled.value = true
        r.engine.start()
        #expect(r.desks.calls == ["capture", "put out"])
        #expect(r.apps.hidden == [slack, mail])
        r.engine.stop()
    }

    /// Turned off mid-focus, the apps focus hid still come back at the break.
    @Test func appsHiddenBeforeSnappingWentOffComeBack() {
        let r = rig()
        r.engine.start()
        r.enabled.value = false
        r.engine.skip()                 // focus -> break
        #expect(r.apps.hidden.isEmpty)
        r.engine.stop()
    }

    @Test func resumingDoesNothingMore() {
        let r = rig()
        r.engine.start()
        r.engine.pause()
        r.engine.resume()
        #expect(r.desks.calls == ["capture", "put out"])
        #expect(r.apps.asked == ["hide \(slack)", "hide \(mail)"])
        r.engine.stop()
    }

    // MARK: - Breaks

    @Test func aBreakShowsTheAppsAndTheNextFocusHidesThemAgain() {
        let r = rig()
        r.engine.start()
        r.engine.skip()                 // focus -> break
        #expect(r.apps.hidden.isEmpty, "the break shows them")
        r.engine.skip()                 // break -> focus
        #expect(r.apps.hidden == [slack, mail])
        #expect(r.desks.calls == ["capture", "put out", "put out"],
                "each focus starts on the desk; the windows before are kept once a run")
        r.engine.stop()
    }

    // MARK: - Stop and reset

    @Test func stoppingShowsTheAppsAndOffersTheWindowsAsTheyWere() {
        let r = rig()
        r.engine.start()
        r.desks.now = later
        r.engine.stop()
        #expect(r.apps.hidden.isEmpty)
        #expect(r.desks.offered == before, "the windows before focus, not after")
        #expect(r.desks.calls == ["capture", "put out", "offer"], "and nothing moves until the offer is taken")
    }

    @Test func resetEndsTheRunAsStopDoesAndOnlyOnce() {
        let r = rig()
        r.engine.start()
        r.engine.skip()
        r.engine.reset()
        #expect(r.desks.offered == before)
        r.engine.reset()
        r.engine.stop()
        #expect(r.desks.calls.filter { $0 == "offer" }.count == 1, "no run, nothing to offer")
    }

    /// Stopped and started again with the offer still up: the windows before
    /// the last focus are the ones to go back to, and Up next does not offer
    /// to undo this focus's desk while it runs.
    @Test func focusAgainTakesTheStandingOfferBack() {
        let r = rig()
        r.engine.start()
        r.engine.stop()
        r.desks.now = later
        r.engine.start()
        #expect(r.desks.offered == nil)
        #expect(r.desks.calls == ["capture", "put out", "offer", "put out"], "no new capture")
        r.engine.stop()
        #expect(r.desks.offered == before)
    }

    // MARK: - What is chosen

    @Test func withNoDeskChosenNothingMovesAndNothingIsOffered() {
        let r = rig(desk: .some(nil))
        r.engine.start()
        #expect(r.apps.hidden == [slack, mail], "the apps still hide")
        r.engine.stop()
        #expect(r.desks.calls.isEmpty)
        #expect(r.desks.offered == nil)
    }

    @Test func aDeskSinceDeletedIsNotPutOut() {
        let r = rig(desk: .some(UUID()))
        r.engine.start()
        r.engine.stop()
        #expect(r.desks.calls.isEmpty)
    }

    @Test func anEmptyListHidesNothing() {
        let r = rig(hide: [])
        r.engine.start()
        r.engine.skip()
        r.engine.skip()
        r.engine.stop()
        #expect(r.apps.asked.isEmpty)
    }

    /// Luna is never hidden, and an app hidden before focus — or not running
    /// — is not Luna's to show again.
    @Test func onlyTheAppsFocusHidItShowsAgain() {
        let r = rig(hide: [slack, mail, luna, "com.apple.Music"], hiddenAlready: [mail])
        r.engine.start()
        #expect(!r.apps.asked.contains("hide \(luna)"))
        #expect(r.apps.hidden == [slack, mail])
        r.engine.stop()
        #expect(r.apps.hidden == [mail], "the user's own hidden Mail stays hidden")
        #expect(r.apps.asked.filter { $0.hasPrefix("unhide") } == ["unhide \(slack)"])
    }
    // MARK: - A desk named for one focus

    /// "Focus on my Writing desk": that desk goes out instead of Settings'
    /// one, for that focus only.
    @Test func aDeskNamedForOneFocusGoesOutInsteadOfSettings() {
        let writing = UUID()
        let r = rig()
        r.desks.saved.insert(writing)
        let out = Box<[UUID]>([])
        let named = FocusDeskTests.Recorder(r.desks, out)
        let focus = FocusDesk(desks: named, apps: r.apps, deskID: { r.deskID.value }, hide: { [] }, own: luna)
        focus.nextDesk = writing
        focus.focusBegan()
        #expect(out.value == [writing])
        #expect(focus.nextDesk == nil)
        focus.focusBegan()
        #expect(out.value == [writing, coding], "the next focus puts out Settings' desk")
        focus.stopped()
    }

    /// The fake desks, recording which desk each put-out was for.
    final class Recorder: FocusDesks {
        let inner: FakeDesks
        let out: Box<[UUID]>
        init(_ inner: FakeDesks, _ out: Box<[UUID]>) { self.inner = inner; self.out = out }
        func has(_ id: UUID) -> Bool { inner.has(id) }
        func capture() -> DeskSnapshot { inner.capture() }
        func putOut(_ id: UUID) { out.value.append(id); inner.putOut(id) }
        func offerRestore(_ snapshot: DeskSnapshot) { inner.offerRestore(snapshot) }
        func takeRestore() -> DeskSnapshot? { inner.takeRestore() }
    }
}
