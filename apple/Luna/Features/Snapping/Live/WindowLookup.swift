import AppKit
import CoreGraphics

/// Other apps' windows, found and followed in the window server's list.
///
/// The list and the desktop are injected, so the whole way a dragged window's
/// frame travels — off the list, into a `DraggedWindow`, to `SnapController` —
/// runs in a test, on two screens that are not there.
@MainActor
struct WindowLookup {

    /// The window server's rows for an option and a window number, front to
    /// back. A sequence, so a row past the one wanted is never read.
    typealias Rows = @MainActor (CGWindowListOption, CGWindowID) -> AnySequence<ListedWindow>

    /// What the window server's list cannot say about a window's owner, asked
    /// of `NSRunningApplication`: the bundle ID desks and rules key an app by,
    /// and whether it is an app with a Dock icon rather than an agent.
    struct Owner: Equatable, Sendable {
        var bundleId: String?
        var isRegularApp: Bool
    }

    private let rows: Rows
    private let desktop: @MainActor () -> DesktopSpace
    private let accepts: @MainActor (ListedWindow) -> Bool
    private let owner: @MainActor (pid_t) -> Owner?
    private let ownPID: pid_t
    /// Luna's own windows a drag may snap (the board, Settings), by number:
    /// only a drag asks, never the chat's "this window" (`window(at:)`).
    private let ownSnappable: @MainActor () -> Set<CGWindowID>

    init(rows: @escaping Rows,
         desktop: @escaping @MainActor () -> DesktopSpace,
         accepts: @escaping @MainActor (ListedWindow) -> Bool = { _ in true },
         owner: @escaping @MainActor (pid_t) -> Owner? = { _ in nil },
         ownPID: pid_t = ProcessInfo.processInfo.processIdentifier,
         ownSnappable: @escaping @MainActor () -> Set<CGWindowID> = { [] }) {
        self.rows = rows
        self.desktop = desktop
        self.accepts = accepts
        self.owner = owner
        self.ownPID = ownPID
        self.ownSnappable = ownSnappable
    }

    /// The real list, the real screens, and only another app's ordinary
    /// windows: not a panel of Luna's own, not the Dock or a menu bar extra.
    static let live = WindowLookup(
        rows: { options, number in
            let list = CGWindowListCopyWindowInfo(options, number) as? [[String: Any]] ?? []
            return AnySequence(list.lazy.compactMap { ListedWindow(info: $0) })
        },
        desktop: { .current },
        accepts: { listed in
            guard let app = NSRunningApplication(processIdentifier: listed.pid) else { return false }
            return app.bundleIdentifier != (Bundle.main.bundleIdentifier ?? "") && app.activationPolicy == .regular
        },
        owner: { pid in
            NSRunningApplication(processIdentifier: pid)
                .map { Owner(bundleId: $0.bundleIdentifier, isRegularApp: $0.activationPolicy == .regular) }
        },
        ownSnappable: {
            #if APPSTORE
            []
            #else
            Set(NSApp.windows.filter(OwnWindows.snappable).compactMap(OwnWindows.windowID(of:)))
            #endif
        }
    )

    // MARK: - Finding

    /// The frontmost window under the pointer — AppKit's, as
    /// `NSEvent.mouseLocation` gives it — with its bounds as listed, y-down.
    /// This copies the window server's whole list.
    func window(at pointer: CGPoint) -> ListedWindow? {
        desktop().window(under: pointer,
                         among: rows([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID),
                         where: accepts)
    }

    /// Where one window is now, asked for by its window-server number: how a
    /// window already found is followed without copying the whole list again.
    func bounds(of number: CGWindowID) -> CGRect? {
        guard number != kCGNullWindowID else { return nil }
        return rows([.optionIncludingWindow], number).first { _ in true }?.bounds
    }

    /// The window server's number for `pid`'s window at `frame`, y-down:
    /// what the focused window, which Accessibility gives without one, is
    /// remembered by (`WindowKey`). Copies the window server's whole list, so
    /// it is asked on a shortcut, never polled.
    func number(ofPID pid: pid_t, at frame: CGRect) -> CGWindowID? {
        Self.number(ofPID: pid, at: frame, in: rows([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID))
    }

    /// `number(ofPID:at:)` over rows handed in. Apps round the frames they
    /// report, so a point or two either way is still that window.
    static func number(ofPID pid: pid_t, at frame: CGRect, in rows: some Sequence<ListedWindow>) -> CGWindowID? {
        rows.first { $0.pid == pid && SnapCycle.isClose($0.bounds, frame) }?.number
    }

    // MARK: - Every window on screen

    /// The windows a desk saves, Fill the rest offers and a rule may place:
    /// ordinary windows of Dock apps other than Luna, front to back. This
    /// copies the window server's whole list; it is asked on a user's action,
    /// never polled.
    func onScreen() -> [CandidateWindow] {
        Self.onScreen(rows([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID),
                      ownPID: ownPID, owner: owner)
    }

    /// `onScreen()` over rows and owners handed in, so it runs in a test.
    /// Layer 0 only: the Dock, menu bar extras and floating panels sit above
    /// it. An owner that has quit since the list was copied is left out, and
    /// each app is asked about once however many windows it has.
    static func onScreen(_ rows: some Sequence<ListedWindow>, ownPID: pid_t,
                         owner: (pid_t) -> Owner?) -> [CandidateWindow] {
        var owners: [pid_t: Owner?] = [:]
        return rows.compactMap { listed in
            guard listed.layer == 0, listed.pid != ownPID else { return nil }
            let known: Owner?
            if let cached = owners[listed.pid] {
                known = cached
            } else {
                known = owner(listed.pid)
                owners[listed.pid] = .some(known)
            }
            guard let known, known.isRegularApp else { return nil }
            return CandidateWindow(listed, bundleId: known.bundleId, isRegularApp: true)
        }
    }

    // MARK: - What a drag asks

    /// `SnapSession.Probe`. The window comes off the list with its bounds as
    /// they are: y-down is the space `SnapController` remembers a frame in and
    /// Accessibility moves it in. Flipped into AppKit's, a dragged window was
    /// restored at the wrong height and, with one screen above another, tiled
    /// onto the wrong display.
    func probe(_ pointer: CGPoint) -> DraggedWindow? {
        let own = ownSnappable()
        return desktop().window(under: pointer,
                                among: rows([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID),
                                where: { [accepts] listed in accepts(listed) || (listed.pid == ownPID && own.contains(listed.number)) })
            .map { DraggedWindow($0) }
    }

    /// `SnapSession.Tracker`, in the same space as the probe: the session
    /// measures how far the window has moved between the two.
    func track(_ window: DraggedWindow) -> CGRect? {
        window.windowID.flatMap { bounds(of: $0) }
    }
}
