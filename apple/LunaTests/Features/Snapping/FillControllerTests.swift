import Testing
import LunaDesign
import AppKit
import CoreGraphics
@testable import Luna
import LunaCore
@testable import BuddyEngine

/// Fill the rest, end to end on fakes: a snap that leaves space offers the
/// other windows on that screen, a key or a click puts one in the gap and
/// the next gap follows, and esc or six quiet seconds close it — giving the
/// keys back, clearing the footprint and folding the island.
@MainActor
@Suite(.serialized)
struct FillControllerTests {

    /// A 14-inch MacBook Pro below its menu bar: 1512 × 944.
    private let usable = CGRect(x: 0, y: 38, width: 1512, height: 944)

    private let leftTwoThirds = GridFrame(col: 0, row: 0, cols: 16, rows: 12)
    private let centerThird = GridFrame(col: 8, row: 0, cols: 8, rows: 12)

    /// Xcode, just snapped to the left two thirds.
    private var xcode: DraggedWindow {
        DraggedWindow(id: 10, frame: CGRect(x: 0, y: 38, width: 1008, height: 944), windowID: 100)
    }

    /// Front to back, as the window server lists them: Xcode itself, then
    /// the windows that could fill the gap.
    private var listed: [CandidateWindow] {
        [
            CandidateWindow(pid: 10, windowID: 100, bundleId: "com.apple.dt.Xcode", ownerName: "Xcode",
                            bounds: CGRect(x: 0, y: 38, width: 1008, height: 944), layer: 0),
            CandidateWindow(pid: 20, windowID: 200, bundleId: "com.apple.Safari", ownerName: "Safari",
                            bounds: CGRect(x: 200, y: 100, width: 900, height: 700), layer: 0),
            CandidateWindow(pid: 30, windowID: 300, bundleId: "com.apple.Terminal", ownerName: "Terminal",
                            bounds: CGRect(x: 400, y: 300, width: 600, height: 400), layer: 0),
            CandidateWindow(pid: 40, windowID: 400, bundleId: "com.apple.Notes", ownerName: "Notes",
                            bounds: CGRect(x: 700, y: 200, width: 500, height: 500), layer: 0),
            CandidateWindow(pid: 20, windowID: 201, bundleId: "com.apple.Safari", ownerName: "Safari",
                            bounds: CGRect(x: 300, y: 150, width: 900, height: 700), layer: 0),
        ]
    }

    /// What the island was asked to do.
    @MainActor final class Island {
        var opened = 0
        var closed = 0
        var taken: [Int] = []
        var released: [Int] = []
        var handle: (@MainActor (UInt16, NSEvent.ModifierFlags) -> Bool)?
        var lost: (@MainActor () -> Void)?
        var footprints: [CGRect?] = []
        /// Whether the island is free for an offer.
        var free = true

        var hooks: FillController.Island {
            FillController.Island(
                open: { self.opened += 1 },
                close: { self.closed += 1 },
                takeKeys: { handle, lost in
                    self.handle = handle
                    self.lost = lost
                    let token = self.taken.count + 1
                    self.taken.append(token)
                    return token
                },
                releaseKeys: { self.released.append($0) },
                mayOffer: { self.free })
        }

        /// Whether the keys taken last are still held.
        var holdsKeys: Bool { taken.last.map { !released.contains($0) } ?? false }
    }

    private struct Rig {
        let fill: FillController
        let island: Island
        let moves: Box<[(Int, CGRect)]>
        let sleeper: ManualSleeper
    }

    private func make(_ windows: [CandidateWindow]? = nil, refuses: Set<Int> = []) -> Rig {
        let moves = Box<[(Int, CGRect)]>([])
        let controller = SnapController(
            mover: { window, target in
                if refuses.contains(window.id) { return .failure(.init("refused")) }
                moves.value.append((window.id, target))
                return .success(target)
            },
            displays: { [self.usable] })
        let coordinator = SnapCoordinator(controller: controller, focusedWindow: { nil })
        let island = Island()
        let sleeper = ManualSleeper()
        let all = windows ?? listed
        let fill = FillController(
            candidates: { all },
            displays: { [self.usable] },
            rect: { frame, window, screen in controller.rect(for: frame, of: window, display: screen) },
            apply: { rect, window in coordinator.apply(rect: rect, to: window) },
            island: island.hooks,
            footprint: { island.footprints.append($0) },
            sleep: { await sleeper.sleep($0) })
        return Rig(fill: fill, island: island, moves: moves, sleeper: sleeper)
    }

    // MARK: - When it opens

    @Test func aSnapThatLeavesSpaceOffersTheOtherWindows() throws {
        let rig = make()
        rig.fill.offer(after: xcode, frame: leftTwoThirds, screen: 0, keyed: true)

        let offer = try #require(rig.fill.current)
        #expect(rig.island.opened == 1)
        #expect(rig.island.holdsKeys, "1–4 and esc come through the island's keys")
        #expect(offer.placed == "Left Two Thirds")
        // The right third of 1512 × 944.
        #expect(offer.gap.rect == CGRect(x: 1008, y: 38, width: 504, height: 944))
        #expect(offer.gap.name == "the right third")
        #expect(offer.candidates.map(\.name) == ["Safari", "Terminal", "Notes", "Safari 2"])
        #expect(!offer.candidates.contains { $0.window.windowID == 100 }, "never the window just snapped")
        #expect(SnapFillView.header(offer) == .init(title: "Left Two Thirds", detail: "Fill the right third · 504 × 944"))
        #expect(rig.fill.isOpen)
    }

    /// After a shortcut or a drop the user's next key is for their app: Fill
    /// opens to be clicked, takes no keys, and says so.
    @Test func anOfferAfterAShortcutOrADropIsClickedAndTakesNoKeys() throws {
        let rig = make()
        rig.fill.offer(after: xcode, frame: leftTwoThirds, screen: 0)

        let offer = try #require(rig.fill.current)
        #expect(rig.island.opened == 1)
        #expect(rig.island.taken.isEmpty, "the app in front keeps the keyboard")
        #expect(!offer.keyed)
        #expect(SnapFillView.header(offer).detail == "Click a window to fill the right third · 504 × 944")
        rig.fill.choose(1)
        #expect(rig.moves.value.map(\.0) == [30], "a click still fills the gap")
    }

    /// A keyed offer replaced by a clickable one gives the keys back, and the
    /// other way round takes them.
    @Test func aSecondSnapTakesOrGivesBackTheKeysAsItCame() {
        let rig = make()
        rig.fill.offer(after: xcode, frame: leftTwoThirds, screen: 0, keyed: true)
        #expect(rig.island.holdsKeys)
        rig.fill.offer(after: xcode, frame: centerThird, screen: 0)
        #expect(rig.fill.isOpen)
        #expect(!rig.island.holdsKeys, "a shortcut's snap leaves the keys with the app")
        rig.fill.offer(after: xcode, frame: leftTwoThirds, screen: 0, keyed: true)
        #expect(rig.island.holdsKeys)
        #expect(rig.island.taken.count == 2)
    }

    /// An approval or a question waiting, or a view the user opened for
    /// something else: the snap happens, and Fill keeps out of the way.
    @Test func aBusyIslandIsOfferedNothing() {
        let rig = make()
        rig.island.free = false
        rig.fill.offer(after: xcode, frame: leftTwoThirds, screen: 0, keyed: true)
        #expect(rig.fill.current == nil)
        #expect(rig.island.opened == 0 && rig.island.taken.isEmpty)
    }

    /// When the island is free for Fill: nothing waiting on the user, and
    /// either closed or showing what snapping opened.
    @Test func theIslandIsFreeForFillOnlyWithNothingWaitingAndNothingElseOpen() {
        func free(_ view: IslandView, open: Bool, approval: Bool = false, question: Bool = false) -> Bool {
            FillController.mayOffer(view: view, open: open, approvalPending: approval, questionPending: question)
        }
        #expect(free(.overview, open: false))
        #expect(free(.snapping, open: true), "a drop on the palette")
        #expect(free(.snapFill, open: true), "a second snap replaces the offer")
        #expect(free(.parked, open: true))
        #expect(!free(.prompt, open: true), "the chat the user opened")
        #expect(!free(.write, open: true))
        #expect(!free(.overview, open: true), "Home, opened by hand")
        #expect(!free(.inbox, open: true))
        #expect(!free(.overview, open: false, approval: true), "an approval waiting, island closed")
        #expect(!free(.snapping, open: true, question: true))
    }

    @Test func aSnapThatFillsTheScreenOffersNothing() {
        let rig = make()
        rig.fill.offer(after: xcode, frame: GridFrame(col: 0, row: 0, cols: 24, rows: 12), screen: 0, keyed: true)
        #expect(rig.fill.current == nil)
        #expect(rig.island.opened == 0 && rig.island.taken.isEmpty)
    }

    @Test func noOtherWindowsOffersNothing() {
        let rig = make([listed[0]])
        rig.fill.offer(after: xcode, frame: leftTwoThirds, screen: 0, keyed: true)
        #expect(rig.fill.current == nil)
        #expect(rig.island.opened == 0)
    }

    /// A focused window caught without its number is still left out, by its
    /// app and where it landed.
    @Test func theSnappedWindowIsLeftOutWithoutItsNumber() throws {
        let rig = make()
        var unnumbered = xcode
        unnumbered.windowID = nil
        rig.fill.offer(after: unnumbered, frame: leftTwoThirds, screen: 0, keyed: true)
        let names = try #require(rig.fill.current).candidates.map(\.name)
        #expect(names == ["Safari", "Terminal", "Notes", "Safari 2"])
    }

    @Test func aCustomFrameIsYourSizeAndAGapOffTheCatalogueIsTheRest() throws {
        let rig = make()
        // Columns 0–9: the rest is columns 10–24, no size of the catalogue.
        rig.fill.offer(after: xcode, frame: GridFrame(col: 0, row: 0, cols: 10, rows: 12), screen: 0, keyed: true)
        let offer = try #require(rig.fill.current)
        #expect(offer.placed == "Your size")
        #expect(offer.gap.name == "the rest")
        #expect(SnapFillView.header(offer).detail == "Fill the rest · 882 × 944")
    }

    // MARK: - Choosing

    @Test func keyTwoPutsTheSecondWindowInTheGap() {
        let rig = make()
        rig.fill.offer(after: xcode, frame: leftTwoThirds, screen: 0, keyed: true)
        let taken = rig.island.handle?(SnapKeys.Key.digits[1], [])
        #expect(taken == true)
        #expect(rig.moves.value.map(\.0) == [30], "Terminal, the second chip")
        #expect(rig.moves.value.first?.1 == CGRect(x: 1008, y: 38, width: 504, height: 944))
        // The only gap is filled: it closes.
        #expect(rig.fill.current == nil)
        #expect(!rig.island.holdsKeys && rig.island.closed == 1)
    }

    @Test func theNextGapFollowsWithoutTheWindowsAlreadyPlaced() throws {
        let rig = make()
        rig.fill.offer(after: DraggedWindow(id: 10, frame: CGRect(x: 504, y: 38, width: 504, height: 944), windowID: 100),
                       frame: centerThird, screen: 0, keyed: true)
        #expect(rig.fill.current?.gap.name == "the left third")
        rig.fill.choose(0)
        #expect(rig.moves.value.map(\.0) == [20])
        #expect(rig.moves.value.last?.1 == CGRect(x: 0, y: 38, width: 504, height: 944))

        let next = try #require(rig.fill.current)
        #expect(next.gap.name == "the right third")
        #expect(next.gap.rect == CGRect(x: 1008, y: 38, width: 504, height: 944))
        #expect(next.candidates.map(\.window.windowID) == [300, 400, 201], "Safari's front window is placed")
        #expect(next.placed == "Center Third", "the header still says what was snapped")

        rig.fill.choose(0)
        #expect(rig.moves.value.map(\.0) == [20, 30])
        #expect(rig.fill.current == nil, "both gaps filled")
    }

    @Test func aWindowThatRefusesStaysOutAndTheGapStays() throws {
        let rig = make(refuses: [20])
        rig.fill.offer(after: xcode, frame: leftTwoThirds, screen: 0, keyed: true)
        rig.fill.choose(0)
        let offer = try #require(rig.fill.current)
        #expect(offer.gap.name == "the right third")
        #expect(offer.candidates.map(\.window.windowID) == [300, 400, 201])
    }

    @Test func aKeyPastTheChipsDoesNothing() {
        let rig = make([listed[0], listed[1]])
        rig.fill.offer(after: xcode, frame: leftTwoThirds, screen: 0, keyed: true)
        #expect(rig.island.handle?(SnapKeys.Key.digits[3], []) == true)
        #expect(rig.moves.value.isEmpty)
        #expect(rig.fill.isOpen)
    }

    @Test func theArrowsFocusAChipAndReturnPutsItThere() {
        let rig = make()
        rig.fill.offer(after: xcode, frame: leftTwoThirds, screen: 0, keyed: true)
        _ = rig.island.handle?(SnapKeys.Key.right, [])
        _ = rig.island.handle?(SnapKeys.Key.right, [])
        #expect(rig.fill.focused == 1)
        #expect(rig.island.footprints.last == CGRect(x: 1008, y: 38, width: 504, height: 944))
        _ = rig.island.handle?(SnapKeys.Key.return, [])
        #expect(rig.moves.value.map(\.0) == [30])
    }

    // MARK: - The footprint

    @Test func aHoveredChipShowsTheGapAndLeavingHidesIt() {
        let rig = make()
        rig.fill.offer(after: xcode, frame: leftTwoThirds, screen: 0, keyed: true)
        #expect(rig.island.footprints.isEmpty, "nothing until a chip is pointed at")
        rig.fill.hover(2, true)
        #expect(rig.island.footprints.last == CGRect(x: 1008, y: 38, width: 504, height: 944))
        // Onto the next chip: its enter may come before the last one's exit.
        rig.fill.hover(3, true)
        rig.fill.hover(2, false)
        #expect(rig.fill.focused == 3)
        rig.fill.hover(3, false)
        #expect(rig.fill.focused == nil)
        #expect(rig.island.footprints.last == .some(nil))
    }

    // MARK: - Closing

    @Test func escClosesAndGivesEverythingBack() {
        let rig = make()
        rig.fill.offer(after: xcode, frame: leftTwoThirds, screen: 0, keyed: true)
        rig.fill.hover(0, true)
        #expect(rig.island.handle?(SnapKeys.Key.escape, []) == true)
        #expect(rig.fill.current == nil && !rig.fill.isOpen)
        #expect(!rig.island.holdsKeys)
        #expect(rig.island.closed == 1)
        #expect(rig.island.footprints.last == .some(nil))
        #expect(rig.moves.value.isEmpty)
    }

    /// Typing meant for another app is not Fill's: it closes rather than
    /// eat every key for six seconds.
    @Test func anyOtherKeyCloses() {
        let rig = make()
        rig.fill.offer(after: xcode, frame: leftTwoThirds, screen: 0, keyed: true)
        #expect(rig.island.handle?(0, []) == true)   // A
        #expect(rig.fill.current == nil)
        #expect(!rig.island.holdsKeys)
    }

    /// ⌘2 is a shortcut for the app, not chip 2: a key with ⌘, ⌃, ⌥ or ⇧
    /// closes Fill and chooses nothing, whatever the key.
    @Test(arguments: [NSEvent.ModifierFlags.command, .control, .option, .shift])
    func aKeyWithAModifierClosesWithoutChoosing(_ held: NSEvent.ModifierFlags) {
        for key in [SnapKeys.Key.digits[1], SnapKeys.Key.right, SnapKeys.Key.return, SnapKeys.Key.escape] {
            let rig = make()
            rig.fill.offer(after: xcode, frame: leftTwoThirds, screen: 0, keyed: true)
            rig.fill.hover(0, true)
            #expect(rig.island.handle?(key, held) == true)
            #expect(rig.moves.value.isEmpty, "key \(key) with \(held) chose nothing")
            #expect(rig.fill.current == nil)
            #expect(!rig.island.holdsKeys)
        }
    }

    /// An arrow carries the numeric-pad and function flags: still bare.
    @Test func anArrowsOwnFlagsAreNotModifiers() {
        let rig = make()
        rig.fill.offer(after: xcode, frame: leftTwoThirds, screen: 0, keyed: true)
        _ = rig.island.handle?(SnapKeys.Key.right, [.numericPad, .function])
        #expect(rig.fill.focused == 0)
        #expect(rig.fill.isOpen)
    }

    @Test func sixSecondsWithNoInputClose() async {
        let rig = make()
        rig.fill.offer(after: xcode, frame: leftTwoThirds, screen: 0, keyed: true)
        await rig.sleeper.untilWaiting(1)
        #expect(rig.sleeper.asked == [.seconds(6)])
        rig.sleeper.fire()
        await rig.fill.idle?.value
        #expect(rig.fill.current == nil)
        #expect(!rig.island.holdsKeys && rig.island.closed == 1)
    }

    @Test func inputStartsTheSixSecondsAgain() async {
        let rig = make()
        rig.fill.offer(after: xcode, frame: leftTwoThirds, screen: 0, keyed: true)
        await rig.sleeper.untilWaiting(1)
        rig.fill.hover(1, true)
        await rig.sleeper.untilAsked(2)
        await rig.sleeper.untilWaiting(1)
        #expect(rig.fill.isOpen, "the first wait was cancelled, not run out")
        rig.sleeper.fire()
        await rig.fill.idle?.value
        #expect(!rig.fill.isOpen)
    }

    @Test func losingTheKeysCloses() {
        let rig = make()
        rig.fill.offer(after: xcode, frame: leftTwoThirds, screen: 0, keyed: true)
        rig.island.lost?()
        #expect(rig.fill.current == nil)
    }

    @Test func anotherViewTakingTheIslandCloses() {
        let rig = make()
        rig.fill.offer(after: xcode, frame: leftTwoThirds, screen: 0, keyed: true)
        rig.fill.islandShows(.snapFill, open: true)
        #expect(rig.fill.isOpen)
        rig.fill.islandShows(.inbox, open: true)
        #expect(!rig.fill.isOpen)
        #expect(!rig.island.holdsKeys)
    }

    @Test func aSecondSnapReplacesTheOffer() throws {
        let rig = make()
        rig.fill.offer(after: xcode, frame: leftTwoThirds, screen: 0, keyed: true)
        rig.fill.offer(after: DraggedWindow(id: 10, frame: CGRect(x: 0, y: 38, width: 756, height: 944), windowID: 100),
                       frame: GridFrame(col: 0, row: 0, cols: 12, rows: 12), screen: 0, keyed: true)
        let offer = try #require(rig.fill.current)
        #expect(offer.placed == "Left Half")
        #expect(offer.gap.name == "the right half")
        #expect(rig.island.holdsKeys)
    }

    // MARK: - Linking

    @Test func aPlacedWindowIsHandedOnWhereItLanded() {
        let rig = make()
        let placed = Box<[DraggedWindow]>([])
        rig.fill.onPlaced = { placed.value.append($0) }
        rig.fill.offer(after: xcode, frame: leftTwoThirds, screen: 0, keyed: true)
        rig.fill.choose(1)
        #expect(placed.value == [DraggedWindow(id: 30, frame: CGRect(x: 1008, y: 38, width: 504, height: 944), windowID: 300)])
    }
}

/// A sleep that ends when the test says so, or at once when its task is
/// cancelled — the way `Task.sleep` ends.
@MainActor
final class ManualSleeper {
    private(set) var asked: [Duration] = []
    private var waiting: [(id: Int, resume: CheckedContinuation<Void, Never>)] = []
    private var next = 0

    var waitingCount: Int { waiting.count }

    func sleep(_ duration: Duration) async {
        asked.append(duration)
        next += 1
        let id = next
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                waiting.append((id, continuation))
            }
        } onCancel: {
            Task { @MainActor in self.end(id) }
        }
    }

    /// Ends every sleep under way.
    func fire() {
        let all = waiting
        waiting = []
        all.forEach { $0.resume.resume() }
    }

    private func end(_ id: Int) {
        guard let i = waiting.firstIndex(where: { $0.id == id }) else { return }
        waiting.remove(at: i).resume.resume()
    }

    /// Lets the main actor run until `count` sleeps are under way.
    func untilWaiting(_ count: Int) async {
        for _ in 0..<200 where waiting.count != count { await Task.yield() }
    }

    /// Lets the main actor run until `count` sleeps have been asked for.
    func untilAsked(_ count: Int) async {
        for _ in 0..<200 where asked.count < count { await Task.yield() }
    }
}
