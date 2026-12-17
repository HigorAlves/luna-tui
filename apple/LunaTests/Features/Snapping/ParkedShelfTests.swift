import Testing
import LunaDesign
import AppKit
import CoreGraphics
import SwiftData
@testable import Luna
import LunaCore
@testable import BuddyEngine

/// Parking a window in the notch, on a fake bridge: the window is minimized
/// and remembered — where it was, whose it is, when — and put back exactly
/// there; an app quitting, or a window gone, leaves the shelf; and the shelf
/// lives in memory only.
@MainActor
@Suite(.serialized)
struct ParkedShelfTests {

    /// Windows and apps, made up: what parking asks of Accessibility and the
    /// workspace.
    @MainActor
    final class Bridge: ParkingBridge {
        final class Window {
            let pid: pid_t
            var frame: CGRect
            var minimized = false
            /// False once closed: it no longer answers.
            var answers = true
            init(pid: pid_t, frame: CGRect) {
                self.pid = pid
                self.frame = frame
            }
        }

        enum Event: Equatable {
            case minimize(CGRect), unminimize(CGRect), setFrame(CGRect), raise(CGRect)
        }

        final class Quits: WatchToken {
            var invalidated = false
            func invalidate() { invalidated = true }
        }

        var windows: [Window] = []
        var apps: [pid_t: (bundleId: String?, name: String)] = [:]
        /// Every display's usable area, y-down, the main display's first:
        /// one big one unless a test plugs in others.
        var areas: [CGRect] = [CGRect(x: 0, y: 0, width: 4000, height: 3000)]
        private(set) var events: [Event] = []
        private(set) var quitTokens: [Quits] = []
        private var terminated: (@MainActor (pid_t) -> Void)?
        private var activated: (@MainActor (pid_t) -> Void)?

        @discardableResult
        func add(pid: pid_t, _ frame: CGRect) -> Window {
            let w = Window(pid: pid, frame: frame)
            windows.append(w)
            return w
        }

        func quit(_ pid: pid_t) {
            windows.removeAll { $0.pid == pid }
            terminated?(pid)
        }

        /// The app comes to the front, as the workspace says it.
        func activate(_ pid: pid_t) {
            if listening { activated?(pid) }
        }

        var listening: Bool { quitTokens.contains { !$0.invalidated } }

        func window(for dragged: DraggedWindow) -> AnyObject? {
            windows.first { $0.pid == pid_t(dragged.id) && $0.frame == dragged.frame && $0.answers }
        }

        func isMinimized(_ window: AnyObject) -> Bool? {
            guard let w = window as? Window, w.answers else { return nil }
            return w.minimized
        }

        func setMinimized(_ window: AnyObject, _ minimized: Bool) -> Bool {
            guard let w = window as? Window, w.answers else { return false }
            w.minimized = minimized
            events.append(minimized ? .minimize(w.frame) : .unminimize(w.frame))
            return true
        }

        func raise(_ window: AnyObject) -> Bool {
            guard let w = window as? Window, w.answers else { return false }
            events.append(.raise(w.frame))
            return true
        }

        func setFrame(_ frame: CGRect, of window: AnyObject) -> Bool {
            guard let w = window as? Window, w.answers else { return false }
            w.frame = frame
            events.append(.setFrame(frame))
            return true
        }

        func app(ofPID pid: pid_t) -> (bundleId: String?, name: String)? { apps[pid] }

        func usableAreas() -> [CGRect] { areas }

        func frame(of window: AnyObject) -> CGRect? {
            guard let w = window as? Window, w.answers else { return nil }
            return w.frame
        }

        func observeApps(terminated: @escaping @MainActor (pid_t) -> Void,
                         activated: @escaping @MainActor (pid_t) -> Void) -> any WatchToken {
            self.terminated = terminated
            self.activated = activated
            let token = Quits()
            quitTokens.append(token)
            return token
        }
    }

    /// What the island was asked to do.
    @MainActor
    final class Island {
        var closed = 0
        var taken: [Int] = []
        var released: [Int] = []
        var handle: (@MainActor (UInt16, NSEvent.ModifierFlags) -> Bool)?
        var lost: (@MainActor () -> Void)?

        var hooks: ParkedShelf.Island {
            ParkedShelf.Island(
                close: { self.closed += 1 },
                takeKeys: { handle, lost in
                    self.handle = handle
                    self.lost = lost
                    self.taken.append(self.taken.count + 1)
                    return self.taken.count
                },
                releaseKeys: { self.released.append($0) })
        }

        var holdsKeys: Bool { taken.last.map { !released.contains($0) } ?? false }
    }

    private let safariFrame = CGRect(x: 200, y: 120, width: 900, height: 700)
    private let notesFrame = CGRect(x: 1000, y: 300, width: 400, height: 500)
    private let tenTwelve = Date(timeIntervalSince1970: 1_800_000_000)

    private struct Rig {
        let shelf: ParkedShelf
        let bridge: Bridge
        let island: Island
        let safari: Bridge.Window
        let notes: Bridge.Window
    }

    private func rig() -> Rig {
        let bridge = Bridge()
        let safari = bridge.add(pid: 20, safariFrame)
        let notes = bridge.add(pid: 30, notesFrame)
        bridge.apps = [20: ("com.apple.Safari", "Safari"), 30: ("com.apple.Notes", "Notes")]
        let island = Island()
        let clock = tenTwelve
        let shelf = ParkedShelf(bridge: bridge, island: island.hooks, now: { clock })
        return Rig(shelf: shelf, bridge: bridge, island: island, safari: safari, notes: notes)
    }

    private func dragged(_ pid: pid_t, _ frame: CGRect) -> DraggedWindow {
        DraggedWindow(id: Int(pid), frame: frame, windowID: CGWindowID(pid) * 10)
    }

    // MARK: - Parking

    @Test func parkingMinimizesTheWindowAndRemembersWhereItWas() throws {
        let r = rig()
        #expect(r.shelf.park(dragged(20, safariFrame)))
        #expect(r.safari.minimized)
        let parked = try #require(r.shelf.parked.first)
        #expect(parked.frame == safariFrame)
        #expect(parked.pid == 20)
        #expect(parked.bundleId == "com.apple.Safari")
        #expect(parked.appName == "Safari")
        #expect(parked.parkedAt == tenTwelve)
        #expect(r.island.taken.isEmpty && r.island.closed == 0, "parking opens nothing by itself")
    }

    /// Every change to the shelf is counted, so a Luna Action's places on
    /// it can be told stale (`ActionRunner`); one that does not happen is not.
    @Test func eachChangeToTheShelfIsCounted() {
        let r = rig()
        #expect(r.shelf.changes == 0)
        r.shelf.park(dragged(20, safariFrame))
        r.shelf.park(dragged(30, notesFrame))
        #expect(r.shelf.changes == 2)
        r.shelf.putBack(0)
        #expect(r.shelf.changes == 3)
        r.shelf.putBack(5)
        r.shelf.prune()
        #expect(r.shelf.changes == 3, "nothing changed")
    }

    @Test func aWindowAccessibilityCannotReachIsNotParked() {
        let r = rig()
        #expect(!r.shelf.park(dragged(20, CGRect(x: 1, y: 2, width: 3, height: 4))))
        #expect(r.shelf.parked.isEmpty)
        #expect(r.bridge.events.isEmpty)
    }

    // MARK: - Putting back

    @Test func puttingBackBringsItOutWhereItWasAndInFront() {
        let r = rig()
        r.shelf.park(dragged(20, safariFrame))
        // Moved about in the Dock's keeping: put back, it goes where it was.
        r.safari.frame = CGRect(x: 0, y: 0, width: 10, height: 10)
        #expect(r.shelf.putBack(0))
        #expect(!r.safari.minimized)
        #expect(r.safari.frame == safariFrame)
        #expect(Array(r.bridge.events.suffix(3)) == [.unminimize(CGRect(x: 0, y: 0, width: 10, height: 10)),
                                                     .setFrame(safariFrame), .raise(safariFrame)])
        #expect(r.shelf.parked.isEmpty)
    }

    @Test func eachParkedWindowIsPutBackByItsPlace() {
        let r = rig()
        r.shelf.park(dragged(20, safariFrame))
        r.shelf.park(dragged(30, notesFrame))
        #expect(r.shelf.parked.map(\.appName) == ["Safari", "Notes"], "in the order they were parked")
        r.shelf.putBack(1)
        #expect(!r.notes.minimized && r.safari.minimized)
        #expect(r.shelf.parked.map(\.appName) == ["Safari"])
    }

    /// The display it was parked from is gone: where it was would be off
    /// every screen, so it comes back on the display it is on now, at the
    /// same share of it — the right half of the studio, the right half of
    /// the laptop.
    @Test func parkedFromADisplayNowGoneItComesBackOnOneThereIs() {
        let r = rig()
        let laptop = CGRect(x: 0, y: 25, width: 1512, height: 944)
        let studio = CGRect(x: 1512, y: -433, width: 2560, height: 1400)
        r.bridge.areas = [laptop, studio]
        let rightOfStudio = CGRect(x: 2792, y: -433, width: 1280, height: 1400)
        let w = r.bridge.add(pid: 40, rightOfStudio)
        r.bridge.apps[40] = ("com.apple.Safari", "Safari")
        #expect(r.shelf.park(dragged(40, rightOfStudio)))

        r.bridge.areas = [laptop]
        // macOS moved the minimized window onto the laptop when the studio went.
        w.frame = CGRect(x: 200, y: 100, width: 900, height: 700)
        #expect(r.shelf.putBack(0))
        #expect(w.frame == CGRect(x: 756, y: 25, width: 756, height: 944))
    }

    /// Its current place is off every screen too: the main display takes it.
    @Test func withNoDisplayOfItsOwnTheMainOneTakesIt() {
        let r = rig()
        let laptop = CGRect(x: 0, y: 25, width: 1512, height: 944)
        let studio = CGRect(x: 1512, y: -433, width: 2560, height: 1400)
        r.bridge.areas = [laptop, studio]
        let leftOfStudio = CGRect(x: 1512, y: -433, width: 1280, height: 1400)
        let w = r.bridge.add(pid: 40, leftOfStudio)
        #expect(r.shelf.park(dragged(40, leftOfStudio)))

        r.bridge.areas = [laptop]
        #expect(r.shelf.putBack(0))
        #expect(w.frame == CGRect(x: 0, y: 25, width: 756, height: 944))
        #expect(laptop.contains(w.frame), "never off-screen")
    }

    /// Where it was is still on a display: it goes back exactly there.
    @Test func parkedOnADisplayStillThereItGoesBackExactly() {
        let r = rig()
        r.bridge.areas = [CGRect(x: 0, y: 25, width: 1512, height: 944), CGRect(x: 1512, y: -433, width: 2560, height: 1400)]
        r.shelf.park(dragged(20, safariFrame))
        r.bridge.areas = [CGRect(x: 0, y: 25, width: 1512, height: 944)]
        r.safari.frame = CGRect(x: 0, y: 0, width: 10, height: 10)
        #expect(r.shelf.putBack(0))
        #expect(r.safari.frame == safariFrame)
    }

    // MARK: - Leaving the shelf

    @Test func anAppQuittingTakesItsWindowsOffTheShelf() {
        let r = rig()
        #expect(!r.bridge.listening, "nothing is followed while nothing is parked")
        r.shelf.park(dragged(20, safariFrame))
        r.shelf.park(dragged(30, notesFrame))
        #expect(r.bridge.listening)
        r.bridge.quit(20)
        #expect(r.shelf.parked.map(\.appName) == ["Notes"])
        r.bridge.quit(30)
        #expect(r.shelf.parked.isEmpty)
        #expect(!r.bridge.listening, "and nothing once the shelf is empty")
    }

    /// Taken back from the Dock by hand — its app comes forward as it does —
    /// a window stops counting at once: the closed island's rung says one
    /// fewer without the shelf being opened.
    @Test func aWindowTakenBackFromTheDockStopsCountingWhenItsAppComesForward() {
        let r = rig()
        r.shelf.park(dragged(20, safariFrame))
        r.shelf.park(dragged(30, notesFrame))
        r.bridge.activate(30)
        #expect(r.shelf.count == 2, "still in the Dock: still parked")
        r.safari.minimized = false
        r.bridge.activate(20)
        #expect(r.shelf.parked.map(\.appName) == ["Notes"])
        #expect(r.island.taken.isEmpty && r.island.closed == 0, "opens nothing")
        r.notes.minimized = false
        r.bridge.activate(30)
        #expect(r.shelf.count == 0)
        #expect(!r.bridge.listening, "and nothing is heard once the shelf is empty")
    }

    /// The shelf open when its last window is taken back from the Dock: it
    /// closes, and gives the keys back.
    @Test func theShelfOpenClosesWhenItsLastWindowIsTakenBack() {
        let r = rig()
        r.shelf.park(dragged(20, safariFrame))
        r.shelf.islandShows(.parked, open: true)
        r.safari.minimized = false
        r.bridge.activate(20)
        #expect(r.island.closed == 1)
        #expect(!r.island.holdsKeys)
    }

    @Test func aWindowThatNoLongerAnswersIsDroppedWhenTheShelfIsShown() {
        let r = rig()
        r.shelf.park(dragged(20, safariFrame))
        r.shelf.park(dragged(30, notesFrame))
        r.safari.answers = false
        r.shelf.islandShows(.parked, open: true)
        #expect(r.shelf.parked.map(\.appName) == ["Notes"])
    }

    /// Taken back from the Dock by hand, a window is no longer parked.
    @Test func aWindowTakenBackFromTheDockIsDropped() {
        let r = rig()
        r.shelf.park(dragged(20, safariFrame))
        r.safari.minimized = false
        r.shelf.islandShows(.parked, open: true)
        #expect(r.shelf.parked.isEmpty)
        #expect(r.island.closed == 1, "an empty shelf closes its view")
        #expect(!r.island.holdsKeys)
    }

    @Test func aWindowGoneWhenPutBackIsDroppedAndNothingMoves() {
        let r = rig()
        r.shelf.park(dragged(20, safariFrame))
        r.safari.answers = false
        #expect(!r.shelf.putBack(0))
        #expect(r.shelf.parked.isEmpty)
        #expect(r.bridge.events == [.minimize(safariFrame)])
    }

    // MARK: - The view's keys

    @Test func showingTheShelfTakesTheKeysAndADigitPutsThatOneBack() throws {
        let r = rig()
        r.shelf.park(dragged(20, safariFrame))
        r.shelf.park(dragged(30, notesFrame))
        r.shelf.islandShows(.parked, open: true)
        #expect(r.island.holdsKeys)
        #expect(r.shelf.isShowing)
        let handle = try #require(r.island.handle)
        #expect(handle(SnapKeys.Key.digits[1], []))
        #expect(!r.notes.minimized && r.safari.minimized)
        #expect(handle(SnapKeys.Key.digits[5], []), "a digit with no window is taken, and does nothing")
        #expect(r.shelf.parked.count == 1)
    }

    @Test func returnPutsBackTheFirstAndTheLastOneClosesTheView() throws {
        let r = rig()
        r.shelf.park(dragged(20, safariFrame))
        r.shelf.islandShows(.parked, open: true)
        let handle = try #require(r.island.handle)
        #expect(handle(SnapKeys.Key.return, []))
        #expect(!r.safari.minimized)
        #expect(r.island.closed == 1)
        #expect(!r.island.holdsKeys)
    }

    @Test func escapeClosesAndGivesTheKeysBack() throws {
        let r = rig()
        r.shelf.park(dragged(20, safariFrame))
        r.shelf.islandShows(.parked, open: true)
        let handle = try #require(r.island.handle)
        #expect(handle(SnapKeys.Key.escape, []))
        #expect(r.island.closed == 1)
        #expect(!r.island.holdsKeys)
        #expect(r.safari.minimized, "closing puts nothing back")
    }

    @Test func anotherViewTakingTheIslandGivesTheKeysBack() {
        let r = rig()
        r.shelf.park(dragged(20, safariFrame))
        r.shelf.islandShows(.parked, open: true)
        r.shelf.islandShows(.parked, open: true)
        #expect(r.island.taken.count == 1, "shown once, taken once")
        r.shelf.islandShows(.inbox, open: true)
        #expect(!r.island.holdsKeys)
        #expect(!r.shelf.isShowing)
    }

    @Test func clickingAnotherAppClosesTheView() throws {
        let r = rig()
        r.shelf.park(dragged(20, safariFrame))
        r.shelf.islandShows(.parked, open: true)
        let lost = try #require(r.island.lost)
        lost()
        #expect(r.island.closed == 1)
        #expect(!r.island.holdsKeys)
    }

    // MARK: - Memory only

    /// A parked window is an Accessibility element and a frame, for as long
    /// as Luna runs: nothing about it is written anywhere.
    @Test(.tags(.serial)) func theShelfWritesNothing() {
        let before = Set(UserDefaults.standard.dictionaryRepresentation().keys)
        let r = rig()
        r.shelf.park(dragged(20, safariFrame))
        r.shelf.park(dragged(30, notesFrame))
        r.shelf.putBack(0)
        let after = Set(UserDefaults.standard.dictionaryRepresentation().keys)
        #expect(after.subtracting(before).filter { $0.localizedCaseInsensitiveContains("park") }.isEmpty)
        #expect(!LunaStore.shared.mainContext.hasChanges)
        // Nothing it holds could write: no defaults, no store.
        let held = Mirror(reflecting: r.shelf).children.map { String(describing: type(of: $0.value)) }
        #expect(!held.isEmpty)
        #expect(!held.contains { $0.contains("UserDefaults") || $0.contains("ModelContext") || $0.contains("LunaStore") })
    }
}
