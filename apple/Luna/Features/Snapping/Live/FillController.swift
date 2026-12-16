import AppKit
import LunaDesign
import CoreGraphics

/// Fill the rest: after a snap that leaves space, the island offers the other
/// windows on that screen for it, and a click — or 1–4 after the keyboard
/// palette — puts one there.
///
/// Every input is injected — the windows on screen, where a gap lands a
/// window, the apply path, the island, the footprint and the sleep the six
/// quiet seconds are counted with — so the whole flow runs in a test on
/// fakes. Nothing here runs between offers: no timer, no monitor, no
/// observer; the keys are the island's (`Island.takeKeys`), and only while
/// an offer that follows the keyboard palette (⌃⌥S) is open. After a
/// shortcut or a drop the next keystroke is the user's, for their app: the
/// offer is clicked, and takes no keys.
///
/// Windows are named by their app and shown with its icon, never a title
/// (`FillCandidates`).
@Observable
@MainActor
final class FillController {

    /// What only the island can do, handed in by `IslandWindowController`.
    struct Island {
        /// Open the island on `.snapFill`.
        var open: @MainActor () -> Void
        /// Fold it, if it still shows `.snapFill`.
        var close: @MainActor () -> Void
        /// Take the keys: each key goes to `handle`, which says whether it
        /// took it; `lost` runs if the panel stops being key first. Returns
        /// the owner to give them back with.
        var takeKeys: @MainActor (_ handle: @escaping @MainActor (UInt16, NSEvent.ModifierFlags) -> Bool,
                                  _ lost: @escaping @MainActor () -> Void) -> Int
        /// Give the keys back, if this owner still has them.
        var releaseKeys: @MainActor (Int) -> Void
        /// Whether the island is free for an offer now (`mayOffer`).
        var mayOffer: @MainActor () -> Bool = { true }
    }

    /// Whether the island is free for Fill: nothing waiting on the user —
    /// an approval or a question keeps the island — and the island closed,
    /// or showing what snapping opened (the palette a window was dropped
    /// on, an offer being replaced, the shelf). A view the user opened for
    /// something else — the chat, Writing, Home — is not taken from them.
    nonisolated static func mayOffer(view: IslandView, open: Bool, approvalPending: Bool, questionPending: Bool) -> Bool {
        guard !approvalPending, !questionPending else { return false }
        return !open || [.snapping, .snapFill, .parked].contains(view)
    }

    /// A gap: its grid frame, where it lands a window (y-down), and its name
    /// for the header — "the right third", or "the rest" off the catalogue.
    struct Gap: Equatable, Sendable {
        var frame: GridFrame
        var rect: CGRect
        var name: String
    }

    /// What the island shows while an offer is open.
    struct Offer: Equatable, Sendable {
        /// The window that was snapped, at the frame it landed on.
        var window: DraggedWindow
        /// Its display, as an index into `displays`.
        var screen: Int
        /// The size it was snapped to: "Left Two Thirds", or "Your size".
        var placed: String
        /// The gap offered now.
        var gap: Gap
        /// The gaps after it, in order.
        var later: [GridFrame]
        /// The windows that could fill it, front to back, at most four.
        var candidates: [FillCandidate]
        /// Whether 1–4, the arrows, ⏎ and esc are Fill's: only after the
        /// keyboard palette. Otherwise the chips are clicked.
        var keyed = false
    }

    /// The offer open now; nil while closed.
    private(set) var current: Offer?
    /// The chip the pointer is on, or the arrows chose: the footprint shows
    /// its gap.
    private(set) var focused: Int?

    var isOpen: Bool { current != nil }

    /// A window Fill put in a gap, at the frame it landed on: what linked
    /// edges pair with the window snapped.
    @ObservationIgnored var onPlaced: (@MainActor (DraggedWindow) -> Void)?

    /// With no key, click or hover for this long, the offer goes.
    static let idleTimeout: Duration = .seconds(6)

    typealias Candidates = @MainActor () -> [CandidateWindow]
    /// Where a grid frame on a display lands a window: `SnapController.rect`.
    typealias Placement = @MainActor (GridFrame, DraggedWindow, Int) -> CGRect?
    /// Moves a window to a rect: `SnapCoordinator.apply(rect:to:)`.
    typealias Apply = @MainActor (CGRect, DraggedWindow) -> SnapController.Outcome

    @ObservationIgnored private let candidates: Candidates
    @ObservationIgnored private let displays: @MainActor () -> [CGRect]
    @ObservationIgnored private let placement: Placement
    @ObservationIgnored private let apply: Apply
    @ObservationIgnored private let island: Island
    @ObservationIgnored private let footprint: @MainActor (CGRect?) -> Void
    @ObservationIgnored private let sleep: @MainActor (Duration) async -> Void

    /// The keys' owner while an offer holds them.
    @ObservationIgnored private var keys: Int?
    /// Whether the footprint shows a gap of Fill's, so closing hides only its own.
    @ObservationIgnored private var showsFootprint = false
    /// The windows this offer has placed, or tried to: not offered again.
    @ObservationIgnored private var used: Set<CGWindowID> = []
    /// The six quiet seconds, under way; for tests to wait on.
    @ObservationIgnored private(set) var idle: Task<Void, Never>?

    init(candidates: @escaping Candidates,
         displays: @escaping @MainActor () -> [CGRect],
         rect: @escaping Placement,
         apply: @escaping Apply,
         island: Island,
         footprint: @escaping @MainActor (CGRect?) -> Void,
         sleep: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }) {
        self.candidates = candidates
        self.displays = displays
        self.placement = rect
        self.apply = apply
        self.island = island
        self.footprint = footprint
        self.sleep = sleep
    }

    // MARK: - Offering

    /// A window landed on `frame` of display `screen`: offer the space it
    /// left, if any, to the other windows there. `keyed` when the snap came
    /// from the keyboard palette, whose keys Fill goes on with; a shortcut's
    /// snap or a drop leaves them with the app in front. A second snap while
    /// an offer is open replaces it, taking or giving back the keys as it came.
    func offer(after window: DraggedWindow, frame: GridFrame, screen: Int, keyed: Bool = false) {
        // The snap happened; with the island busy, Fill keeps out of the way.
        guard island.mayOffer() else {
            close()
            return
        }
        used = []
        let gaps = FillPlan.gaps(after: frame)
        guard let first = gaps.first,
              var next = makeOffer(window: window, screen: screen, placed: Self.name(of: frame) ?? "Your size",
                                   gap: first, later: Array(gaps.dropFirst()), excluding: []) else {
            close()
            return
        }
        next.keyed = keyed
        let opening = current == nil
        current = next
        focus(nil)
        if opening { island.open() }
        if keyed, keys == nil {
            keys = island.takeKeys({ [weak self] code, modifiers in self?.handleKey(code, modifiers) ?? false },
                                   { [weak self] in self?.close() })
        } else if !keyed, let held = keys {
            keys = nil
            island.releaseKeys(held)
        }
        armIdle()
    }

    /// The offer for `gap`, or nil when no window is left to fill it.
    private func makeOffer(window: DraggedWindow, screen: Int, placed name: String, gap: GridFrame,
                           later: [GridFrame], excluding: Set<CGWindowID>) -> Offer? {
        let screens = displays()
        guard screens.indices.contains(screen), let rect = placement(gap, window, screen) else { return nil }
        // The snapped window by its number, or — caught focused, without
        // one — by its app and where it landed.
        let others = candidates().filter { listed in
            !excluding.contains(listed.windowID)
                && !(listed.pid == pid_t(window.id) && SnapCycle.isClose(listed.bounds, window.frame))
        }
        let chips = FillCandidates.list(others, screen: screens[screen], excluding: window.windowID ?? kCGNullWindowID)
        guard !chips.isEmpty else { return nil }
        return Offer(window: window, screen: screen, placed: name,
                     gap: Gap(frame: gap, rect: rect, name: Self.gapName(gap)),
                     later: later, candidates: chips, keyed: current?.keyed ?? false)
    }

    // MARK: - Input

    /// A key while a keyed offer is open: bare 1–4 fill the gap, ← → and ⏎
    /// choose, esc closes. Any other key — and any key with ⌘, ⌃, ⌥ or ⇧,
    /// ⌘2 being the app's shortcut, not chip 2 — is meant for another app,
    /// so the offer goes rather than hold every key for six seconds; it is
    /// taken, not passed on, or the island's panel would beep.
    @discardableResult
    func handleKey(_ code: UInt16, _ modifiers: NSEvent.ModifierFlags) -> Bool {
        guard let offer = current else { return false }
        // An arrow carries the numeric-pad and function flags: only these
        // four are the user's.
        guard modifiers.isDisjoint(with: [.command, .control, .option, .shift]) else {
            close()
            return true
        }
        if let digit = SnapKeys.Key.digits.prefix(FillCandidates.limit).firstIndex(of: code) {
            if offer.candidates.indices.contains(digit) { choose(digit) }
            return true
        }
        switch code {
        case SnapKeys.Key.escape:
            close()
        case SnapKeys.Key.left, SnapKeys.Key.right:
            let step = code == SnapKeys.Key.right ? 1 : -1
            let at = focused.map { $0 + step } ?? (step > 0 ? 0 : offer.candidates.count - 1)
            focus(min(max(at, 0), offer.candidates.count - 1))
            armIdle()
        case SnapKeys.Key.return, SnapKeys.Key.keypadEnter:
            if let focused { choose(focused) }
        default:
            close()
        }
        return true
    }

    /// The pointer on chip `index` or off it. Moving from one chip to the
    /// next, the next one's enter can come before the last one's exit.
    func hover(_ index: Int, _ inside: Bool) {
        guard current != nil else { return }
        if inside {
            focus(index)
        } else if focused == index {
            focus(nil)
        }
        armIdle()
    }

    /// Puts chip `index`'s window in the gap, then offers the next gap.
    func choose(_ index: Int) {
        guard let offer = current, offer.candidates.indices.contains(index) else { return }
        let listed = offer.candidates[index].window
        let window = DraggedWindow(id: Int(listed.pid), frame: listed.bounds, windowID: listed.windowID)
        used.insert(listed.windowID)

        guard let landing = apply(offer.gap.rect, window).landing else {
            // It would not go there: offer the gap to the others.
            advance(offer, gap: offer.gap.frame, later: offer.later)
            return
        }
        var landed = window
        landed.frame = landing.rect
        onPlaced?(landed)
        guard let next = offer.later.first else {
            close()
            return
        }
        advance(offer, gap: next, later: Array(offer.later.dropFirst()))
    }

    private func advance(_ offer: Offer, gap: GridFrame, later: [GridFrame]) {
        guard let next = makeOffer(window: offer.window, screen: offer.screen, placed: offer.placed,
                                   gap: gap, later: later, excluding: used) else {
            close()
            return
        }
        current = next
        focus(nil)
        armIdle()
    }

    // MARK: - Closing

    /// Closes the offer: the keys go back, the footprint goes, the island
    /// folds if it still shows Fill.
    func close() {
        idle?.cancel()
        idle = nil
        guard current != nil else { return }
        current = nil
        focus(nil)
        used = []
        if let keys { island.releaseKeys(keys) }
        keys = nil
        island.close()
    }

    /// What the island shows now. Another view taking it — an approval, the
    /// palette — or the island closing ends the offer.
    func islandShows(_ view: IslandView, open: Bool) {
        guard isOpen, view != .snapFill || !open else { return }
        close()
    }

    // MARK: - Helpers

    private func focus(_ index: Int?) {
        focused = index
        let gap = index.flatMap { i in current.flatMap { $0.candidates.indices.contains(i) ? $0.gap.rect : nil } }
        if let gap {
            showsFootprint = true
            footprint(gap)
        } else if showsFootprint {
            showsFootprint = false
            footprint(nil)
        }
    }

    /// Starts the six quiet seconds again. A wait overtaken by input is
    /// cancelled, and one that ends anyway closes nothing.
    private func armIdle() {
        idle?.cancel()
        idle = Task { [weak self, sleep] in
            await sleep(Self.idleTimeout)
            guard !Task.isCancelled else { return }
            self?.close()
        }
    }

    /// A grid frame's name in the catalogue — "Left Two Thirds" — or nil for
    /// one of the user's own.
    nonisolated static func name(of frame: GridFrame) -> String? {
        SnapCommand.defaults.first { $0.id.isGridMove && $0.target == frame }?.label
    }

    /// How the header names a gap: "the right third", or "the rest".
    nonisolated static func gapName(_ frame: GridFrame) -> String {
        name(of: frame).map { "the " + $0.lowercased() } ?? "the rest"
    }
}

// MARK: - Linked edges

/// Two windows placed side by side keep their shared edge: resizing one from
/// it carries the other (`LinkedEdges`).
///
/// A link is made when two windows land within 30 seconds of each other —
/// a snap and what Fill the rest put beside it, or two snaps — sharing an
/// edge. Only then is anything followed: one observer per app with a linked
/// window, for moves, resizes and closes, and the workspace for an app
/// quitting. Dragging a window away, resizing it from its far edge, closing
/// it or quitting its app ends the link, and the observers go with the last
/// one. Between the user's moves nothing runs.
///
/// Its own moves come back as notifications from the partner: a frame
/// within two points of the one it set, within 300 ms, is that echo and
/// moves nothing back.
///
/// The partner is moved directly, not through `SnapController.apply`: a
/// follow is the user's own drag carried over, many times a second while
/// the edge moves, and through the apply path each would be an undo step
/// and a lookup of the app's windows.
@MainActor
final class LinkedEdgesController {

    /// A window in one or more links. Holds its Accessibility element, so a
    /// `final class` kept in arrays (CLAUDE.md, Snapping).
    final class Member {
        let pid: pid_t
        let windowID: CGWindowID?
        let element: AnyObject
        /// Where it was last seen, y-down.
        var frame: CGRect
        /// A frame Luna just gave it, and until when a notification at that
        /// frame is its echo.
        var echo: (frame: CGRect, until: TimeInterval)?

        init(pid: pid_t, windowID: CGWindowID?, element: AnyObject, frame: CGRect) {
            self.pid = pid
            self.windowID = windowID
            self.element = element
            self.frame = frame
        }
    }

    final class Link {
        let a: Member
        let b: Member
        init(a: Member, b: Member) {
            self.a = a
            self.b = b
        }
        func has(_ m: Member) -> Bool { a === m || b === m }
        func partner(of m: Member) -> Member { a === m ? b : a }
    }

    /// An app's observer, while one of its windows is linked.
    private final class Observed {
        let pid: pid_t
        let token: any WindowObservation
        init(pid: pid_t, token: any WindowObservation) {
            self.pid = pid
            self.token = token
        }
    }

    /// Two windows that land this close together are a pair.
    static let pairing: TimeInterval = 30
    /// How long a move Luna made is expected back from the partner.
    static let echo: TimeInterval = 0.3
    /// What an app's observer listens for. Registered on the app's element,
    /// which reports its windows' moves and resizes as the window variants.
    /// A window closing is said by the window alone: each linked window is
    /// asked for `kAXUIElementDestroyedNotification` on its app's observer.
    static let notifications: Set<String> = [kAXWindowMovedNotification, kAXWindowResizedNotification,
                                             kAXUIElementDestroyedNotification]

    private(set) var links: [Link] = []
    /// A linked window closed, by the key snapping remembers its frames by.
    var onClosed: (@MainActor (WindowKey) -> Void)?
    /// What snapping leaves between two tiles (its padding): two windows
    /// that far apart share an edge, and a follow keeps them that far apart.
    var gap: @MainActor () -> CGFloat = { 0 }

    private let watch: any WindowWatch
    private let now: @MainActor () -> TimeInterval
    /// The windows placed in the last 30 seconds, where they landed. No
    /// element in these: a struct is fine.
    private var recent: [(window: DraggedWindow, at: TimeInterval)] = []
    private var observers: [Observed] = []
    /// The linked windows asked to say when they close.
    private var heardClosing: [Member] = []
    private var quits: (any WatchToken)?

    init(watch: any WindowWatch, now: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.watch = watch
        self.now = now
    }

    // MARK: - Linking

    /// A window landed: snapped to a grid frame, or put in a gap by Fill. It
    /// pairs with any window placed in the last 30 seconds it shares an
    /// edge with, and leaves a link it no longer fits.
    func placed(_ window: DraggedWindow) {
        let t = now()
        if let moved = member(for: window) {
            moved.frame = window.frame
            links.removeAll { $0.has(moved) && LinkedEdges.link(moved.frame, $0.partner(of: moved).frame, gap: gap()) == nil }
        }
        recent.removeAll { t - $0.at > Self.pairing || $0.window.key == window.key }
        for other in recent where LinkedEdges.link(window.frame, other.window.frame, gap: gap()) != nil {
            link(window, other.window)
        }
        recent.append((window, t))
        follow()
    }

    private func link(_ a: DraggedWindow, _ b: DraggedWindow) {
        guard let ma = member(for: a) ?? resolve(a), let mb = member(for: b) ?? resolve(b), ma !== mb,
              !links.contains(where: { $0.has(ma) && $0.has(mb) }) else { return }
        links.append(Link(a: ma, b: mb))
    }

    /// The member already linked for a window: by number, else by app and frame.
    private func member(for window: DraggedWindow) -> Member? {
        members.first { m in
            if let id = window.windowID, let mine = m.windowID { return id == mine }
            return m.pid == pid_t(window.id) && SnapCycle.isClose(m.frame, window.frame)
        }
    }

    /// A window's element, found by its app and frame; nil when
    /// Accessibility cannot reach it. A window already linked — known by its
    /// element, not by its number or old frame — is where it is now: its
    /// frame is brought up to date, and it leaves the links it no longer fits.
    private func resolve(_ window: DraggedWindow) -> Member? {
        let pid = pid_t(window.id)
        guard let element = watch.window(ofPID: pid, at: window.frame) else { return nil }
        if let known = members.first(where: { watch.isSame($0.element, element) }) {
            known.frame = window.frame
            links.removeAll { $0.has(known) && LinkedEdges.link(known.frame, $0.partner(of: known).frame, gap: gap()) == nil }
            return known
        }
        return Member(pid: pid, windowID: window.windowID, element: element, frame: window.frame)
    }

    private var members: [Member] {
        var seen: [Member] = []
        for link in links {
            for m in [link.a, link.b] where !seen.contains(where: { $0 === m }) { seen.append(m) }
        }
        return seen
    }

    // MARK: - Following

    /// Keeps one observer for each app with a linked window, each linked
    /// window asked on it to say when it closes, and the workspace while
    /// there is any link; none once the last link is gone.
    private func follow() {
        let linked = members
        // A window out of every link stops being heard closing.
        for gone in heardClosing where !linked.contains(where: { $0 === gone }) {
            observers.first { $0.pid == gone.pid }?.token.stopObserving(kAXUIElementDestroyedNotification, of: gone.element)
        }
        heardClosing.removeAll { m in !linked.contains { $0 === m } }
        let pids = Set(links.flatMap { [$0.a.pid, $0.b.pid] })
        for gone in observers where !pids.contains(gone.pid) { gone.token.invalidate() }
        observers.removeAll { !pids.contains($0.pid) }
        for pid in pids where !observers.contains(where: { $0.pid == pid }) {
            let token = watch.observe(pid: pid, notifications: Self.notifications) { [weak self] element, name in
                self?.heard(name, about: element, pid: pid)
            }
            if let token { observers.append(Observed(pid: pid, token: token)) }
        }
        for member in linked where !heardClosing.contains(where: { $0 === member }) {
            guard let observed = observers.first(where: { $0.pid == member.pid }),
                  observed.token.observe(kAXUIElementDestroyedNotification, of: member.element) else { continue }
            heardClosing.append(member)
        }
        if pids.isEmpty {
            quits?.invalidate()
            quits = nil
        } else if quits == nil {
            quits = watch.observeApps(launched: nil, terminated: { [weak self] pid in self?.quit(pid) })
        }
    }

    private func heard(_ notification: String, about element: AnyObject, pid: pid_t) {
        guard let moved = members.first(where: { $0.pid == pid && watch.isSame($0.element, element) }) else { return }
        defer { follow() }
        guard notification != kAXUIElementDestroyedNotification, let frame = watch.frame(of: moved.element) else {
            links.removeAll { $0.has(moved) }
            // Closed: what restore and undo remembered of it means nothing now.
            onClosed?(moved.windowID.map { .window($0) } ?? .app(Int(moved.pid)))
            return
        }
        let t = now()
        if let echo = moved.echo, t <= echo.until, SnapCycle.isClose(frame, echo.frame) {
            moved.frame = frame
            return
        }
        let old = moved.frame
        moved.frame = frame
        for link in links where link.has(moved) {
            let partner = link.partner(of: moved)
            switch LinkedEdges.follow(moved: old, to: frame, partner: partner.frame, gap: gap()) {
            case .move(let rect):
                // Expected before it is asked for: the partner's app may answer at once.
                partner.echo = (rect, t + Self.echo)
                let landed = watch.setFrame(rect, of: partner.element) ?? rect
                partner.frame = landed
                partner.echo = (landed, t + Self.echo)
            case .unlink:
                links.removeAll { $0 === link }
            case .none:
                break
            }
        }
    }

    private func quit(_ pid: pid_t) {
        links.removeAll { $0.a.pid == pid || $0.b.pid == pid }
        recent.removeAll { pid_t($0.window.id) == pid }
        follow()
    }

    /// Window snapping turned off: every link goes, and with them every
    /// observer and the workspace's. Windows placed once it is on again
    /// link as before.
    func stop() {
        links = []
        recent = []
        follow()
    }
}
