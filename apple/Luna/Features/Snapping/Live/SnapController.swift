import Foundation
import CoreGraphics
import AppKit

/// Turns a command into a moved window.
///
/// The one apply path. The drag palette, the keyboard shortcuts and the
/// keyboard palette land in `apply(frame:to:display:)`, and everything that
/// is not a grid frame — restore, undo, a display move, a size step, and
/// later desks, Fill the rest and app rules — in `apply(rect:to:)`. Both go
/// through `move`, so undo, restore and the frame a run of snaps started from
/// cannot behave one way when clicked and another when typed — that divergence
/// is the classic bug in this kind of feature.
@MainActor
final class SnapController {

    enum Outcome: Equatable {
        case applied(Landing)
        case nothingToRestore
        /// Undo with no move of this window left to walk back.
        case nothingToUndo
        /// A display move with a single display: there is nowhere to go.
        case noOtherDisplay
        /// Not a move of one window: the coordinator passed the command on —
        /// the palette, parking, a desk — to whoever handles it.
        case handedOff
        case noWindow
        case notPermitted
        /// The app accepted the call and the window did not end up there.
        case refused(String)

        /// Where the window landed, when it moved.
        var landing: Landing? {
            if case .applied(let landing) = self { landing } else { nil }
        }
    }

    /// What an applied move did, for Fill the rest and the island to go on.
    struct Landing: Equatable, Sendable {
        /// Where the window ended up, y-down, as its app reports it.
        var rect: CGRect
        /// The grid frame it was put at, after `PortraitThirds`; nil for a
        /// move that is not one — restore, undo, a display move, a size step,
        /// a rect.
        var frame: GridFrame?
        /// The display it is on, as an index into `displays`; nil off every one.
        var screen: Int?
    }

    /// Why a move did not happen, in words the UI can show as-is.
    struct MoveError: Error, Equatable {
        var message: String
        /// Where the window stopped when the app took part of the move —
        /// the position, not the size; nil when it is not known to have moved.
        var landed: CGRect?
        init(_ message: String, landed: CGRect? = nil) {
            self.message = message
            self.landed = landed
        }
    }

    /// Moves a window to a frame. Injected so the whole controller is testable
    /// without the Accessibility API or a real window.
    typealias Mover = @MainActor (DraggedWindow, CGRect) -> Result<CGRect, MoveError>
    /// Every display's usable area — no menu bar, no Dock — y-down like a
    /// window's own frame, in `DisplayOrder` (`DesktopSpace.usableAreas`).
    typealias Displays = @MainActor () -> [CGRect]
    /// The display a window is on, as an index into `Displays`; nil for a
    /// window on none.
    typealias DisplayResolver = @MainActor (DraggedWindow) -> Int?

    private let mover: Mover
    private let displays: Displays
    private let displayOf: DisplayResolver
    private let commands: () -> [SnapCommand]
    private let padding: () -> CGFloat
    private let repeatBehaviour: () -> RepeatBehaviour
    private let portraitThirds: () -> Bool
    let memory = FrameMemory()

    /// The last shortcut that moved each window, and where it left it: what
    /// makes the next press of the same key a repeat. Not a timer — a window
    /// still where the key put it is the whole test, however long ago. Per
    /// window, like `memory`: one app's other window has not been pressed.
    private struct Press {
        var id: SnapCommand.ID
        /// The size the cycle is on: `id` itself on a first press.
        var step: SnapCommand.ID
        var landed: CGRect
    }
    private var lastPress: [WindowKey: Press] = [:]
    /// The same for a layout's own shortcut: which layout, the zone it put
    /// the window on, and where that left it.
    private struct LayoutPress {
        var layout: UUID
        var zone: Int
        var landed: CGRect
    }
    private var lastLayoutPress: [WindowKey: LayoutPress] = [:]
    /// A size step the app refused, per window: the direction, where the
    /// window stopped and why. Pressed again from there, the step is not
    /// tried again — each try would set the position and not the size,
    /// walking the window across the screen.
    private struct RefusedStep {
        var direction: ResizeStep.Direction
        var at: CGRect
        var why: String
    }
    private var refusedSteps: [WindowKey: RefusedStep] = [:]
    /// Where the window stopped on the last refused move: part way, or
    /// where it was.
    private var lastStop: CGRect?
    /// Each window remembered, and its app's pid: an app quitting takes
    /// its windows' memory with it (`forgetApp`).
    private var owners: [WindowKey: Int] = [:]

    init(mover: @escaping Mover,
         displays: @escaping Displays,
         displayOf: DisplayResolver? = nil,
         commands: @escaping () -> [SnapCommand] = { SnapCommand.defaults },
         padding: @escaping () -> CGFloat = { 0 },
         repeatBehaviour: @escaping () -> RepeatBehaviour = { .cycleSizes },
         portraitThirds: @escaping () -> Bool = { true }) {
        self.mover = mover
        self.displays = displays
        self.displayOf = displayOf ?? { window in Self.display(holding: window.frame, among: displays()) }
        self.commands = commands
        self.padding = padding
        self.repeatBehaviour = repeatBehaviour
        self.portraitThirds = portraitThirds
    }

    // MARK: - Commands

    @discardableResult
    func apply(_ id: SnapCommand.ID, to window: DraggedWindow) -> Outcome {
        switch id {
        case .restore:         restore(window)
        case .undo:            undo(window)
        case .nextDisplay:     moveToDisplay(window, .next)
        case .previousDisplay: moveToDisplay(window, .previous)
        case .larger:          resize(window, .larger)
        case .smaller:         resize(window, .smaller)
        default:               applyCommand(id, to: window)
        }
    }

    /// A command's grid frame, as the catalogue has it.
    func frame(of id: SnapCommand.ID) -> GridFrame? {
        guard id.isGridMove else { return nil }
        return commands().first { $0.id == id }?.target
    }

    private func applyCommand(_ id: SnapCommand.ID, to window: DraggedWindow) -> Outcome {
        guard let pressed = frame(of: id) else { return .noWindow }
        var step = id
        var display: Int?
        if let press = lastPress[window.key], press.id == id, SnapCycle.isClose(press.landed, window.frame),
           let at = displayOf(window), displays().indices.contains(at) {
            // A repeat. The window is where the last step put it, so the
            // cycle goes on from that step — read off the step, not the
            // window, so a window an app rounded, or a third laid as a row on
            // a portrait display, still counts as there.
            let usable = displays()[at]
            let stepRect = WindowGrid.rect(frame(of: press.step) ?? pressed, in: usable, padding: padding())
            switch SnapCycle.next(id, windowFrame: stepRect, usable: usable,
                                  padding: padding(), behaviour: repeatBehaviour()) {
            case .command(let next):
                step = next
            case .display(let direction, let landing):
                // One display: nowhere to cross to, so the key keeps its size.
                if let there = DisplayMove.neighbour(of: at, count: displays().count, direction) {
                    step = landing
                    display = there
                }
            }
        }
        let outcome = apply(frame: frame(of: step) ?? pressed, to: window, display: display)
        if let landing = outcome.landing {
            lastPress[window.key] = Press(id: id, step: step, landed: landing.rect)
        }
        return outcome
    }

    /// A layout's own shortcut: its first zone, then — pressed again while
    /// the window sits where the last press put it — the next, round to the
    /// first. A window moved since starts over at the first. Each zone lands
    /// through `apply(frame:)`, as a size's shortcut does.
    @discardableResult
    func apply(layout: SnapLayout, to window: DraggedWindow) -> Outcome {
        guard !layout.zones.isEmpty else { return .noWindow }
        var zone = 0
        if let press = lastLayoutPress[window.key], press.layout == layout.id, SnapCycle.isClose(press.landed, window.frame) {
            zone = (press.zone + 1) % layout.zones.count
        }
        let outcome = apply(frame: layout.zones[zone], to: window)
        if let landing = outcome.landing {
            lastLayoutPress[window.key] = LayoutPress(layout: layout.id, zone: zone, landed: landing.rect)
        }
        return outcome
    }

    // MARK: - The apply path

    /// Lands the window on `frame` of display `display`, an index into
    /// `displays`, or of the display it is on when nil or when that display
    /// is gone. A window tiles onto the screen it is already on, not whichever
    /// screen happens to own the notch — dragging a window to the notch to
    /// tile it on a different display would be a surprise.
    @discardableResult
    func apply(frame: GridFrame, to window: DraggedWindow, display: Int? = nil) -> Outcome {
        guard let placed = placement(frame, for: window, display: display) else { return .noWindow }
        return move(window, to: placed.target, frame: placed.frame, screen: placed.screen)
    }

    /// Where `apply(frame:to:display:)` would put a window, without moving
    /// it: what the footprint shows. Nil when the window is on no display.
    /// `portraitThirds` false takes the frame as it is: a gap Fill the rest
    /// offers was worked out from the frame a snap landed on, portrait
    /// thirds already turned.
    func rect(for frame: GridFrame, of window: DraggedWindow, display: Int? = nil,
              portraitThirds: Bool = true) -> CGRect? {
        placement(frame, for: window, display: display, portraitThirds: portraitThirds)?.target
    }

    /// The display a window is on, as an index into `displays`; nil off
    /// every one. The palette lands its zones there until a chip says otherwise.
    func display(of window: DraggedWindow) -> Int? { displayOf(window) }

    /// Every display's usable area, y-down, in `DisplayOrder`: the screens
    /// this controller lands frames on, for Fill the rest to find the
    /// windows on the same one.
    var usableAreas: [CGRect] { displays() }

    /// Moves the window to `rect`, y-down, as it is: desks, Fill the rest,
    /// app rules and the moves below that are not a grid frame.
    @discardableResult
    func apply(rect: CGRect, to window: DraggedWindow) -> Outcome {
        move(window, to: rect, frame: nil, screen: nil)
    }

    private func placement(_ frame: GridFrame, for window: DraggedWindow, display: Int?,
                           portraitThirds turning: Bool = true) -> (frame: GridFrame, target: CGRect, screen: Int)? {
        let screens = displays()
        let asked = display.flatMap { screens.indices.contains($0) ? $0 : nil }
        guard let index = asked ?? displayOf(window), screens.indices.contains(index) else { return nil }
        let usable = screens[index]
        let placed = turning && portraitThirds() ? PortraitThirds.frame(frame, usable: usable) : frame
        return (placed, WindowGrid.rect(placed, in: usable, padding: padding()), index)
    }

    /// Every move but undo goes through here. The frame the window had
    /// before a run of moves is recorded only the first time, so restore
    /// still goes back past all of them; the frame it leaves is pushed for
    /// undo, once the move has happened.
    private func move(_ window: DraggedWindow, to target: CGRect, frame: GridFrame?, screen: Int?) -> Outcome {
        forgetPresses(window.key)
        memory.remember(window.frame, for: window.key)
        return send(window, to: target, frame: frame, screen: screen, undoable: true)
    }

    /// Hands the window to the mover and reads where it landed. The frame it
    /// left is pushed for undo only once it has actually left it: a move
    /// that changed nothing has no step to take back, and one the app took
    /// part way — the position, not the size — is refused and still undone.
    private func send(_ window: DraggedWindow, to target: CGRect, frame: GridFrame? = nil,
                      screen: Int? = nil, undoable: Bool) -> Outcome {
        owners[window.key] = window.id
        switch mover(window, target) {
        case .success(let landed):
            if undoable, !SnapCycle.isClose(landed, window.frame) { memory.pushUndo(window.frame, for: window.key) }
            return .applied(Landing(rect: landed, frame: frame,
                                    screen: screen ?? Self.display(holding: landed, among: displays())))
        case .failure(let why):
            lastStop = why.landed ?? window.frame
            if undoable, let landed = why.landed, !SnapCycle.isClose(landed, window.frame) {
                memory.pushUndo(window.frame, for: window.key)
            }
            return .refused(why.message)
        }
    }

    /// Any move but the one a key is repeating ends that key's run.
    private func forgetPresses(_ key: WindowKey) {
        lastPress[key] = nil
        lastLayoutPress[key] = nil
    }

    // MARK: - Forgetting

    /// A window closed: what was remembered of it — its original, its
    /// moves, its key's run — goes.
    func forget(_ key: WindowKey) {
        memory.forget(key)
        forgetPresses(key)
        refusedSteps[key] = nil
        owners[key] = nil
    }

    /// An app quit: every one of its windows' memory goes with it, its
    /// stand-in by pid included — a pid is given to a later app.
    func forgetApp(_ pid: Int) {
        for key in owners.filter({ $0.value == pid }).map(\.key) { forget(key) }
        forget(.app(pid))
    }

    // MARK: - Restore and undo

    private func restore(_ window: DraggedWindow) -> Outcome {
        guard let original = memory.restore(for: window.key) else { return .nothingToRestore }
        forgetPresses(window.key)
        // Not through `move`: remembering the snapped frame as the original
        // would make a second restore go back to it.
        return send(window, to: original, undoable: true)
    }

    private func undo(_ window: DraggedWindow) -> Outcome {
        guard let previous = memory.popUndo(for: window.key) else { return .nothingToUndo }
        forgetPresses(window.key)
        // Undoing a restore takes the window off its original: the frame it
        // leaves is that original again, so restore goes back there once more.
        memory.remember(window.frame, for: window.key)
        // Not pushed again: undo walks back, and a second undo goes one move
        // further, not back to where the first came from.
        return send(window, to: previous, undoable: false)
    }

    // MARK: - Displays and sizes

    private func moveToDisplay(_ window: DraggedWindow, _ direction: DisplayMove.Direction) -> Outcome {
        let screens = displays()
        guard let from = displayOf(window), screens.indices.contains(from) else { return .noWindow }
        guard let to = DisplayMove.neighbour(of: from, count: screens.count, direction) else { return .noOtherDisplay }
        return move(window, to: DisplayMove.frame(window.frame, from: screens[from], to: screens[to]),
                    frame: nil, screen: to)
    }

    /// One grid step larger or smaller. Accessibility has no window minimum
    /// to read, so a step the app refused is what says where its limit is:
    /// the same step is not tried again from where the window stopped.
    private func resize(_ window: DraggedWindow, _ direction: ResizeStep.Direction) -> Outcome {
        let screens = displays()
        guard let at = displayOf(window), screens.indices.contains(at) else { return .noWindow }
        if let refused = refusedSteps[window.key], refused.direction == direction,
           SnapCycle.isClose(refused.at, window.frame) {
            return .refused(refused.why)
        }
        refusedSteps[window.key] = nil
        let outcome = move(window, to: ResizeStep.frame(window.frame, direction, usable: screens[at]),
                           frame: nil, screen: at)
        if case .refused(let why) = outcome {
            refusedSteps[window.key] = RefusedStep(direction: direction, at: lastStop ?? window.frame, why: why)
        }
        return outcome
    }

    // MARK: - Pure helpers

    /// The display a frame is on: the usable area holding its centre, else
    /// the one it overlaps most — a window whose centre is up in the menu bar
    /// is still on that screen; nil for a frame off every one.
    nonisolated static func display(holding frame: CGRect, among usable: [CGRect]) -> Int? {
        let centre = CGPoint(x: frame.midX, y: frame.midY)
        if let holding = usable.firstIndex(where: { $0.contains(centre) }) { return holding }
        var best: (index: Int, area: CGFloat)?
        for (i, area) in usable.enumerated() {
            let shared = area.intersection(frame)
            guard !shared.isNull else { continue }
            let size = shared.width * shared.height
            if size > 0, size > best?.area ?? 0 { best = (i, size) }
        }
        return best?.index
    }

    /// Which of an app's windows is the one at `frame`. A pid names an app,
    /// not a window: with two of its windows open, the focused one is not
    /// necessarily the one dragged or listed. The focused window is asked
    /// first — the common case, and one read — then the app's windows front
    /// to back. With none there, the focused window, which is what a
    /// shortcut has always meant — unless the caller knows the window by its
    /// number (`numbered`: a desk, Fill, a drag), when moving another window
    /// in its place would be wrong, and none is found.
    nonisolated static func pick<Window>(at frame: CGRect, focused: Window?, windows: () -> [Window],
                                         frame frameOf: (Window) -> CGRect?, numbered: Bool = false) -> Window? {
        func there(_ w: Window) -> Bool { frameOf(w).map { SnapCycle.isClose($0, frame) } ?? false }
        if let focused, there(focused) { return focused }
        return windows().first(where: there) ?? (numbered ? nil : focused)
    }
}

#if !APPSTORE
extension SnapController {

    /// The production wiring: AX moves the window, NSScreen resolves the display.
    static func live(commands: @escaping () -> [SnapCommand] = { SnapCommand.defaults },
                     padding: @escaping () -> CGFloat = { 0 },
                     repeatBehaviour: @escaping () -> RepeatBehaviour = { .cycleSizes },
                     portraitThirds: @escaping () -> Bool = { true }) -> SnapController {
        SnapController(
            mover: { window, target in
                // Luna's own window: framed directly, no Accessibility asked.
                if window.id == OwnWindows.pid {
                    guard let own = OwnWindows.window(for: window) else { return .failure(MoveError("That window could not be reached")) }
                    return .success(OwnWindows.setFrame(target, of: own))
                }
                guard AccessibilityBridge.isTrusted else { return .failure(MoveError("Accessibility permission is off")) }
                guard let ax = reach(window) else {
                    return .failure(MoveError("That window could not be reached"))
                }
                switch AccessibilityBridge.setFrame(target, of: ax) {
                case .success:
                    return .success(AccessibilityBridge.frame(of: ax) ?? target)
                case .failure(.refused(let got, _)):
                    // The position may have been taken and the size not:
                    // where it stopped, so undo can take it back.
                    return .failure(MoveError("That window refused to resize (it stopped at \(Int(got.width))×\(Int(got.height)))",
                                              landed: got))
                case .failure(let other):
                    return .failure(MoveError("\(other)"))
                }
            },
            displays: { DesktopSpace.current.usableAreas },
            displayOf: { window in
                // The screen holding most of the window. A window on no
                // screen at all tiles onto the main one.
                let desktop = DesktopSpace.current
                if let index = desktop.screenIndex(forWindow: window.frame) { return index }
                guard let main = NSScreen.main else { return nil }
                return desktop.usableAreas.firstIndex(of: desktop.flipped(main.visibleFrame))
            },
            commands: commands,
            padding: padding,
            repeatBehaviour: repeatBehaviour,
            portraitThirds: portraitThirds
        )
    }

    /// The window a move is for, by its frame among its app's windows. A
    /// dragged window has moved since it was picked up, so the window server
    /// is asked where it is now by its number; a focused or listed window is
    /// where its frame says.
    private static func reach(_ window: DraggedWindow) -> AXUIElement? {
        let pid = pid_t(window.id)
        let now = window.windowID.flatMap { WindowLookup.live.bounds(of: $0) } ?? window.frame
        // Only a window caught without its number — a shortcut's — may be
        // the app's focused one; a numbered one not found is unreachable.
        return pick(at: now, focused: AccessibilityBridge.focusedWindow(ofPID: pid),
                    windows: { AccessibilityBridge.windows(ofPID: pid) },
                    frame: { AccessibilityBridge.frame(of: $0) },
                    numbered: window.windowID != nil)
    }
}
#endif
