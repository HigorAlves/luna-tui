import Foundation
import CoreGraphics

/// The window a drag is carrying.
struct DraggedWindow: Equatable, Sendable {
    /// Identity that survives the window moving — a pid in production, anything
    /// stable in tests.
    var id: Int
    /// Where it is, y-down from the top of the primary screen: the space the
    /// window server lists it in and Accessibility moves it in — never
    /// AppKit's y-up. `SnapController` remembers this frame and hands it back
    /// to Accessibility unconverted (`DesktopSpace`).
    var frame: CGRect
    /// The window server's number for it, when it was picked up off the screen:
    /// what a drag follows it by. A pid cannot tell one app's windows apart.
    var windowID: CGWindowID?

    /// What restore, undo and a repeated shortcut remember this window by.
    var key: WindowKey {
        if let windowID, windowID != kCGNullWindowID { .window(windowID) } else { .app(id) }
    }
}

/// A window, as the frames snapping remembers are kept by: its window-server
/// number when it is known, its app's pid when it is not. Keyed by the pid
/// alone, two windows of one app shared one history — restoring one sent it
/// to the other's original, and undo walked back the other's moves.
enum WindowKey: Hashable, Sendable {
    case window(CGWindowID)
    /// No number known: the app stands in for its window.
    case app(Int)
}

/// The drag lifecycle: notice a window being dragged, open the palette when it
/// reaches the notch, follow what the pointer is over on it, and say what the
/// release meant.
///
/// Every input arrives through `mouseDown` / `mouseDragged` / `mouseUp`, which
/// in production are fed by the global `NSEvent` monitors and the 60 Hz poll
/// loop. They cannot come from SwiftUI: while another app's window is being
/// dragged, that app owns the mouse and Luna's panel is `ignoresMouseEvents`, so
/// a SwiftUI gesture would never fire. `IslandWindowController`'s existing
/// attach-drag already works exactly this way.
///
/// What the pointer is over comes from `SnapPaletteGeometry`, the constants
/// the palette is drawn from: a card's zone, the ⇧ grid, a display chip, or
/// the buddy on the rail.
@Observable
@MainActor
final class SnapSession {

    enum Phase: Equatable {
        /// Nothing happening.
        case idle
        /// The button is down over a window, but nothing has moved yet — this is
        /// not a drag until the window itself moves.
        case tracking
        /// A real window drag is under way.
        case armed
        /// Armed, and the cursor is in the notch: the palette is open.
        case presenting
    }

    /// What a release over the palette asks for. The session never touches a
    /// window; `SnapService` hands this to the coordinator.
    enum Release: Equatable, Sendable {
        /// A zone's frame, or the grid's selection, on this display (an index
        /// in `DesktopSpace.usableAreas`), or the window's own when nil.
        case frame(GridFrame, display: Int?)
        /// Dropped on the buddy: park the window in the notch.
        case park
    }

    private(set) var phase: Phase = .idle
    /// What the cursor is over on the palette, or nil. Only meaningful while
    /// presenting.
    private(set) var hovered: SnapTarget?
    /// ⇧ is held: the palette shows the 12 × 6 grid instead of the cards.
    private(set) var showsGrid = false
    /// The grid's selection, from the cell under the pointer when ⇧ was first
    /// seen to the one under it now, on the 24 × 12 grid.
    private(set) var gridSelection: GridFrame?
    /// The display the zones apply to, chosen by resting on its chip; nil for
    /// the window's own.
    private(set) var targetDisplay: Int?
    /// The window being dragged, from the moment it is picked up: what the
    /// footprint is drawn for.
    private(set) var window: DraggedWindow?

    var isPresenting: Bool { phase == .presenting }

    /// Fired on a release that means something; never for a release over
    /// nothing.
    @ObservationIgnored var onRelease: ((Release, DraggedWindow) -> Void)?

    // MARK: - Injected environment

    /// The window under a screen point, if any. In production this copies the
    /// window server's whole list, so it is asked once, at mouse-down. The
    /// point is the pointer's, in AppKit's space like the notch and the zones;
    /// the window's frame is not (`DraggedWindow.frame`).
    typealias Probe = @MainActor (CGPoint) -> DraggedWindow?
    /// Where a window already picked up is now, in the space of its frame, or
    /// nil once it is gone.
    typealias Tracker = @MainActor (DraggedWindow) -> CGRect?

    private let probe: Probe
    private let track: Tracker
    private let notchRect: @MainActor () -> CGRect
    private let cards: @MainActor () -> [PaletteCard]
    private let displays: @MainActor () -> Int
    private let shiftDown: @MainActor () -> Bool
    private let now: @MainActor () -> TimeInterval

    /// - Parameters:
    ///   - notchRect: the island as it is now, y-up: the open island while presenting.
    ///   - cards: the eight cards the palette shows, `PaletteSlots.resolved`.
    ///   - displays: how many displays there are; chips show only with two or more.
    ///   - shiftDown: whether ⇧ is held, read on each tick of the drag.
    init(probe: @escaping Probe,
         track: @escaping Tracker,
         notchRect: @escaping @MainActor () -> CGRect,
         cards: @escaping @MainActor () -> [PaletteCard] = { PaletteSlots.default.resolved(layouts: []) },
         displays: @escaping @MainActor () -> Int = { 1 },
         shiftDown: @escaping @MainActor () -> Bool = { false },
         now: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.probe = probe
        self.track = track
        self.notchRect = notchRect
        self.cards = cards
        self.displays = displays
        self.shiftDown = shiftDown
        self.now = now
    }

    // MARK: - State

    @ObservationIgnored private var originAtDown: CGPoint?
    @ObservationIgnored private var lastTrack: TimeInterval?
    /// Where the ⇧ sweep started; nil until ⇧ is seen with the pointer on the grid.
    @ObservationIgnored private var anchor: GridCell?
    /// The chip the pointer is resting on, and since when.
    @ObservationIgnored private var chip: (index: Int, since: TimeInterval)?

    /// How often a held button asks where its window is. Most drags are not a
    /// window's — selecting text, a slider — and each of those asked on every
    /// tick for as long as it lasted. A window drag is still noticed within a
    /// tenth of a second, long before it can reach the notch.
    private let trackInterval: TimeInterval = 0.1

    /// How far a window must actually move before this counts as a drag. Two
    /// points of slop: a click that nudges a window by a pixel is still a click.
    private let dragSlop: CGFloat = 3

    /// How long the pointer rests on a display chip before the zones apply to
    /// that display: long enough that passing over one on the way to a card
    /// does not choose it.
    static let chipDwell: TimeInterval = 0.4

    // MARK: - Input

    func mouseDown(at point: CGPoint) {
        guard let window = probe(point) else {
            reset()
            return
        }
        set(\.window, window)
        originAtDown = window.frame.origin
        lastTrack = nil
        set(\.phase, .tracking)
    }

    func mouseDragged(at point: CGPoint) {
        guard phase != .idle else { return }

        // Arming is the load-bearing rule: a drag exists only when a window has
        // actually moved. Watching the pointer alone would open the palette
        // every time the cursor crossed the notch.
        if phase == .tracking {
            guard let start = originAtDown, let picked = window else { return }
            let time = now()
            if let last = lastTrack, time - last < trackInterval { return }
            lastTrack = time
            // Only the window picked up at mouse-down counts, so it is asked
            // for by itself. Probing under the cursor again would report
            // whatever is there, which during a drag can be a different window
            // entirely — another window moving is not this drag, and tracking
            // it would arm on someone else's motion.
            // Where it is now only answers "has it moved": the frame kept
            // for Restore stays the one it was picked up at, not a point a
            // tenth of a second along the drag.
            let origin = track(picked)?.origin ?? start
            let moved = hypot(origin.x - start.x, origin.y - start.y)
            guard moved > dragSlop else { return }
            set(\.phase, .armed)
        }

        if notchRect().contains(point) {
            set(\.phase, .presenting)
            follow(point)
        } else {
            set(\.phase, .armed)
            set(\.hovered, nil)
        }
    }

    func mouseUp(at point: CGPoint) {
        defer { reset() }
        guard phase == .presenting, let window, notchRect().contains(point) else { return }
        // Re-test at the release point rather than trusting the last hover: the
        // cursor can move between the final drag event and the release.
        follow(point)
        switch hovered {
        case .zone(_, _, let frame)?:
            onRelease?(.frame(frame, display: targetDisplay), window)
        case .grid?:
            guard let gridSelection else { return }
            onRelease?(.frame(gridSelection, display: targetDisplay), window)
        case .park?:
            onRelease?(.park, window)
        case .display?, nil:
            break
        }
    }

    /// Abandons the drag without applying anything.
    func cancel() { reset() }

    // MARK: - Following the pointer

    /// What the pointer is over, island-local: y-down from the island's
    /// top-left, the space `SnapPaletteGeometry` draws in.
    private func follow(_ point: CGPoint) {
        let island = notchRect()
        let local = CGPoint(x: point.x - island.minX, y: island.maxY - point.y)

        let grid = shiftDown()
        if grid {
            // The cell under the pointer when ⇧ is first seen anchors the
            // sweep; moving extends it from there.
            let cell = SnapPaletteGeometry.gridCell(at: local)
            if anchor == nil { anchor = cell }
            if let anchor, let cell { set(\.gridSelection, SnapPaletteGeometry.gridFrame(anchor: anchor, to: cell)) }
        } else {
            anchor = nil
            set(\.gridSelection, nil)
        }
        set(\.showsGrid, grid)

        let target = SnapPaletteGeometry.target(at: local, cards: cards(), mode: grid ? .grid : .cards,
                                                displays: displays())
        set(\.hovered, target)
        rest(on: target)
    }

    /// Times the pointer on a display chip. Each visit starts the wait again.
    private func rest(on target: SnapTarget?) {
        guard case .display(let index) = target else {
            chip = nil
            return
        }
        let time = now()
        guard let chip, chip.index == index else {
            self.chip = (index, time)
            return
        }
        if time - chip.since >= Self.chipDwell { set(\.targetDisplay, index) }
    }

    private func reset() {
        set(\.phase, .idle)
        set(\.hovered, nil)
        set(\.showsGrid, false)
        set(\.gridSelection, nil)
        set(\.targetDisplay, nil)
        set(\.window, nil)
        originAtDown = nil
        anchor = nil
        chip = nil
    }

    /// Writes only a change. The loop feeds the session sixty times a second,
    /// and every write of an observed value redraws whatever reads it.
    private func set<Value: Equatable>(_ keyPath: ReferenceWritableKeyPath<SnapSession, Value>, _ value: Value) {
        if self[keyPath: keyPath] != value { self[keyPath: keyPath] = value }
    }
}
