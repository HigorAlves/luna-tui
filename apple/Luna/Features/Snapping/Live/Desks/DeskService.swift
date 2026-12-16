import AppKit
import CoreData
import CoreGraphics
import SwiftData

/// A desk as the palette's Desks side, the menu bar and Settings list it:
/// enough to name it, key it and draw it, read once from its records.
struct DeskSummary: Equatable, Sendable, Identifiable {
    var id: UUID
    var name: String
    /// 1–9, the digit that puts it back (⌃⌥N, or N in the palette); 0 for none.
    var slot: Int
    /// Its apps, each once, left to right on the first display, then the next.
    var apps: [String]
    /// Each display's windows, display by display in `DisplayOrder`: what a
    /// thumbnail draws.
    var displays: [[Tile]]
    var windowCount: Int
    /// `DisplayShape.signature` of the displays it was saved on.
    var displayShape: String
    var openMissingApps: Bool
    var offerOnConnect: Bool

    /// A window in a thumbnail: its share of the display's usable area (0…1,
    /// y-down), and its app — the bundle ID, or the name of an app without
    /// one — which gives the tile its colour (`DeskThumbnail`): one colour
    /// per app on every display of a desk, never another app's in it.
    struct Tile: Equatable, Sendable {
        var rect: CGRect
        var app: String
    }
}

/// Something Up next offers to put out, until it is taken, dismissed or ten
/// minutes old. Nothing moves until it is taken.
enum DeskOffer: Equatable, Sendable {
    /// The displays a desk was saved on connected again: `display` is the
    /// one that arrived.
    case connected(desk: UUID, name: String, display: String)
    /// Focus stopped after putting a desk out: the windows as they were
    /// before it, held in memory by `DeskService` while this stands.
    case restoreBeforeFocus
}

/// Desks, live: the windows on every display saved under a name and a key,
/// and put back with one.
///
/// Saving reads the window server's list (owners and frames, never a title)
/// into `DeskRecord`s in the store. Putting back matches the desk with the
/// windows open now (`DeskMatcher`), opens the apps a desk asks for, and
/// moves each window through the one apply path (`SnapCoordinator.apply(rect:)`:
/// a desk's move is not a snap, so it offers no Fill the rest).
///
/// Every input is injected — the window list, the screens, the store, the
/// apply path, the app opener, the sleep and the clock — so the whole of it
/// runs in a test on fakes and an in-memory store. Nothing runs between the
/// user's actions: an offer ages by the clock it is read with, not a timer,
/// and the screens are heard from macOS (`watchScreens`), never polled.
@Observable
@MainActor
final class DeskService {

    /// What a put-back did.
    struct PutBackResult: Equatable, Sendable {
        /// Windows moved to where the desk has them.
        var placed: Int
        /// The desk's windows left as they were, by app, one entry a window:
        /// an app not running (or that showed no window in time), a window
        /// the app no longer has, a window that would not move.
        var unplaced: [String]
    }

    typealias Windows = @MainActor () -> [CandidateWindow]
    typealias Screens = @MainActor () -> [DeskScreen]
    /// Moves a window to a rect, y-down: `SnapCoordinator.apply(rect:to:)`.
    typealias Apply = @MainActor (CGRect, DraggedWindow) -> SnapController.Outcome
    /// Opens an app by bundle ID; false when it could not be.
    typealias Opener = @MainActor (String) async -> Bool

    /// The saved desks, keyed ones first by key, then the rest by name.
    private(set) var desks: [DeskSummary] = []
    /// The desks changed — saved, renamed, rekeyed, deleted, or arrived from
    /// iCloud: the desk keys follow which slots hold a desk.
    @ObservationIgnored var onChange: (@MainActor () -> Void)?
    /// A put-back placed a window — as listed, and where it landed: app
    /// rules leave it there.
    @ObservationIgnored var onPlaced: (@MainActor (CandidateWindow, CGRect) -> Void)?

    /// How long a put-back waits for an app it opened to show a window, and
    /// how often it looks.
    static let launchWait: Duration = .seconds(5)
    static let launchCheck: Duration = .milliseconds(250)
    /// How long Up next keeps offering a desk.
    static let offerLifetime: TimeInterval = 10 * 60

    @ObservationIgnored private let context: @MainActor () -> ModelContext
    @ObservationIgnored private let windows: Windows
    @ObservationIgnored private let screens: Screens
    @ObservationIgnored private let apply: Apply
    @ObservationIgnored private let open: Opener
    @ObservationIgnored private let sleep: @MainActor (Duration) async -> Void
    /// Lets the main actor go between two windows of a put-back.
    @ObservationIgnored private let pause: @MainActor () async -> Void
    @ObservationIgnored private let now: @MainActor () -> Date

    /// The displays as last heard: what a change is compared with.
    @ObservationIgnored private var lastScreens: [DeskScreen]
    @ObservationIgnored private var lastShape: String
    /// The display that connected last, and when, until a desk is offered
    /// for it or the displays gain or lose another.
    @ObservationIgnored private var arrived: (name: String, at: Date)?
    /// The offer standing, until when, and for the windows before focus,
    /// the windows: one goes with the other.
    private var made: Made?
    private struct Made {
        var offer: DeskOffer
        var until: Date
        var windows: DeskSnapshot? = nil
    }
    /// The put-back last started, for a caller to wait on: the next waits
    /// for it, so two never interleave.
    @ObservationIgnored private(set) var underWay: Task<PutBackResult?, Never>?
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []

    init(context: @escaping @MainActor () -> ModelContext,
         windows: @escaping Windows,
         screens: @escaping Screens,
         apply: @escaping Apply,
         open: @escaping Opener = { _ in false },
         sleep: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) },
         pause: @escaping @MainActor () async -> Void = { await Task.yield() },
         now: @escaping @MainActor () -> Date = { Date() }) {
        self.context = context
        self.windows = windows
        self.screens = screens
        self.apply = apply
        self.open = open
        self.sleep = sleep
        self.pause = pause
        self.now = now
        let shown = screens()
        lastScreens = shown
        lastShape = DisplayShape.signature(shown.map(\.frame))
        reload()
        // Posted by the store's coordinator as iCloud's changes are merged:
        // a desk saved on another Mac.
        observers.append(NotificationCenter.default.addObserver(forName: .NSPersistentStoreRemoteChange, object: nil,
                                                                queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        })
    }

    isolated deinit {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    // MARK: - Reading

    /// Reads every desk again: after a change here, one from iCloud, or the
    /// store reopening. Leaves `desks` alone when nothing changed.
    func reload() {
        let all = records()
        settleSharedKeys(all)
        let read = Self.ordered(all.map(Self.summary))
        guard read != desks else { return }
        desks = read
        onChange?()
    }

    /// A key puts back one desk, but two Macs can each save one on it and
    /// iCloud bring both: the newest keeps the key and the others are kept
    /// with none. Written, so the other Mac reads the same; decided by
    /// what both have — when each was made, then its id — so they agree.
    private func settleSharedKeys(_ all: [DeskRecord]) {
        var changed = false
        for slot in 1...9 {
            let sharing = all.filter { $0.slot == slot }
            guard sharing.count > 1 else { continue }
            let keeper = sharing.max { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) }
            for other in sharing where other !== keeper { other.slot = 0 }
            changed = true
        }
        if changed { try? context().save() }
    }

    private func records() -> [DeskRecord] {
        (try? context().fetch(FetchDescriptor<DeskRecord>())) ?? []
    }

    private func record(_ id: UUID) -> DeskRecord? {
        records().first { $0.id == id }
    }

    /// Keyed desks by key, 1 to 9, then the rest by name.
    nonisolated static func ordered(_ desks: [DeskSummary]) -> [DeskSummary] {
        desks.sorted { a, b in
            switch (a.slot > 0, b.slot > 0) {
            case (true, true): a.slot < b.slot
            case (true, false): true
            case (false, true): false
            case (false, false): a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
        }
    }

    /// A desk's windows in a fixed order — display, then left to right, top
    /// to bottom — since a relationship keeps none.
    private static func windows(of desk: DeskRecord) -> [DeskWindowRecord] {
        (desk.windows ?? []).sorted {
            ($0.displayIndex, $0.x, $0.y, $0.bundleId, $0.orderInApp) < ($1.displayIndex, $1.x, $1.y, $1.bundleId, $1.orderInApp)
        }
    }

    private static func summary(_ desk: DeskRecord) -> DeskSummary {
        let windows = windows(of: desk)
        var apps: [String] = []
        for w in windows where !apps.contains(w.appName) { apps.append(w.appName) }
        let saved = desk.displayShape.isEmpty ? 0 : desk.displayShape.split(separator: "|").count
        let count = max(saved, (windows.map(\.displayIndex).max() ?? -1) + 1)
        var displays = Array(repeating: [DeskSummary.Tile](), count: count)
        for w in windows where w.displayIndex >= 0 {
            displays[w.displayIndex].append(.init(rect: CGRect(x: w.x, y: w.y, width: w.w, height: w.h),
                                                  app: w.bundleId.isEmpty ? w.appName : w.bundleId))
        }
        return DeskSummary(id: desk.id, name: desk.name, slot: desk.slot, apps: apps, displays: displays,
                           windowCount: windows.count, displayShape: desk.displayShape,
                           openMissingApps: desk.openMissingApps, offerOnConnect: desk.offerOnConnect)
    }

    /// A saved desk's windows, as putting it back would place them; nil for
    /// a desk no longer saved.
    func snapshot(of id: UUID) -> DeskSnapshot? {
        record(id).map(Self.snapshot(of:))
    }

    private static func snapshot(of desk: DeskRecord) -> DeskSnapshot {
        DeskSnapshot(displayShape: desk.displayShape, windows: windows(of: desk).map {
            DeskSnapshot.Window(bundleId: $0.bundleId, appName: $0.appName, orderInApp: $0.orderInApp,
                                displayIndex: $0.displayIndex, x: $0.x, y: $0.y, w: $0.w, h: $0.h)
        })
    }

    // MARK: - Saving

    /// The windows on screen now, as a desk keeps them: what saving writes,
    /// and what focus can hold in memory to put back afterwards.
    func capture() -> DeskSnapshot {
        DeskSnapshot.capture(windows(), screens: screens())
    }

    /// Saves the windows as they are as a desk. A key puts back one desk, so
    /// a desk already on `slot` gives it up.
    @discardableResult
    func save(name: String, slot: Int) -> DeskSummary? {
        let snapshot = capture()
        let context = context()
        let key = (0...9).contains(slot) ? slot : 0
        if key > 0 { for other in records() where other.slot == key { other.slot = 0 } }
        let desk = DeskRecord(name: name, slot: key, displayShape: snapshot.displayShape, createdAt: now())
        context.insert(desk)
        for w in snapshot.windows {
            let window = DeskWindowRecord(bundleId: w.bundleId, appName: w.appName, orderInApp: w.orderInApp,
                                          displayIndex: w.displayIndex, x: w.x, y: w.y, w: w.w, h: w.h)
            context.insert(window)
            window.desk = desk
        }
        try? context.save()
        reload()
        return desks.first { $0.id == desk.id }
    }

    /// ⌘S in the palette: "Desk N" on the next free key, no name asked.
    @discardableResult
    func saveNext() -> DeskSummary? {
        save(name: nextName, slot: nextFreeSlot)
    }

    /// The lowest key no desk has; 0 with all nine taken.
    var nextFreeSlot: Int {
        let taken = Set(desks.map(\.slot))
        return (1...9).first { !taken.contains($0) } ?? 0
    }

    /// What a desk saved now is called unless named: "Desk 2" for the
    /// second key, "Desk 10" once there is none.
    var nextName: String {
        let slot = nextFreeSlot
        return "Desk \(slot > 0 ? slot : desks.count + 1)"
    }

    // MARK: - Changing

    func rename(_ id: UUID, to name: String) {
        change(id) { $0.name = name }
    }

    /// Gives the desk key `slot` (0 for none), taking it from any desk that has it.
    func setSlot(_ id: UUID, _ slot: Int) {
        let key = (0...9).contains(slot) ? slot : 0
        if key > 0 { for other in records() where other.slot == key && other.id != id { other.slot = 0 } }
        change(id) { $0.slot = key }
    }

    func setOpenMissingApps(_ id: UUID, _ on: Bool) {
        change(id) { $0.openMissingApps = on }
    }

    func setOfferOnConnect(_ id: UUID, _ on: Bool) {
        change(id) { $0.offerOnConnect = on }
    }

    func delete(_ id: UUID) {
        guard let desk = record(id) else { return }
        context().delete(desk)
        try? context().save()
        if made?.offer.deskID == id { made = nil }
        reload()
    }

    private func change(_ id: UUID, _ body: (DeskRecord) -> Void) {
        guard let desk = record(id) else { return }
        body(desk)
        try? context().save()
        reload()
    }

    // MARK: - Putting back

    /// Puts desk `id` back; nil when there is no such desk. Its offer, if
    /// Up next was making one, is taken.
    func putBack(_ id: UUID) async -> PutBackResult? {
        guard let desk = record(id) else { return nil }
        if made?.offer.deskID == id { made = nil }
        return await putBack(Self.snapshot(of: desk), openMissingApps: desk.openMissingApps)
    }

    /// Puts `snapshot`'s windows back on the displays connected now: each
    /// saved window to the same app's window in the same place front to back,
    /// one a turn of the main actor, in the desk's order.
    /// With `openMissingApps`, an app with no window open is opened first and
    /// waited for — five seconds at most — before the plan is made.
    func putBack(_ snapshot: DeskSnapshot, openMissingApps: Bool = false) async -> PutBackResult {
        let shown = screens()
        var running = windows()
        var plan = DeskMatcher.plan(snapshot, running: running, screens: shown)
        if openMissingApps, !plan.missingApps.isEmpty {
            await openAndWait(plan.missingApps)
            running = windows()
            plan = DeskMatcher.plan(snapshot, running: running, screens: shown)
        }
        var unplaced = plan.unmatched.map(\.appName)
        var placed = 0
        for (i, move) in plan.moves.enumerated() {
            // One window a turn: each move is a few synchronous Accessibility
            // calls into another app, and a big desk all at once would
            // hold the main actor — the island — until the last had moved.
            if i > 0 { await pause() }
            let window = DraggedWindow(id: Int(move.pid), frame: move.current, windowID: move.windowID)
            if let landing = apply(move.target, window).landing {
                placed += 1
                if let listed = running.first(where: { $0.windowID == move.windowID }) { onPlaced?(listed, landing.rect) }
            } else {
                unplaced.append(running.first { $0.windowID == move.windowID }?.ownerName ?? "")
            }
        }
        return PutBackResult(placed: placed, unplaced: unplaced)
    }

    /// From a key, a click or the menu: puts desk `id` back after any
    /// put-back under way. The task is the caller's to await, or not.
    @discardableResult
    func startPutBack(_ id: UUID) -> Task<PutBackResult?, Never> {
        let previous = underWay
        let task = Task { [weak self] () -> PutBackResult? in
            _ = await previous?.value
            return await self?.putBack(id)
        }
        underWay = task
        return task
    }

    /// Up next's "Put your windows back as they were?" pressed: the windows
    /// before focus go back, after any put-back under way, and the offer is
    /// taken. Nil, and nothing done, with no such offer standing. An app
    /// quit since is not opened again: only what is open moves.
    @discardableResult
    func startRestore() -> Task<PutBackResult?, Never>? {
        guard let windows = takeRestore() else { return nil }
        let previous = underWay
        let task = Task { [weak self] () -> PutBackResult? in
            _ = await previous?.value
            return await self?.putBack(windows)
        }
        underWay = task
        return task
    }

    /// ⌃⌥N: the desk on key `slot`; nil, and nothing done, with none there.
    @discardableResult
    func startPutBack(slot: Int) -> Task<PutBackResult?, Never>? {
        guard slot > 0, let desk = desks.first(where: { $0.slot == slot }) else { return nil }
        return startPutBack(desk.id)
    }

    /// Opens each app, then looks every quarter second, five seconds at
    /// most, until each one opened shows a window. Runs only during a put-back.
    private func openAndWait(_ bundles: [String]) async {
        var waiting: [String] = []
        for bundle in bundles where await open(bundle) { waiting.append(bundle) }
        var waited: Duration = .zero
        while !waiting.isEmpty, waited < Self.launchWait {
            await sleep(Self.launchCheck)
            waited += Self.launchCheck
            let showing = Set(windows().compactMap(\.bundleId))
            waiting.removeAll { showing.contains($0) }
        }
    }

    // MARK: - Offers

    /// What Up next offers now; nil once it is ten minutes old. Read with the
    /// clock, so an old offer goes without a timer to take it.
    var offer: DeskOffer? {
        guard let made, now() < made.until else { return nil }
        return made.offer
    }

    func dismissOffer() {
        made = nil
    }

    /// Focus stopped after putting a desk out: Up next offers `windows`, the
    /// windows as they were before it, for ten minutes. Kept in memory only.
    func offerRestore(_ windows: DeskSnapshot) {
        made = Made(offer: .restoreBeforeFocus, until: now().addingTimeInterval(Self.offerLifetime), windows: windows)
    }

    /// The windows before focus, taken off Up next; nil when that is not the
    /// offer standing.
    func takeRestore() -> DeskSnapshot? {
        guard offer == .restoreBeforeFocus, let windows = made?.windows else { return nil }
        made = nil
        return windows
    }

    /// The displays changed (`didChangeScreenParametersNotification`). A
    /// display that has just connected, and the arrangement it makes that a
    /// desk was saved on and asks to be offered on, puts that desk in Up
    /// next, once; any other new arrangement takes a standing desk offer
    /// away. A resolution or an arrangement changed, or a display unplugged,
    /// is no display connecting, and offers nothing. The windows before focus
    /// stay offered whatever the displays do: that offer holds the only copy
    /// of them.
    func screensChanged() {
        let shown = screens()
        let shape = DisplayShape.signature(shown.map(\.frame))
        let before = lastScreens
        lastScreens = shown
        if shown.map(\.name).sorted() != before.map(\.name).sorted() {
            arrived = Self.arrival(from: before, to: shown).map { ($0, now()) }
        }
        guard shape != lastShape else { return }
        lastShape = shape
        guard offer != .restoreBeforeFocus else { return }
        guard let arrival = arrived, now().timeIntervalSince(arrival.at) < Self.arrivalNews,
              let desk = desks.first(where: { $0.offerOnConnect && $0.displayShape == shape }) else {
            made = nil
            return
        }
        arrived = nil
        made = Made(offer: .connected(desk: desk.id, name: desk.name, display: arrival.name),
                    until: now().addingTimeInterval(Self.offerLifetime))
    }

    /// How long a display that connected is news: macOS may place it
    /// somewhere first and where it was a moment later.
    static let arrivalNews: TimeInterval = 30

    /// The display in `now` that `before` did not have, by name — of two
    /// with one name, the one more — in `DisplayOrder`; nil when one only went.
    nonisolated static func arrival(from before: [DeskScreen], to now: [DeskScreen]) -> String? {
        var known = before.map(\.name)
        for screen in DeskMatcher.ordered(now) {
            guard let i = known.firstIndex(of: screen.name) else { return screen.name }
            known.remove(at: i)
        }
        return nil
    }

    /// Hears macOS say the displays changed, from now on. Live only: a
    /// notification, nothing polled.
    func watchScreens() {
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.screensChanged() }
        })
    }
}

extension DeskOffer {
    /// The desk it would put back; nil for the windows before focus, which
    /// are no saved desk.
    var deskID: UUID? {
        switch self {
        case .connected(let desk, _, _): desk
        case .restoreBeforeFocus: nil
        }
    }
}

// MARK: - Live

extension DeskService {

    /// The displays as desks see them, y-down, with their names.
    static func liveScreens() -> [DeskScreen] {
        let desktop = DesktopSpace.current
        return NSScreen.screens.map {
            DeskScreen(frame: desktop.flipped($0.frame), usable: desktop.flipped($0.visibleFrame), name: $0.localizedName)
        }
    }

    /// Opens an app by bundle ID, in the background: the desk puts its
    /// window where it goes, so the app need not come forward.
    static func openApp(_ bundleId: String) async -> Bool {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) else { return false }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        return await withCheckedContinuation { continuation in
            NSWorkspace.shared.openApplication(at: url, configuration: configuration) { app, error in
                continuation.resume(returning: app != nil && error == nil)
            }
        }
    }
}
