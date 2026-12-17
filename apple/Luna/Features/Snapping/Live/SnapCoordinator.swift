import Foundation
import CoreGraphics

/// The single entry point for snapping.
///
/// Every way of invoking a tile — releasing a dragged window over a palette
/// zone, pressing a shortcut, a key in the keyboard palette — lands here and
/// goes on to `SnapController`'s one apply path. Keeping one path is what
/// stops a zone behaving differently depending on how it was invoked, which is
/// the classic divergence in this kind of feature.
///
/// The commands that are not a move of one window — the palette, parking, the
/// nine desks — are handed to whoever owns them through the `on…` closures,
/// set as those features are wired; until then the key does nothing.
@Observable
@MainActor
final class SnapCoordinator {

    /// The last thing that happened, for the island and Settings to show. Cleared
    /// on the next successful snap so a stale failure does not linger.
    private(set) var lastFailure: String?

    let controller: SnapController

    /// The window a keyboard shortcut should act on. Injected so the shortcut
    /// path is testable without a focused app.
    typealias FocusedWindowProvider = @MainActor () -> DraggedWindow?
    private let focusedWindow: FocusedWindowProvider

    /// ⌃⌥S: open the keyboard palette, which finds its own window.
    @ObservationIgnored var onPalette: (@MainActor () -> Void)?
    /// Park this window in the notch.
    @ObservationIgnored var onPark: (@MainActor (DraggedWindow) -> Void)?
    /// Put back the desk in this slot, 1 to 9.
    @ObservationIgnored var onDesk: (@MainActor (Int) -> Void)?
    /// A window landed on a grid frame: the window as it is now (its frame
    /// the one it landed at), the frame, and the display's index in
    /// `DesktopSpace.usableAreas`. What Fill the rest offers to work from.
    @ObservationIgnored var onApplied: (@MainActor (DraggedWindow, GridFrame, Int) -> Void)?
    /// ⌃⌥Z while a group Luna moved for an Ask is live: true when it took
    /// the undo, so the focused window's own does not run as well.
    @ObservationIgnored var onUndo: (@MainActor () -> Bool)?
    /// Any window landed through this path: another snap ends an Ask
    /// group's undo (`ActionRunner.invalidate`, which ignores its own moves).
    @ObservationIgnored var onMoved: (@MainActor () -> Void)?
    /// The user's layouts, whose own shortcuts cycle their zones.
    @ObservationIgnored var layouts: @MainActor () -> [SnapLayout] = { [] }
    /// Whether macOS lets Luna move other apps' windows (Accessibility), read
    /// at each press, so a grant made in System Settings counts from the next
    /// one. True until wired: a test's coordinator moves fakes.
    @ObservationIgnored var permitted: @MainActor () -> Bool = { true }
    /// Something was asked of snapping before the permission was granted:
    /// the island says what is missing and where to grant it.
    @ObservationIgnored var onNeedsPermission: (@MainActor () -> Void)?

    static let needsPermission = "Luna needs Accessibility permission to move windows"

    init(controller: SnapController, focusedWindow: @escaping FocusedWindowProvider) {
        self.controller = controller
        self.focusedWindow = focusedWindow
    }

    /// The frontmost app's focused window, now. The keyboard palette asks
    /// before Luna takes key, when it would be Luna's own.
    func focusedWindowNow() -> DraggedWindow? { focusedWindow() }

    // MARK: - Hotkeys

    /// What a snapping hotkey does.
    func handle(_ hotkey: SnapHotkey) {
        // Every snapping key moves, parks or puts back windows, the palette's
        // too: without the permission, each says so instead.
        if withoutPermission() != nil { return }
        switch hotkey {
        case .command(let id):
            performOnFocusedWindow(id)
        case .layout(let id):
            performLayout(id)
        }
    }

    /// A layout's own shortcut on the focused window: its zones in turn,
    /// through the one apply path, and announced like a size's shortcut, so
    /// Fill the rest is offered after it as after any key. A layout deleted
    /// since its key was bound does nothing.
    @discardableResult
    func performLayout(_ id: UUID) -> SnapController.Outcome {
        if let refused = withoutPermission() { return refused }
        guard let layout = layouts().first(where: { $0.id == id }) else { return .handedOff }
        guard let window = focusedWindow() else { return reportNoWindow() }
        return record(controller.apply(layout: layout, to: window), for: window)
    }

    // MARK: - The one apply path

    @discardableResult
    func perform(_ id: SnapCommand.ID, on window: DraggedWindow) -> SnapController.Outcome {
        if let refused = withoutPermission() { return refused }
        if let passed = handOff(id, window: window) { return passed }
        return record(controller.apply(id, to: window), for: window)
    }

    /// The keyboard path: act on whatever is focused right now.
    @discardableResult
    func performOnFocusedWindow(_ id: SnapCommand.ID) -> SnapController.Outcome {
        if let refused = withoutPermission() { return refused }
        // The palette and a desk need no window first: the palette finds its
        // own, a desk puts back many.
        if let passed = handOff(id, window: nil) { return passed }
        // An Ask group puts back all it moved, whichever window is focused.
        if id == .undo, onUndo?() == true { return .handedOff }
        guard let window = focusedWindow() else { return reportNoWindow() }
        return perform(id, on: window)
    }

    /// Nil when snapping may go ahead. Without the permission: `.notPermitted`,
    /// said in words the palette's header shows, and asked for.
    private func withoutPermission() -> SnapController.Outcome? {
        guard !permitted() else { return nil }
        lastFailure = Self.needsPermission
        onNeedsPermission?()
        return .notPermitted
    }

    /// A window dropped on the buddy: parked, once the permission allows it.
    func park(_ window: DraggedWindow) {
        if withoutPermission() != nil { return }
        onPark?(window)
    }

    /// A key with no window to act on — nothing focused, or nothing caught
    /// when the keyboard palette opened — says so rather than doing nothing.
    @discardableResult
    func reportNoWindow() -> SnapController.Outcome {
        lastFailure = "No window to snap"
        return .noWindow
    }

    /// The drag path: act on the window that was being carried. A zone is its
    /// frame, never a step of a cycle: the palette's left zone is the left
    /// half however often it is used.
    @discardableResult
    func handleDrop(_ id: SnapCommand.ID, window: DraggedWindow) -> SnapController.Outcome {
        if let refused = withoutPermission() { return refused }
        guard let frame = controller.frame(of: id) else { return perform(id, on: window) }
        return apply(frame: frame, to: window)
    }

    /// A grid frame on a display: a palette zone, the ⇧ grid's selection, a
    /// key in the keyboard palette.
    @discardableResult
    func apply(frame: GridFrame, to window: DraggedWindow, display: Int? = nil) -> SnapController.Outcome {
        if let refused = withoutPermission() { return refused }
        return record(controller.apply(frame: frame, to: window, display: display), for: window)
    }

    /// A rect as it is: a desk's window, a Fill gap, an app rule.
    @discardableResult
    func apply(rect: CGRect, to window: DraggedWindow) -> SnapController.Outcome {
        if let refused = withoutPermission() { return refused }
        return record(controller.apply(rect: rect, to: window), for: window)
    }

    func clearFailure() { lastFailure = nil }

    // MARK: - Routing

    /// The commands that are not a move of one window, passed on; nil for a
    /// move. Parking needs the window, so without one it waits for the
    /// focused window to be found.
    private func handOff(_ id: SnapCommand.ID, window: DraggedWindow?) -> SnapController.Outcome? {
        if id == .palette {
            onPalette?()
            return .handedOff
        }
        if let n = Self.deskNumber(id) {
            onDesk?(n)
            return .handedOff
        }
        if id == .park, let window {
            onPark?(window)
            return .handedOff
        }
        return nil
    }

    /// The slot a desk command puts back, 1 to 9; nil for any other command.
    nonisolated static func deskNumber(_ id: SnapCommand.ID) -> Int? {
        deskCommands.firstIndex(of: id).map { $0 + 1 }
    }

    /// The command that puts back the desk on key `slot`, 1–9; nil otherwise.
    nonisolated static func deskCommand(_ slot: Int) -> SnapCommand.ID? {
        deskCommands.indices.contains(slot - 1) ? deskCommands[slot - 1] : nil
    }

    private nonisolated static let deskCommands: [SnapCommand.ID] = [.desk1, .desk2, .desk3, .desk4, .desk5,
                                                                      .desk6, .desk7, .desk8, .desk9]

    private func record(_ outcome: SnapController.Outcome, for window: DraggedWindow) -> SnapController.Outcome {
        switch outcome {
        case .applied(let landing):
            lastFailure = nil
            onMoved?()
            if let frame = landing.frame, let screen = landing.screen {
                var landed = window
                landed.frame = landing.rect
                onApplied?(landed, frame, screen)
            }
        case .refused(let why):
            lastFailure = why
        case .noWindow:
            lastFailure = "No window to snap"
        case .notPermitted:
            lastFailure = Self.needsPermission
        case .nothingToRestore, .nothingToUndo, .noOtherDisplay, .handedOff:
            // Not failures: restore or undo on an untouched window, or a
            // display key with one display, is a no-op, not an error worth
            // putting on screen.
            lastFailure = nil
        }
        return outcome
    }
}
