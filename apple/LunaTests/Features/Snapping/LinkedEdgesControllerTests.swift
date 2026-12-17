import Testing
import AppKit
import CoreGraphics
@testable import Luna
import LunaCore
import LunaDesign

/// Linked edges, live on fakes: two windows placed side by side within 30
/// seconds share an edge, and resizing one from that edge carries the
/// other. Dragging one away, closing it or quitting its app ends the link,
/// and the observers go with the last one.
@MainActor
@Suite(.serialized)
struct LinkedEdgesControllerTests {

    /// A 14-inch MacBook Pro below its menu bar: 1512 × 944.
    private let leftHalf = CGRect(x: 0, y: 38, width: 756, height: 944)
    private let rightHalf = CGRect(x: 756, y: 38, width: 756, height: 944)

    private struct Rig {
        let links: LinkedEdgesController
        let watch: FakeWindowWatch
        let clock: Box<TimeInterval>
    }

    private func make() -> Rig {
        let watch = FakeWindowWatch()
        let clock = Box<TimeInterval>(1_000)
        return Rig(links: LinkedEdgesController(watch: watch, now: { clock.value }), watch: watch, clock: clock)
    }

    private func dragged(_ pid: pid_t, _ number: CGWindowID, _ frame: CGRect) -> DraggedWindow {
        DraggedWindow(id: Int(pid), frame: frame, windowID: number)
    }

    /// Two windows in two apps, placed left and right: linked.
    private func linkedPair() -> (Rig, FakeWindowWatch.Window, FakeWindowWatch.Window) {
        let rig = make()
        let a = rig.watch.add(pid: 1, leftHalf)
        let b = rig.watch.add(pid: 2, rightHalf)
        rig.links.placed(dragged(1, 11, leftHalf))
        rig.clock.value += 10
        rig.links.placed(dragged(2, 22, rightHalf))
        return (rig, a, b)
    }

    // MARK: - Linking

    @Test func twoSnapsWithinThirtySecondsThatShareAnEdgeLink() {
        let (rig, _, _) = linkedPair()
        #expect(rig.links.links.map { [$0.a.windowID, $0.b.windowID] } == [[22, 11]])
        // One observer per app, for exactly what a link needs.
        #expect(rig.watch.live(1).count == 1 && rig.watch.live(2).count == 1)
        #expect(rig.watch.live(1).first?.notifications == [kAXWindowMovedNotification, kAXWindowResizedNotification,
                                                            kAXUIElementDestroyedNotification])
        #expect(rig.watch.liveCount == 3, "and the workspace, for an app quitting")
    }

    @Test func snapsMoreThanThirtySecondsApartDoNotLink() {
        let rig = make()
        rig.watch.add(pid: 1, leftHalf)
        rig.watch.add(pid: 2, rightHalf)
        rig.links.placed(dragged(1, 11, leftHalf))
        rig.clock.value += 31
        rig.links.placed(dragged(2, 22, rightHalf))
        #expect(rig.links.links.isEmpty)
        #expect(rig.watch.liveCount == 0, "nothing followed")
    }

    @Test func windowsThatShareNoEdgeDoNotLink() {
        let rig = make()
        let leftThird = CGRect(x: 0, y: 38, width: 504, height: 944)
        let rightThird = CGRect(x: 1008, y: 38, width: 504, height: 944)
        rig.watch.add(pid: 1, leftThird)
        rig.watch.add(pid: 2, rightThird)
        rig.links.placed(dragged(1, 11, leftThird))
        rig.links.placed(dragged(2, 22, rightThird))
        #expect(rig.links.links.isEmpty)
        #expect(rig.watch.liveCount == 0)
    }

    @Test func aWindowAccessibilityCannotFindIsNotLinked() {
        let rig = make()
        rig.watch.add(pid: 1, leftHalf)
        rig.links.placed(dragged(1, 11, leftHalf))
        rig.links.placed(dragged(2, 22, rightHalf))
        #expect(rig.links.links.isEmpty)
        #expect(rig.watch.liveCount == 0)
    }

    /// Three windows, two apps: three links, and still one observer an app.
    @Test func oneObserverPerAppHoweverManyLinks() {
        let rig = make()
        let topRight = CGRect(x: 756, y: 38, width: 756, height: 472)
        let bottomRight = CGRect(x: 756, y: 510, width: 756, height: 472)
        rig.watch.add(pid: 1, leftHalf)
        rig.watch.add(pid: 2, topRight)
        rig.watch.add(pid: 1, bottomRight)
        rig.links.placed(dragged(1, 11, leftHalf))
        rig.links.placed(dragged(2, 22, topRight))
        rig.links.placed(dragged(1, 12, bottomRight))
        #expect(rig.links.links.count == 3)
        #expect(rig.watch.live(1).count == 1 && rig.watch.live(2).count == 1)
    }

    /// With snapping's gap at 8, halves placed 8 apart link, and resizing
    /// one keeps the other 8 away rather than closing the gap.
    @Test func withAGapTheHalvesLinkAndTheGapStays() {
        let rig = make()
        rig.links.gap = { 8 }
        let left = CGRect(x: 4, y: 42, width: 748, height: 936)
        let right = CGRect(x: 760, y: 42, width: 748, height: 936)
        let a = rig.watch.add(pid: 1, left)
        let b = rig.watch.add(pid: 2, right)
        rig.links.placed(dragged(1, 11, left))
        rig.links.placed(dragged(2, 22, right))
        #expect(rig.links.links.count == 1)
        rig.clock.value += 5
        rig.watch.user(a, to: CGRect(x: 4, y: 42, width: 848, height: 936))
        #expect(b.frame == CGRect(x: 860, y: 42, width: 648, height: 936))
    }

    /// Snapping turned off: every link and every observer goes at once,
    /// and turned on again, windows placed side by side link as before.
    @Test func stoppingLetsGoOfEveryLinkAndObserver() {
        let (rig, _, _) = linkedPair()
        rig.links.stop()
        #expect(rig.links.links.isEmpty)
        #expect(rig.watch.liveCount == 0, "no observer, not even the workspace's")
        rig.links.placed(dragged(1, 11, leftHalf))
        rig.links.placed(dragged(2, 22, rightHalf))
        #expect(rig.links.links.count == 1)
    }

    // MARK: - Following

    @Test func resizingTheSharedEdgeCarriesThePartner() {
        let (rig, a, b) = linkedPair()
        rig.clock.value += 5
        rig.watch.user(a, to: CGRect(x: 0, y: 38, width: 856, height: 944))
        #expect(b.frame == CGRect(x: 856, y: 38, width: 656, height: 944))
        #expect(rig.watch.sets.count == 1)
        #expect(rig.links.links.count == 1, "still linked")
    }

    /// The partner's own notifications for the move Luna made are its echo,
    /// not the user: they move nothing back.
    @Test func itsOwnMoveIsIgnored() {
        let (rig, a, b) = linkedPair()
        rig.watch.user(a, to: CGRect(x: 0, y: 38, width: 856, height: 944))
        rig.clock.value += 0.1
        rig.watch.say(kAXWindowMovedNotification, b)
        rig.watch.say(kAXWindowResizedNotification, b)
        #expect(rig.watch.sets.count == 1, "only the partner was moved")
        #expect(a.frame == CGRect(x: 0, y: 38, width: 856, height: 944))
    }

    /// Past 300 ms the partner moving is the user, and the first follows.
    @Test func afterItsEchoThePartnerLeadsToo() {
        let (rig, a, b) = linkedPair()
        rig.watch.user(a, to: CGRect(x: 0, y: 38, width: 856, height: 944))
        rig.clock.value += 0.5
        rig.watch.user(b, to: CGRect(x: 900, y: 38, width: 612, height: 944))
        #expect(a.frame == CGRect(x: 0, y: 38, width: 900, height: 944))
    }

    // MARK: - Unlinking

    @Test func draggingAWindowAwayUnlinks() {
        let (rig, a, b) = linkedPair()
        rig.watch.user(a, to: CGRect(x: 100, y: 100, width: 756, height: 944))
        #expect(rig.links.links.isEmpty)
        #expect(rig.watch.sets.isEmpty && b.frame == rightHalf, "the partner stays")
        #expect(rig.watch.liveCount == 0, "the observers go with the last link")
    }

    /// A window closing is said by the window itself, not its app: each
    /// linked window is asked to say it.
    @Test func eachLinkedWindowIsAskedToSayItCloses() {
        let (rig, a, b) = linkedPair()
        #expect(rig.watch.live(1).first?.watches(a, kAXUIElementDestroyedNotification) == true)
        #expect(rig.watch.live(2).first?.watches(b, kAXUIElementDestroyedNotification) == true)
    }

    /// Dragged out of its links, a window is no longer listened to for
    /// closing, while its app's other window still is.
    @Test func aWindowUnlinkedStopsBeingHeardClosing() {
        let rig = make()
        let topRight = CGRect(x: 756, y: 38, width: 756, height: 472)
        let bottomRight = CGRect(x: 756, y: 510, width: 756, height: 472)
        let a = rig.watch.add(pid: 1, leftHalf)
        rig.watch.add(pid: 2, topRight)
        let c = rig.watch.add(pid: 1, bottomRight)
        rig.links.placed(dragged(1, 11, leftHalf))
        rig.links.placed(dragged(2, 22, topRight))
        rig.links.placed(dragged(1, 12, bottomRight))
        rig.clock.value += 5
        rig.watch.user(c, to: CGRect(x: 300, y: 300, width: 756, height: 472))
        #expect(rig.links.links.map { [$0.a.windowID, $0.b.windowID] } == [[22, 11]])
        let token = rig.watch.live(1).first
        #expect(token?.watches(a, kAXUIElementDestroyedNotification) == true)
        #expect(token?.watches(c, kAXUIElementDestroyedNotification) == false)
        rig.watch.close(c)
        #expect(rig.links.links.count == 1, "its closing is nothing to the link left")
    }

    @Test func closingAWindowUnlinks() {
        let (rig, a, _) = linkedPair()
        rig.watch.close(a)
        #expect(rig.links.links.isEmpty)
        #expect(rig.watch.liveCount == 0)
    }

    /// A linked window closing is said on, by the key its frames are
    /// remembered by: restore and undo forget it.
    @Test func aLinkedWindowClosingIsSaidOn() {
        let (rig, a, _) = linkedPair()
        let closed = Box<[WindowKey]>([])
        rig.links.onClosed = { closed.value.append($0) }
        rig.watch.close(a)
        #expect(closed.value == [.window(11)])
    }

    @Test func quittingAnAppUnlinks() {
        let (rig, _, _) = linkedPair()
        rig.watch.quit(2)
        #expect(rig.links.links.isEmpty)
        #expect(rig.watch.liveCount == 0)
    }

    @Test func anAppsObserverGoesWithItsLastLink() {
        let rig = make()
        let topRight = CGRect(x: 756, y: 38, width: 756, height: 472)
        let bottomRight = CGRect(x: 756, y: 510, width: 756, height: 472)
        rig.watch.add(pid: 1, leftHalf)
        rig.watch.add(pid: 2, topRight)
        let c = rig.watch.add(pid: 1, bottomRight)
        rig.links.placed(dragged(1, 11, leftHalf))
        rig.links.placed(dragged(2, 22, topRight))
        rig.links.placed(dragged(1, 12, bottomRight))

        rig.watch.quit(2)
        #expect(rig.links.links.map { [$0.a.windowID, $0.b.windowID] } == [[12, 11]])
        #expect(rig.watch.live(2).isEmpty && rig.watch.live(1).count == 1)

        rig.watch.close(c)
        #expect(rig.links.links.isEmpty)
        #expect(rig.watch.liveCount == 0)
    }

    /// A window known without its number — caught focused — snapped
    /// somewhere else, then linked anew: it is linked where it is now, not
    /// where it was, and its old link it no longer fits goes.
    @Test func aWindowLinkedAgainIsLinkedWhereItIsNow() {
        let rig = make()
        let leftThird = CGRect(x: 0, y: 38, width: 504, height: 944)
        let rightTwoThirds = CGRect(x: 504, y: 38, width: 1008, height: 944)
        let a = rig.watch.add(pid: 1, leftHalf)
        rig.watch.add(pid: 2, rightHalf)
        let c = rig.watch.add(pid: 3, rightTwoThirds)
        rig.links.placed(DraggedWindow(id: 1, frame: leftHalf))
        rig.links.placed(dragged(2, 22, rightHalf))
        #expect(rig.links.links.count == 1)

        a.frame = leftThird
        rig.links.placed(DraggedWindow(id: 1, frame: leftThird))
        rig.links.placed(dragged(3, 33, rightTwoThirds))
        #expect(rig.links.links.map { [$0.a.windowID, $0.b.windowID] } == [[33, nil]], "with C only")
        #expect(rig.links.links.first?.b.frame == leftThird)

        rig.clock.value += 5
        rig.watch.user(a, to: CGRect(x: 0, y: 38, width: 604, height: 944))
        #expect(c.frame == CGRect(x: 604, y: 38, width: 908, height: 944), "the shared edge carried")
    }

    /// A window snapped somewhere else drops the links it no longer fits.
    @Test func snappingAWindowElsewhereDropsItsOldLink() {
        let (rig, _, b) = linkedPair()
        let topLeft = CGRect(x: 0, y: 38, width: 756, height: 472)
        b.frame = topLeft
        rig.links.placed(dragged(2, 22, topLeft))
        #expect(rig.links.links.isEmpty)
        #expect(rig.watch.liveCount == 0)
    }
}
