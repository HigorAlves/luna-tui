import Foundation
import CoreGraphics
import AppKit

/// Open terminal, beside the editor: the editor's window on the left two
/// thirds and the session's terminal on the right third of the editor's
/// display. The plan is pure; `EditorTiler`, below, moves the windows
/// through `SnapController` when `TerminalOpener` asks.
enum SessionTiling {

    struct Editor: Equatable, Sendable {
        var bundleId: String
        var name: String
    }

    /// The editors Settings offers, by bundle ID.
    static let knownEditors: [Editor] = [
        .init(bundleId: "com.apple.dt.Xcode", name: "Xcode"),
        .init(bundleId: "com.todesktop.230313mzl4w4u92", name: "Cursor"),
        .init(bundleId: "com.microsoft.VSCode", name: "VS Code"),
        .init(bundleId: "dev.zed.Zed", name: "Zed"),
        .init(bundleId: "com.jetbrains.intellij", name: "IntelliJ IDEA"),
        .init(bundleId: "com.jetbrains.WebStorm", name: "WebStorm"),
        .init(bundleId: "com.panic.Nova", name: "Nova"),
    ]

    static let editorCommand: SnapCommand.ID = .leftTwoThirds
    static let terminalCommand: SnapCommand.ID = .rightThird

    struct Plan: Equatable, Sendable {
        var editor: CGRect
        var terminal: CGRect
    }

    /// Both frames on the display holding the editor window's centre; nil when
    /// it is on none.
    static func plan(editorWindow: CGRect, screens: [DeskScreen], padding: CGFloat = 0) -> Plan? {
        let centre = CGPoint(x: editorWindow.midX, y: editorWindow.midY)
        guard let screen = screens.first(where: { $0.frame.contains(centre) }),
              let editor = SnapCommand.defaults.first(where: { $0.id == editorCommand })?.target,
              let terminal = SnapCommand.defaults.first(where: { $0.id == terminalCommand })?.target else { return nil }
        return Plan(editor: WindowGrid.rect(editor, in: screen.usable, padding: padding),
                    terminal: WindowGrid.rect(terminal, in: screen.usable, padding: padding))
    }

    /// Whether Open terminal tiles: only with an editor chosen (`setting`, its
    /// bundle ID) and running, and a window to put beside it — the terminal,
    /// or the Agents window for a session Luna runs. A terminal that is the
    /// editor itself is already beside the code.
    static func shouldTile(setting: String?, editorRunning: Bool, destination: TerminalOpener.Destination) -> Bool {
        guard let editor = setting, editorRunning else { return false }
        switch destination {
        case .none:            return false
        case .agentsWindow:    return true
        case .app(let bundle): return bundle != editor
        }
    }
}

#if !APPSTORE
/// Puts a session's terminal beside the editor once Open terminal has
/// raised it: `TerminalOpener` asks, `EditorTiler` does it.
@MainActor
protocol SessionTiler: AnyObject {
    func tile(editor: String, beside destination: TerminalOpener.Destination)
}

/// Open terminal, beside the editor, live. Waits for the terminal to come
/// forward — a second at most — so the window it moves is the one Open
/// terminal raised, then reads the editor's and the terminal's front windows
/// (owner and frame, never a title) and moves both through the one apply
/// path: a rect, not a snap, so no Fill the rest. The Agents window is
/// Luna's own, and framed directly.
///
/// A terminal or editor showing no window leaves both where they are: half
/// a pair is beside nothing. Every input is injected, so a test runs it on
/// fakes; nothing runs between one Open terminal and the next.
@MainActor
final class EditorTiler: SessionTiler {

    /// Waits until the app with this bundle ID is active, or `limit` passes.
    typealias Activation = @MainActor (_ bundleId: String, _ limit: Duration) async -> Void
    /// An app's front window, by bundle ID: its pid and frame, y-down; nil
    /// when it shows none.
    typealias FrontWindow = @MainActor (String) -> DraggedWindow?
    typealias Screens = @MainActor () -> [DeskScreen]
    /// Moves a window to a rect, y-down: `SnapCoordinator.apply(rect:to:)`.
    typealias Apply = @MainActor (CGRect, DraggedWindow) -> SnapController.Outcome
    /// Frames Luna's Agents window at a rect, y-down.
    typealias FrameAgents = @MainActor (CGRect) -> Void

    /// How long the terminal is given to come forward.
    static let activationLimit: Duration = .seconds(1)

    private let activation: Activation
    private let frontWindow: FrontWindow
    private let screens: Screens
    private let apply: Apply
    private let frameAgents: FrameAgents
    private let padding: @MainActor () -> CGFloat
    /// The last Open terminal's tiling: a new one replaces it.
    private var underWay: Task<Void, Never>?

    init(activation: @escaping Activation, frontWindow: @escaping FrontWindow, screens: @escaping Screens,
         apply: @escaping Apply, frameAgents: @escaping FrameAgents,
         padding: @escaping @MainActor () -> CGFloat = { 0 }) {
        self.activation = activation
        self.frontWindow = frontWindow
        self.screens = screens
        self.apply = apply
        self.frameAgents = frameAgents
        self.padding = padding
    }

    func tile(editor: String, beside destination: TerminalOpener.Destination) {
        underWay?.cancel()
        underWay = Task { [weak self] in await self?.place(editor: editor, beside: destination) }
    }

    /// The editor's front window to the left two thirds of its display, and
    /// the terminal's to the right third — or the Agents window.
    func place(editor: String, beside destination: TerminalOpener.Destination) async {
        if case .app(let terminal) = destination { await activation(terminal, Self.activationLimit) }
        guard !Task.isCancelled, destination != .none,
              let window = frontWindow(editor),
              let plan = SessionTiling.plan(editorWindow: window.frame, screens: screens(), padding: padding()) else { return }
        switch destination {
        case .app(let terminal):
            guard let beside = frontWindow(terminal) else { return }
            _ = apply(plan.editor, window)
            _ = apply(plan.terminal, beside)
        case .agentsWindow:
            _ = apply(plan.editor, window)
            frameAgents(plan.terminal)
        case .none:
            break
        }
    }

    /// Where the Agents window goes in `third`: there, unless the window's
    /// minimum is wider — then that width, flush with the third's right
    /// edge, over the editor's, rather than squeezed below what it can draw.
    nonisolated static func agentsFrame(_ third: CGRect, minWidth: CGFloat) -> CGRect {
        guard third.width < minWidth else { return third }
        return CGRect(x: third.maxX - minWidth, y: third.minY, width: minWidth, height: third.height)
    }
}

// MARK: - Live

extension EditorTiler {

    /// Waits for `didActivateApplicationNotification` naming `bundleId`, or
    /// `limit`; at once when it is the active app already.
    static func activation(of bundleId: String, within limit: Duration) async {
        guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier != bundleId else { return }
        let center = NSWorkspace.shared.notificationCenter
        let wait = ActivationWait()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            wait.continuation = continuation
            wait.observer = center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil,
                                               queue: .main) { note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                guard app?.bundleIdentifier == bundleId else { return }
                MainActor.assumeIsolated { wait.finish(center) }
            }
            Task { @MainActor in
                try? await Task.sleep(for: limit)
                wait.finish(center)
            }
        }
    }

    /// The app's focused window, or its first, through Accessibility:
    /// numbered like a dragged window, so the move finds it by its frame.
    static func frontWindow(of bundleId: String) -> DraggedWindow? {
        guard AccessibilityBridge.isTrusted,
              let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).first else { return nil }
        let pid = app.processIdentifier
        guard let ax = AccessibilityBridge.focusedWindow(ofPID: pid) ?? AccessibilityBridge.windows(ofPID: pid).first,
              let frame = AccessibilityBridge.frame(of: ax) else { return nil }
        return DraggedWindow(id: Int(pid), frame: frame, windowID: WindowLookup.live.number(ofPID: pid, at: frame))
    }

    /// Frames Luna's Agents window, if it is open, at `rect` (y-down).
    static func frameAgentsWindow(_ rect: CGRect, window: NSWindow?) {
        guard let window else { return }
        let minimum = window.frameRect(forContentRect: CGRect(origin: .zero, size: window.contentMinSize)).width
        window.setFrame(DesktopSpace.current.flipped(agentsFrame(rect, minWidth: minimum)), display: true)
    }
}

/// One activation wait: resumed once, by the app coming forward or the limit.
@MainActor
private final class ActivationWait {
    var continuation: CheckedContinuation<Void, Never>?
    var observer: NSObjectProtocol?

    func finish(_ center: NotificationCenter) {
        if let observer { center.removeObserver(observer) }
        observer = nil
        continuation?.resume()
        continuation = nil
    }
}
#endif
