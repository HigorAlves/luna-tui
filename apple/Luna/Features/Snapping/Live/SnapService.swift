import Foundation
import CoreGraphics
import AppKit

/// Owns the snapping stack and is what the island and Settings talk to.
///
/// Everything that touches the Accessibility API is behind `#if !APPSTORE`; this
/// object exists in both builds so the view layer does not need to be
/// conditionally compiled, and simply reports `isAvailable == false` in the
/// sandboxed one.
@Observable
@MainActor
final class SnapService {

    static let shared = SnapService()

    // MARK: - Availability

    /// Whether this build can move windows at all.
    var isAvailable: Bool {
        #if APPSTORE
        false
        #else
        true
        #endif
    }

    /// Whether macOS has granted the permission the feature needs.
    var hasPermission: Bool {
        #if APPSTORE
        false
        #else
        AccessibilityBridge.isTrusted
        #endif
    }

    /// Whether a snap may go ahead now: the permission, read at each press so
    /// a grant made in System Settings counts from the next one. The test
    /// host moves fakes, so it needs none; a test sets it to see the notice.
    @ObservationIgnored var permitted: @MainActor () -> Bool = { SnapService.livePermitted() }

    nonisolated static func livePermitted() -> Bool {
        #if APPSTORE
        false
        #else
        HookServer.isTestHost || AccessibilityBridge.isTrusted
        #endif
    }

    /// What the notice's ⏎ and its button do instead of asking macOS: a test's.
    @ObservationIgnored var onRequestPermission: (@MainActor () -> Void)?

    /// macOS's own drag-to-edge tiling competes for the same gesture, and the
    /// notch is the top edge. Reported so Settings can say so rather than
    /// letting the two fight silently.
    var systemEdgeTilingEnabled: Bool {
        let d = UserDefaults(suiteName: "com.apple.WindowManager")
        // Absent means the system default, which is on.
        guard let value = d?.object(forKey: "EnableTilingByEdgeDrag") as? Bool else { return true }
        return value
    }

    // MARK: - Where settings are kept

    /// Each setting's UserDefaults key. The first three are the ones every
    /// earlier build wrote: renaming one forgets the user's choice.
    enum Key: String {
        case commands = "snapCommands", padding = "snapPadding", enabled = "snapEnabled"
        case layouts = "snapLayouts", slots = "snapSlots", repeatBehaviour = "snapRepeat"
        case showFootprint = "snapShowFootprint", portraitThirds = "snapPortraitThirds"
        case rules = "snapRules", sessionEditor = "snapSessionEditor", focusDeskID = "snapFocusDesk"
        case hideWhileFocusing = "snapHideWhileFocusing"
    }

    private let defaults: UserDefaults
    /// False in the test host, which runs as Luna.app and would overwrite the
    /// user's own settings.
    private let persists: Bool

    // MARK: - Configuration

    var commands: [SnapCommand] = SnapCommand.defaults {
        didSet {
            store(json: commands, .commands)
            rebindShortcuts()
        }
    }

    var padding: CGFloat = 0 { didSet { store(Double(padding), .padding) } }
    /// "Enable window snapping". Off, nothing of snapping's runs or is
    /// offered: no key is bound, app rules and linked edges let go, an open
    /// Fill closes, and Up next's desk offers, the menu bar's items, the
    /// focus desk and the terminal beside the editor read it and hold.
    var isEnabled: Bool = true {
        didSet {
            store(isEnabled, .enabled)
            rebindShortcuts()
            appRules?.update()
            if !isEnabled {
                links?.stop()
                fill?.close()
            }
        }
    }

    /// The desk Up next offers, while snapping is on: held, not dropped,
    /// while it is off.
    var deskOffer: DeskOffer? { isEnabled ? desks?.offer : nil }

    /// The editor Open terminal puts the session's terminal beside, while
    /// snapping is on; nil off, when the terminal opens as it always did.
    var tilingEditor: String? { isEnabled ? sessionEditor : nil }

    /// The user's own layouts, drawn in Settings → Snapping → Layouts.
    var layouts: [SnapLayout] = [] {
        didSet {
            store(json: layouts, .layouts)
            resolveCards()
            // A rename or a zone drawn changes no key: bound again only when
            // a layout's shortcut, or the layouts themselves, change.
            if oldValue.map(\.id) != layouts.map(\.id) || oldValue.map(\.shortcut) != layouts.map(\.shortcut) {
                rebindShortcuts()
            }
        }
    }

    /// What the palette's eight slots hold.
    var slots: PaletteSlots = .default {
        didSet {
            store(json: slots, .slots)
            resolveCards()
        }
    }

    /// What pressing a shortcut again does.
    var repeatBehaviour: RepeatBehaviour = .cycleSizes { didSet { store(repeatBehaviour.rawValue, .repeatBehaviour) } }
    /// Show where the window lands while the palette is open.
    var showFootprint = true { didSet { store(showFootprint, .showFootprint) } }
    /// Thirds run top to bottom on a portrait display.
    var portraitThirds = true { didSet { store(portraitThirds, .portraitThirds) } }
    /// Where each app's new windows go.
    var rules: [AppRule] = [] {
        didSet {
            store(json: rules, .rules)
            appRules?.update()
        }
    }
    /// The editor a session's terminal opens beside, by bundle ID; nil for off.
    var sessionEditor: String? { didSet { store(sessionEditor, .sessionEditor) } }
    /// The desk put out when focus begins; nil for none.
    var focusDeskID: UUID? { didSet { store(focusDeskID?.uuidString, .focusDeskID) } }
    /// Apps hidden while focusing, by bundle ID.
    var hideWhileFocusing: [String] = [] { didSet { store(hideWhileFocusing, .hideWhileFocusing) } }

    /// The eight cards the palette shows: the slots, with the user's layouts
    /// filled in. Kept, not worked out per hover: the drag asks on every tick.
    private(set) var cards: [PaletteCard] = PaletteSlots.default.resolved(layouts: [])

    private func resolveCards() {
        cards = slots.resolved(layouts: layouts)
        palette.cards = cards
    }

    // MARK: - Live state

    /// Everything the palette view draws, and the only thing it reads.
    let palette = SnapPaletteModel()

    var isPresenting: Bool { session?.isPresenting ?? false }
    var lastFailure: String? { coordinator?.lastFailure }

    private(set) var session: SnapSession?
    private(set) var coordinator: SnapCoordinator?
    /// Fill the rest, once the island has handed over what only it can do
    /// (`attachFill`). The `.snapFill` view reads it.
    private(set) var fill: FillController?
    /// Edges two windows share, carried together; nil in the App Store build
    /// and the test host, where no other app's window is followed.
    @ObservationIgnored private(set) var links: LinkedEdgesController?
    /// App rules, placing ruled apps' new windows; nil in the same two places.
    @ObservationIgnored private(set) var appRules: AppRulesController?
    /// Desks, once attached: the Desks side, ⌃⌥1–9, the menu bar and Up
    /// next put them back through it. Nil in the App Store build and the
    /// test host, where no other app's window is moved.
    private(set) var desks: DeskService?
    /// Windows parked in the notch, once the island has handed over what
    /// only it can do (`attachShelf`); nil in the App Store build and the
    /// test host. The closed island's rung counts them, `.parked` lists them.
    private(set) var shelf: ParkedShelf?
    /// Focus putting out `focusDeskID`'s desk and hiding `hideWhileFocusing`;
    /// nil wherever desks are: the App Store build and the test host.
    @ObservationIgnored private(set) var focusDesk: FocusDesk?
    /// Luna coming to the front: when a permission given meanwhile is seen.
    @ObservationIgnored private var activation: NSObjectProtocol?

    /// The keyboard palette opened or closed: the island expands `.snapping`,
    /// takes key and feeds `handleKey`, and lets go when it closes.
    @ObservationIgnored var onKeyboardPaletteChange: ((Bool) -> Void)?
    /// The saved desks, in the order the Desks side lists them.
    @ObservationIgnored var deskList: @MainActor () -> [DeskSummary] = { [] }
    /// Put back the desk at this place in `deskList`.
    @ObservationIgnored var onPutDeskBack: ((Int) -> Void)?
    /// Save the windows as they are as a new desk.
    @ObservationIgnored var onSaveDesk: (() -> Void)?
    /// Each display's name, in `DisplayOrder`: what the chips say.
    @ObservationIgnored var displayNames: @MainActor () -> [String] = { SnapService.liveDisplayNames() }

    // MARK: - Init

    @ObservationIgnored private let pomodoro: PomodoroEngine
    @ObservationIgnored private let footprint: SnapFootprint
    #if !APPSTORE
    @ObservationIgnored private let hotkeys: GlobalHotkeyCenter

    init(defaults: UserDefaults = .standard, persists: Bool = !HookServer.isTestHost,
         pomodoro: PomodoroEngine = .shared, footprint: SnapFootprint = .shared, hotkeys: GlobalHotkeyCenter = .shared) {
        self.defaults = defaults
        self.persists = persists
        self.pomodoro = pomodoro
        self.footprint = footprint
        self.hotkeys = hotkeys
        load(defaults)
    }
    #else
    init(defaults: UserDefaults = .standard, persists: Bool = !HookServer.isTestHost,
         pomodoro: PomodoroEngine = .shared, footprint: SnapFootprint = .shared) {
        self.defaults = defaults
        self.persists = persists
        self.pomodoro = pomodoro
        self.footprint = footprint
        load(defaults)
    }
    #endif

    /// What was kept: a value that is missing, or that does not read, keeps its default.
    private func load(_ defaults: UserDefaults) {
        bindHotkeys = { [weak self] in self?.bindLive($0, $1) ?? [:] }
        suspendHotkeys = { [weak self] in self?.suspendLive($0) ?? [:] }
        let d = defaults
        if let v = d.object(forKey: Key.padding.rawValue) as? Double { padding = CGFloat(v) }
        if let v = d.object(forKey: Key.enabled.rawValue) as? Bool { isEnabled = v }
        if let decoded = Self.read([SnapCommand].self, Key.commands, from: d) {
            commands = Self.merged(stored: decoded, others: Self.otherShortcuts(from: d).map(\.shortcut))
        }
        // A value that is missing, or that does not read, keeps its default.
        if let v = Self.read([SnapLayout].self, .layouts, from: d) { layouts = v.compactMap { $0.validated() } }
        if let v = Self.read(PaletteSlots.self, .slots, from: d) { slots = v }
        if let raw = d.object(forKey: Key.repeatBehaviour.rawValue) as? String,
           let v = RepeatBehaviour(rawValue: raw) { repeatBehaviour = v }
        if let v = d.object(forKey: Key.showFootprint.rawValue) as? Bool { showFootprint = v }
        if let v = d.object(forKey: Key.portraitThirds.rawValue) as? Bool { portraitThirds = v }
        if let v = Self.read([AppRule].self, .rules, from: d) { rules = v }
        sessionEditor = d.object(forKey: Key.sessionEditor.rawValue) as? String
        focusDeskID = (d.object(forKey: Key.focusDeskID.rawValue) as? String).flatMap(UUID.init(uuidString:))
        if let v = d.object(forKey: Key.hideWhileFocusing.rawValue) as? [String] { hideWhileFocusing = v }
        cards = slots.resolved(layouts: layouts)
        palette.cards = cards
    }

    private static func read<Value: Decodable>(_ type: Value.Type, _ key: Key, from d: UserDefaults) -> Value? {
        d.data(forKey: key.rawValue).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }

    private func store(_ value: Any?, _ key: Key) {
        guard persists else { return }
        if let value { defaults.set(value, forKey: key.rawValue) } else { defaults.removeObject(forKey: key.rawValue) }
    }

    private func store(json value: some Encodable, _ key: Key) {
        guard persists, let data = try? JSONEncoder().encode(value) else { return }
        defaults.set(data, forKey: key.rawValue)
    }

    /// Stored commands can be stale — a Luna update may add a command the saved
    /// list has never heard of, or change a default. Merge by id so new commands
    /// arrive with their defaults instead of silently going missing, and a
    /// binding still on a retired default moves to today's.
    ///
    /// The user's own bindings win: a new or moved default that another
    /// command already uses — or `others`, the island's and Writing's
    /// shortcuts — arrives unbound rather than taking the key from it.
    static func merged(stored: [SnapCommand], others: [KeyboardShortcut] = []) -> [SnapCommand] {
        let byID = Dictionary(stored.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var kept: [SnapCommand.ID: KeyboardShortcut?] = [:]
        for fallback in SnapCommand.defaults {
            guard let mine = byID[fallback.id] else { continue }
            if let s = mine.shortcut, s == SnapCommand.retiredDefaults[fallback.id] { continue }
            kept[fallback.id] = mine.shortcut
        }
        let taken = Set(kept.values.compactMap { $0 }).union(others)
        return SnapCommand.defaults.map { fallback in
            var command = fallback
            if let mine = kept[fallback.id] {
                // The target and grouping are ours, not the user's — only the
                // shortcut is theirs to change.
                command.shortcut = mine
            } else if let s = fallback.shortcut, taken.contains(s) {
                command.shortcut = nil
            }
            return command
        }
    }

    // MARK: - Luna's other shortcuts

    /// The island's shortcut, Writing's two, Ask Luna's, Open Chat's and
    /// Talk to Chat's, each only while it is on: Luna's too, so a snapping
    /// key is never given one of them.
    nonisolated static func otherShortcuts(island: KeyboardShortcut?, writing: WritingSettings,
                                           actions: ActionSettings) -> [NamedShortcut] {
        var others: [NamedShortcut] = []
        if let island { others.append(NamedShortcut(name: "The island's shortcut", shortcut: island)) }
        if writing.polishOn { others.append(NamedShortcut(name: "Writing's Polish", shortcut: writing.polishShortcut)) }
        if writing.speakOn { others.append(NamedShortcut(name: "Writing's Speak", shortcut: writing.speakShortcut)) }
        for key in ActionSettings.Key.allCases where actions[keyPath: key.on] {
            others.append(NamedShortcut(name: key.name, shortcut: actions[keyPath: key.shortcut]))
        }
        return others
    }

    /// The same, as Settings has them now: what the recorders check against.
    static func otherShortcuts(of state: IslandState) -> [NamedShortcut] {
        otherShortcuts(island: state.hotkeyEnabled
                           ? KeyboardShortcut(keyCode: state.hotkeyCode, modifiers: NSEvent.ModifierFlags(rawValue: state.hotkeyFlags))
                           : nil,
                       writing: state.writing, actions: state.actions)
    }

    /// The same, read from `d` as `IslandState` reads it — at launch, before
    /// `IslandState` is asked for, so a new default does not take one.
    nonisolated static func otherShortcuts(from d: UserDefaults) -> [NamedShortcut] {
        let island = (Preference.hotkeyEnabled.read(Bool.self, from: d) ?? false)
            ? KeyboardShortcut(keyCode: UInt16(Preference.hotkeyCode.read(Int.self, from: d) ?? 45),
                               modifiers: NSEvent.ModifierFlags(rawValue: UInt(Preference.hotkeyFlags.read(Int.self, from: d)
                                   ?? Int(NSEvent.ModifierFlags([.command, .shift]).rawValue))))
            : nil
        return otherShortcuts(island: island, writing: WritingSettings.load(from: d), actions: ActionSettings.load(from: d))
    }

    // MARK: - Wiring

    /// Called once by `IslandWindowController`, which owns the event sources.
    func attach(probe: @escaping SnapSession.Probe,
                track: @escaping SnapSession.Tracker,
                notchRect: @escaping @MainActor () -> CGRect,
                onPresentingChange: @escaping (Bool) -> Void) {
        let coordinator = Self.makeCoordinator(
            padding: { [weak self] in self?.padding ?? 0 },
            commands: { [weak self] in self?.commands ?? SnapCommand.defaults },
            repeatBehaviour: { [weak self] in self?.repeatBehaviour ?? .cycleSizes },
            portraitThirds: { [weak self] in self?.portraitThirds ?? true })
        attach(probe: probe, track: track, notchRect: notchRect,
               displays: { DesktopSpace.current.usableAreas.count },
               // ⇧ is read on the poll tick that feeds the drag, which runs at
               // full rate while a button is down: no monitor of its own.
               shiftDown: { NSEvent.modifierFlags.contains(.shift) },
               coordinator: coordinator,
               appQuits: { heard in SnapService.liveQuits(heard) })
        self.onPresentingChange = onPresentingChange
        rebindShortcuts()
        startAppRules(controller: coordinator.controller)
        startDesks(coordinator: coordinator)
        startSessionTiling(coordinator: coordinator)
    }

    /// The wiring itself, with every input handed in: the live ones from
    /// `attach`, a test's fakes. The palette, the drag's release and the
    /// palette key all reach windows through `coordinator`.
    func attach(probe: @escaping SnapSession.Probe,
                track: @escaping SnapSession.Tracker,
                notchRect: @escaping @MainActor () -> CGRect,
                displays: @escaping @MainActor () -> Int,
                shiftDown: @escaping @MainActor () -> Bool,
                now: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
                coordinator: SnapCoordinator,
                appQuits: @MainActor (_ heard: @escaping @MainActor (pid_t) -> Void) -> (any WatchToken)? = { _ in nil }) {
        let session = SnapSession(
            probe: probe,
            track: track,
            // Screen (y-up) into island-local (y-down) happens in the session,
            // then the same constants the palette is drawn from. Measuring the
            // drawn frames with a GeometryReader was tried first:
            // `frame(in: .global)` inside the island's hosting view reported
            // the grid 63pt above where it was drawn, so every hover silently
            // missed. Constants shared by the drawing and the hit-test cannot
            // disagree.
            notchRect: notchRect,
            cards: { [weak self] in self?.cards ?? PaletteSlots.default.resolved(layouts: []) },
            displays: displays,
            shiftDown: shiftDown,
            now: now
        )
        session.onRelease = { [weak coordinator] release, window in
            guard let coordinator else { return }
            switch release {
            case .frame(let frame, let display): coordinator.apply(frame: frame, to: window, display: display)
            case .park: coordinator.park(window)
            }
        }
        coordinator.onPalette = { [weak self] in self?.openKeyboardPalette() }
        coordinator.permitted = { [weak self] in self?.permitted() ?? true }
        coordinator.onNeedsPermission = { [weak self] in self?.showPermissionNotice() }
        coordinator.layouts = { [weak self] in self?.layouts ?? [] }
        // An app quitting: restore and undo forget its windows.
        quits = appQuits { [weak controller = coordinator.controller] pid in controller?.forgetApp(Int(pid)) }
        self.session = session
        self.coordinator = coordinator
    }

    /// Apps quitting, heard while Luna runs: what restore and undo keep of
    /// their windows goes with them. A notification, nothing polled.
    @ObservationIgnored private var quits: (any WatchToken)?

    /// The workspace's word that an app quit: direct build, outside the test
    /// host (which runs as Luna, among the user's own apps).
    static func liveQuits(_ heard: @escaping @MainActor (pid_t) -> Void) -> (any WatchToken)? {
        #if APPSTORE
        nil
        #else
        HookServer.isTestHost ? nil : WorkspaceApps(launched: nil, terminated: heard)
        #endif
    }

    @ObservationIgnored private var onPresentingChange: ((Bool) -> Void)?
    @ObservationIgnored private var wasPresenting = false

    /// Fed by the 60 Hz poll so the island can open and close with the palette,
    /// and the palette model follows the drag.
    func pollPresentation() {
        let now = isPresenting
        let changed = now != wasPresenting
        if changed {
            wasPresenting = now
            if now { preparePalette(for: session?.window) }
            // A window carried to the notch before the permission is granted:
            // the notice, not cards that could not move it.
            if now, !permitted() { showPermissionNotice() }
        }
        // The model follows the drag only while the palette is open, and once
        // more as it closes to let go of what it showed.
        if palette.mode == .drag, now || changed { followDrag() }
        if changed { onPresentingChange?(now) }
        // Let go: the notice keeps the island, and takes the keys, now the
        // dragged app has given them back.
        if changed, !now, palette.mode == .permission { showPermissionNotice() }
    }

    // MARK: - The palette model

    /// What the palette needs that does not change while it is open, for
    /// the window it acts on.
    private func preparePalette(for window: DraggedWindow?) {
        palette.update(\.cards, cards)
        palette.update(\.displayNames, displayNames())
        palette.update(\.desks, deskList())
        palette.update(\.windowDisplay, window.flatMap { coordinator?.controller.display(of: $0) })
    }

    private func followDrag() {
        guard let session else { return }
        palette.update(\.hovered, session.hovered)
        palette.update(\.grid, session.showsGrid)
        palette.update(\.gridSelection, session.gridSelection)
        palette.update(\.targetDisplay, session.targetDisplay)
        placeFootprint(for: session.window)
    }

    /// Where the hovered zone or the grid's selection would land the window,
    /// y-down: its size for the header, and the footprint unless that is
    /// turned off. Nil with nothing to show.
    private func placeFootprint(for window: DraggedWindow?) {
        let frame: GridFrame?
        switch palette.hovered {
        case .zone(_, _, let zone)?: frame = zone
        case .grid?: frame = palette.gridSelection
        default: frame = nil
        }
        guard let frame, let window, let coordinator else {
            footprintKey = nil
            palette.update(\.footprint, nil)
            palette.update(\.landingSize, nil)
            return
        }
        // Asked only when what it shows changes: it reads the displays.
        let key = FootprintKey(frame: frame, display: palette.targetDisplay, window: window.key)
        guard key != footprintKey else { return }
        footprintKey = key
        let landing = coordinator.controller.rect(for: frame, of: window, display: palette.targetDisplay)
        palette.update(\.landingSize, landing?.size)
        palette.update(\.footprint, showFootprint ? landing : nil)
    }

    private struct FootprintKey: Equatable {
        var frame: GridFrame
        var display: Int?
        var window: WindowKey
    }
    @ObservationIgnored private var footprintKey: FootprintKey?

    // MARK: - Fill the rest and linked edges

    /// Puts Fill the rest and linked edges after every grid frame applied —
    /// a palette zone, the grid, a key — and links what Fill places with the
    /// window snapped. `island` is what only the island can do; the rest is
    /// injected for tests and live by default.
    func attachFill(island: FillController.Island,
                    candidates: @escaping FillController.Candidates = { WindowLookup.live.onScreen() },
                    links: LinkedEdgesController? = SnapService.liveLinks(),
                    footprint: (@MainActor (CGRect?) -> Void)? = nil,
                    sleep: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }) {
        guard let coordinator else { return }
        let controller = coordinator.controller
        let fill = FillController(
            candidates: candidates,
            displays: { controller.usableAreas },
            // Where a gap lands a window is where the palette's zone of the
            // same frame would: the controller's own placement — as it is,
            // since the gap comes from the frame the snap landed on, portrait
            // thirds already turned.
            rect: { frame, window, screen in
                controller.rect(for: frame, of: window, display: screen, portraitThirds: false)
            },
            // A rect, not a frame: through the one apply path, but not
            // announced as a snap, or every window placed would offer Fill again.
            apply: { [weak coordinator] rect, window in coordinator?.apply(rect: rect, to: window) ?? .noWindow },
            island: island,
            footprint: footprint ?? { [panel = self.footprint] in panel.show($0) },
            sleep: sleep)
        fill.onPlaced = { [weak links] window in links?.placed(window) }
        // Tiles sit the padding apart: that is the edge two of them share.
        links?.gap = { [weak self] in self?.padding ?? 0 }
        // A linked window closed: restore and undo forget it.
        links?.onClosed = { [weak controller] key in controller?.forget(key) }
        coordinator.onApplied = { [weak self, weak fill, weak links] window, frame, screen in
            guard self?.isEnabled ?? false else { return }
            links?.placed(window)
            // The keyboard palette's keys go on to Fill; after a shortcut or
            // a drop the next keystroke is for the user's app.
            fill?.offer(after: window, frame: frame, screen: screen, keyed: self?.snappingFromKeys ?? false)
        }
        self.fill = fill
        self.links = links
    }

    /// The live linked edges: direct build only, and never in the test host,
    /// which runs as Luna and would follow the user's own windows.
    static func liveLinks() -> LinkedEdgesController? {
        #if APPSTORE
        nil
        #else
        HookServer.isTestHost ? nil : LinkedEdgesController(watch: LiveWindowWatch())
        #endif
    }

    // MARK: - Parking

    /// Parking, with the island's hooks: the rail's drop, ⌃⌥S then P, the
    /// park key and the menu bar all reach the shelf through
    /// `coordinator.onPark`. Nothing without a bridge — the App Store build,
    /// the test host — so no window of the user's is minimized from a test.
    func attachShelf(island: ParkedShelf.Island, bridge: (any ParkingBridge)? = SnapService.liveParking()) {
        guard let bridge else { return }
        attachShelf(ParkedShelf(bridge: bridge, island: island))
    }

    /// Parks with `shelf` from now on; nil lets it go.
    func attachShelf(_ shelf: ParkedShelf?) {
        self.shelf = shelf
        coordinator?.onPark = { [weak shelf] window in shelf?.park(window) }
    }

    static func liveParking() -> (any ParkingBridge)? {
        #if APPSTORE
        nil
        #else
        HookServer.isTestHost ? nil : LiveParkingBridge()
        #endif
    }

    // MARK: - App rules

    /// Follows the rules with `controller` from now on: it starts on the
    /// rules as they are, and moves with them and with snapping on or off.
    func attachRules(_ controller: AppRulesController) {
        appRules?.stop()
        appRules = controller
        controller.update()
    }

    /// The live app rules, at launch: direct build, outside the test host
    /// (which runs as Luna, among the user's own apps). Permission is asked
    /// each time the rules are followed, so none is followed without it;
    /// given in System Settings, it is seen when Luna is next brought to the
    /// front — to Settings, where it is asked for.
    private func startAppRules(controller: SnapController) {
        #if !APPSTORE
        guard !HookServer.isTestHost else { return }
        attachRules(AppRulesController(
            rules: { [weak self] in self?.rules ?? [] },
            active: { [weak self] in (self?.isEnabled ?? false) && AccessibilityBridge.isTrusted },
            watch: LiveWindowWatch(),
            displayNames: { SnapService.liveDisplayNames() },
            // The controller itself, not the coordinator: a rule's move is
            // not a snap, and offers no Fill the rest.
            apply: { frame, window, display in controller.apply(frame: frame, to: window, display: display) }))
        activation = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification,
                                                            object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.appRules?.update() }
        }
        #endif
    }

    // MARK: - Desks

    /// Puts desks behind the Desks side, the desk keys and Up next: `service`
    /// lists them, ⏎ or a digit puts one back, ⌘S saves the next, ⌃⌥N puts
    /// back the desk on key N — bound only while a desk is on it, so the key
    /// is the app's otherwise. Nil lets them go.
    func attachDesks(_ service: DeskService?) {
        desks?.onChange = nil
        desks?.onPlaced = nil
        desks = service
        // ⌃⌥N is bound only while a desk holds N.
        service?.onChange = { [weak self] in self?.followDeskKeys() }
        // A window a desk put back is where the desk has it: no rule moves it.
        service?.onPlaced = { [weak self] window, landed in
            self?.appRules?.placedElsewhere(pid: window.pid, bundleId: window.bundleId, at: landed)
        }
        rebindShortcuts()
        deskList = { [weak service] in service?.desks ?? [] }
        onPutDeskBack = { [weak self, weak service] index in
            // The list as the palette showed it: the index is its row.
            guard let listed = self?.palette.desks, listed.indices.contains(index) else { return }
            service?.startPutBack(listed[index].id)
        }
        onSaveDesk = { [weak service] in service?.saveNext() }
        coordinator?.onDesk = { [weak service] slot in service?.startPutBack(slot: slot) }
    }

    /// The live desks: direct build, outside the test host (which runs as
    /// Luna, among the user's own windows). The store is read through
    /// `LunaStore.shared` each time, so its reopening is followed.
    private func startDesks(coordinator: SnapCoordinator) {
        #if !APPSTORE
        guard !HookServer.isTestHost else { return }
        let service = DeskService(
            context: { LunaStore.shared.mainContext },
            windows: { WindowLookup.live.onScreen() },
            screens: { DeskService.liveScreens() },
            // A rect, not a frame: a desk's move is not a snap, and offers
            // no Fill the rest.
            apply: { [weak coordinator] rect, window in coordinator?.apply(rect: rect, to: window) ?? .noWindow },
            open: { await DeskService.openApp($0) })
        service.watchScreens()
        attachDesks(service)
        let focus = FocusDesk(desks: service, apps: RunningApps(),
                              deskID: { [weak self] in self?.focusDeskID },
                              hide: { [weak self] in self?.hideWhileFocusing ?? [] },
                              enabled: { [weak self] in self?.isEnabled ?? false })
        focus.attach(to: pomodoro)
        focusDesk = focus
        #endif
    }

    // MARK: - Sessions beside the editor

    /// Luna's Agents window while it is open: what the app delegate holds, handed in at launch.
    @ObservationIgnored var agentsWindow: @MainActor () -> NSWindow? = { nil }

    /// Open terminal, beside the editor chosen in `sessionEditor`: direct
    /// build, outside the test host (which runs as Luna, among the user's
    /// own windows). Nothing runs until Open terminal is pressed.
    private func startSessionTiling(coordinator: SnapCoordinator) {
        #if !APPSTORE
        guard !HookServer.isTestHost else { return }
        TerminalOpener.tiler = EditorTiler(
            activation: { await EditorTiler.activation(of: $0, within: $1) },
            frontWindow: { EditorTiler.frontWindow(of: $0) },
            screens: { DeskService.liveScreens() },
            // A rect, not a frame: putting the terminal beside the editor is
            // not a snap, and offers no Fill the rest.
            apply: { [weak coordinator] rect, window in coordinator?.apply(rect: rect, to: window) ?? .noWindow },
            frameAgents: { [weak self] in EditorTiler.frameAgentsWindow($0, window: self?.agentsWindow()) },
            padding: { [weak self] in self?.padding ?? 0 })
        #endif
    }

    // MARK: - The keyboard palette

    /// The window the keyboard palette acts on, caught when it opened.
    @ObservationIgnored private var keyboardWindow: DraggedWindow?
    /// True while the keyboard palette's choice is applied: Fill after it
    /// takes the keys, as the palette had them.
    @ObservationIgnored private var snappingFromKeys = false

    /// ⌃⌥S. The focused window is caught first: once the island takes key to
    /// read the arrows, the frontmost window is Luna's own. Pressed again, it
    /// closes the palette.
    func openKeyboardPalette() {
        guard palette.mode == .drag else {
            closePalette()
            return
        }
        guard permitted() else {
            showPermissionNotice()
            return
        }
        keyboardWindow = coordinator?.focusedWindowNow()
        preparePalette(for: keyboardWindow)
        // A drag let go outside the notch leaves its display chip, hover and
        // grid in the model: the keys start on the window's own display.
        palette.update(\.targetDisplay, nil)
        palette.update(\.hovered, nil)
        palette.update(\.grid, false)
        palette.update(\.gridSelection, nil)
        palette.update(\.keys, SnapKeys.State())
        palette.update(\.mode, .keyboard)
        followKeys()
        onKeyboardPaletteChange?(true)
    }

    func closePalette() {
        if palette.mode == .permission {
            let hadKeys = noticeHasKeys
            noticeHasKeys = false
            palette.update(\.mode, .drag)
            if hadKeys { onKeyboardPaletteChange?(false) }
            return
        }
        guard palette.mode == .keyboard else { return }
        keyboardWindow = nil
        palette.update(\.mode, .drag)
        palette.update(\.keys, SnapKeys.State())
        palette.update(\.hovered, nil)
        palette.update(\.grid, false)
        palette.update(\.gridSelection, nil)
        palette.update(\.footprint, nil)
        palette.update(\.landingSize, nil)
        footprintKey = nil
        onKeyboardPaletteChange?(false)
    }

    /// Whether snapping wants the open island kept open: the keyboard
    /// palette, Fill the rest and the parked shelf wait for their keys, not
    /// for the idle timer.
    var holdsIsland: Bool {
        palette.mode == .keyboard || palette.mode == .permission || fill?.isOpen == true || shelf?.isShowing == true
    }

    // MARK: - Before the permission

    /// The notice is up and the island has given it the keys.
    @ObservationIgnored private var noticeHasKeys = false

    /// Something was asked of snapping before Accessibility was granted: the
    /// palette says what is missing and where to grant it, and holds the
    /// island until ⏎, a click or esc. While a window is still carried, the
    /// dragged app keeps the keys; the notice takes them once it is let go.
    func showPermissionNotice() {
        if palette.mode == .keyboard { closePalette() }
        if palette.mode != .permission { palette.update(\.mode, .permission) }
        guard !isPresenting, !noticeHasKeys else { return }
        noticeHasKeys = true
        onKeyboardPaletteChange?(true)
    }

    /// The notice's ⏎ and its button: the island goes, and macOS is asked —
    /// its prompt, and System Settings open on Accessibility.
    func grantPermission() {
        closePalette()
        if let onRequestPermission {
            onRequestPermission()
        } else {
            openAccessibilitySettings()
        }
    }

    /// What the island shows now. The keyboard palette, Fill the rest and the
    /// parked shelf have the keys only while their own view is open: an
    /// approval taking the island, or the island closing, closes them and
    /// gives the keys back. `.parked` opening gives the shelf the keys.
    func islandShows(_ view: IslandView, open: Bool) {
        fill?.islandShows(view, open: open)
        shelf?.islandShows(view, open: open)
        guard palette.mode != .drag, view != .snapping || !open else { return }
        closePalette()
    }

    /// A key while the keyboard palette is open; false when it is not, so the
    /// key goes on to whoever else wants it.
    @discardableResult
    func handleKey(_ keyCode: UInt16, _ modifiers: NSEvent.ModifierFlags) -> Bool {
        if palette.mode == .permission {
            switch keyCode {
            case SnapKeys.Key.return: grantPermission()
            case SnapKeys.Key.escape: closePalette()
            default: return false
            }
            return true
        }
        guard palette.mode == .keyboard else { return false }
        let (state, action) = SnapKeys.reduce(palette.keys, keyCode: keyCode, modifiers: modifiers,
                                              cards: cards, desks: palette.desks.map(\.slot))
        palette.update(\.keys, state)
        followKeys()
        if let action { perform(action) }
        return true
    }

    private func followKeys() {
        // On the grid the cell in focus is what is hovered, as the pointer's is in a drag.
        let keys = palette.keys
        palette.update(\.hovered, keys.grid ? .grid(col: keys.cell.col, row: keys.cell.row) : keys.hovered(cards: cards))
        palette.update(\.grid, palette.keys.grid)
        palette.update(\.gridSelection, palette.keys.gridSelection)
        placeFootprint(for: keyboardWindow)
    }

    /// What a key asked for. The palette closes first, so a view a move opens
    /// — Fill the rest — is not closed again behind it.
    private func perform(_ action: SnapKeys.Action) {
        let window = keyboardWindow
        let display = palette.targetDisplay
        closePalette()
        switch action {
        case .apply(let target):
            switch target {
            case .zone(_, _, let frame): apply(frame, to: window, display: display)
            case .grid(let col, let row):
                let cell = GridCell(col: col, row: row)
                apply(SnapPaletteGeometry.gridFrame(anchor: cell, to: cell), to: window, display: display)
            case .park: park(window)
            case .display: break
            }
        case .applyGrid(let frame): apply(frame, to: window, display: display)
        case .park: park(window)
        case .close: break
        case .putDeskBack(let index): onPutDeskBack?(index)
        case .saveDesk: onSaveDesk?()
        }
    }

    private func apply(_ frame: GridFrame, to window: DraggedWindow?, display: Int?) {
        guard let coordinator else { return }
        guard let window else {
            coordinator.reportNoWindow()
            return
        }
        snappingFromKeys = true
        defer { snappingFromKeys = false }
        coordinator.apply(frame: frame, to: window, display: display)
    }

    private func park(_ window: DraggedWindow?) {
        guard let coordinator else { return }
        guard let window else {
            coordinator.reportNoWindow()
            return
        }
        coordinator.onPark?(window)
    }

    /// The screens' names, left to right as `DesktopSpace.usableAreas` orders them.
    static func liveDisplayNames() -> [String] {
        let desktop = DesktopSpace.current
        return NSScreen.screens
            .sorted { DisplayOrder.precedes(desktop.flipped($0.frame), desktop.flipped($1.frame)) }
            .map(\.localizedName)
    }

    // MARK: - Shortcuts

    /// Binds the commands' shortcuts, then the layouts' (`GlobalHotkeyCenter`
    /// refuses a layout's that repeats a command's), and says what could not
    /// be bound. Nothing is bound in the test host, which runs as Luna and
    /// would take the user's keys; a test swaps this to see what would be.
    @ObservationIgnored var bindHotkeys: @MainActor (_ commands: [SnapCommand], _ layouts: [SnapLayout])
        -> [SnapHotkey: ShortcutRefusal] = { _, _ in [:] }

    /// While a shortcut recorder listens (`ShortcutSuspension`), no snapping
    /// key is bound: the combination pressed reaches the recorder, not a window.
    @ObservationIgnored var hotkeysSuspended = false {
        didSet {
            guard hotkeysSuspended != oldValue else { return }
            let refused = suspendHotkeys(hotkeysSuspended)
            if !hotkeysSuspended { refusedShortcuts = refused }
        }
    }

    /// Holds (true) or lets go of (false) the bound keys; letting go binds
    /// them again and says what was refused. Nothing in the test host,
    /// which binds none. A test swaps it to see what would be.
    @ObservationIgnored var suspendHotkeys: @MainActor (Bool) -> [SnapHotkey: ShortcutRefusal] = { _ in [:] }

    private func suspendLive(_ on: Bool) -> [SnapHotkey: ShortcutRefusal] {
        #if !APPSTORE
        guard !HookServer.isTestHost else { return [:] }
        hotkeys.isSuspended = on
        return on ? [:] : Self.refusals(hotkeys.failures)
        #else
        return [:]
        #endif
    }

    /// The shortcuts that could not be bound, and why: each row in Settings
    /// → Snapping says so. Kept while a recorder listens, when nothing is bound.
    private(set) var refusedShortcuts: [SnapHotkey: ShortcutRefusal] = [:]

    /// The desk keys bound last, 1–9: those with a desk on them.
    @ObservationIgnored private var boundDeskSlots: Set<Int> = []

    /// The keys with a desk on them now.
    private var occupiedDeskSlots: Set<Int> {
        Set((desks?.desks ?? []).map(\.slot).filter { $0 > 0 })
    }

    /// A desk saved, rekeyed, deleted or synced: bound again only when the
    /// keys holding a desk changed. A rename binds nothing.
    private func followDeskKeys() {
        if occupiedDeskSlots != boundDeskSlots { rebindShortcuts() }
    }

    /// What is bound of `commands`: every one but a desk key with no desk on
    /// it, which would swallow ⌃⌥N system-wide for nothing.
    nonisolated static func bindable(_ commands: [SnapCommand], deskSlots: Set<Int>) -> [SnapCommand] {
        commands.filter { command in SnapCoordinator.deskNumber(command.id).map(deskSlots.contains) ?? true }
    }

    /// Binds every shortcut again: all of them with snapping on — a desk key
    /// only while a desk holds it — none off.
    func rebindShortcuts() {
        #if !APPSTORE
        hotkeys.onFire = { [weak self] hotkey in
            // Every command has a route in the coordinator: the moves through
            // the one apply path, the palette, parking and desks to whoever
            // owns them, and a layout's own key to its zones in turn.
            self?.coordinator?.handle(hotkey)
        }
        #endif
        boundDeskSlots = occupiedDeskSlots
        let refused = bindHotkeys(isEnabled ? Self.bindable(commands, deskSlots: boundDeskSlots) : [],
                                  isEnabled ? layouts : [])
        // A recorder listening has nothing bound: what was refused stands
        // until it lets go and the keys are bound again.
        if !hotkeysSuspended { refusedShortcuts = refused }
    }

    private func bindLive(_ commands: [SnapCommand], _ layouts: [SnapLayout]) -> [SnapHotkey: ShortcutRefusal] {
        #if !APPSTORE
        guard !HookServer.isTestHost else { return [:] }
        return Self.refusals(hotkeys.apply(commands: commands, layouts: layouts.map { ($0.id, $0.shortcut) }))
        #else
        return [:]
        #endif
    }

    #if !APPSTORE
    /// What `GlobalHotkeyCenter` could not bind, as the rows say it.
    static func refusals(_ failures: [(SnapHotkey, GlobalHotkeyCenter.RegistrationError)]) -> [SnapHotkey: ShortcutRefusal] {
        Dictionary(failures.map { hotkey, why in
            switch why {
            case .rejected: (hotkey, ShortcutRefusal.system)
            case .alreadyBound: (hotkey, ShortcutRefusal.snapping)
            }
        }, uniquingKeysWith: { first, _ in first })
    }
    #endif

    func requestPermission() {
        #if !APPSTORE
        AccessibilityBridge.requestTrust()
        #endif
    }

    /// macOS's prompt, which lists Luna under Accessibility, then System
    /// Settings on that list, where the switch is: the prompt may have been
    /// seen before, and the page is where the grant happens either way.
    func openAccessibilitySettings() {
        #if !APPSTORE
        guard !HookServer.isTestHost else { return }
        requestPermission()
        if let page = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(page)
        }
        #endif
    }

    // MARK: - Production wiring

    private static func makeCoordinator(padding: @escaping () -> CGFloat,
                                        commands: @escaping () -> [SnapCommand],
                                        repeatBehaviour: @escaping () -> RepeatBehaviour,
                                        portraitThirds: @escaping () -> Bool) -> SnapCoordinator {
        #if APPSTORE
        // No AX in the sandboxed build: a controller that always reports why.
        let controller = SnapController(
            mover: { _, _ in .failure(.init("Window snapping is not available in the App Store build")) },
            displays: { [] },
            commands: commands, padding: padding
        )
        return SnapCoordinator(controller: controller, focusedWindow: { nil })
        #else
        let controller = SnapController.live(commands: commands, padding: padding,
                                             repeatBehaviour: repeatBehaviour, portraitThirds: portraitThirds)
        return SnapCoordinator(controller: controller, focusedWindow: {
            // Luna in front: its own window takes the shortcut, like any app's.
            if let own = OwnWindows.focused() { return own }
            guard let app = NSWorkspace.shared.frontmostApplication,
                  app.bundleIdentifier != Bundle.main.bundleIdentifier,
                  let ax = AccessibilityBridge.focusedWindow(ofPID: app.processIdentifier),
                  let frame = AccessibilityBridge.frame(of: ax) else { return nil }
            // Numbered, so restore and undo find what a drag of the same
            // window left them: both remember it by its number (`WindowKey`).
            let pid = app.processIdentifier
            return DraggedWindow(id: Int(pid), frame: frame, windowID: WindowLookup.live.number(ofPID: pid, at: frame))
        })
        #endif
    }
}

// MARK: - Shortcuts outside the service

/// A shortcut Luna binds outside snapping — the island's, Writing's — by the
/// name a refusal gives it: "Writing's Polish already uses ⌃⌥W".
struct NamedShortcut: Equatable, Sendable {
    var name: String
    var shortcut: KeyboardShortcut
}

/// Why a snapping shortcut could not be bound, for its row in Settings.
enum ShortcutRefusal: Equatable, Sendable {
    /// macOS or another app has the combination: Carbon refused it.
    case system
    /// Another of the snapping shortcuts has it.
    case snapping

    var message: String {
        switch self {
        case .system: "macOS or another app has this shortcut"
        case .snapping: "Another snapping shortcut has this combination"
        }
    }
}

// MARK: - The palette model

/// Everything the snapping palette draws, for the drag and the keys alike.
/// The view reads only this: `SnapService` writes it from the session while
/// a window is dragged, and from `SnapKeys` while the keyboard palette is open.
@Observable
@MainActor
final class SnapPaletteModel {

    enum Mode: Equatable, Sendable {
        /// Opened by a window dragged to the notch.
        case drag
        /// Opened by ⌃⌥S: the island has key and the arrows walk the cards.
        case keyboard
        /// Asked for before Accessibility was granted: what is missing and
        /// where to grant it, instead of the cards.
        case permission
    }

    /// `.keyboard` while the keyboard palette is open, `.permission` while the
    /// notice is; `.drag` otherwise.
    fileprivate(set) var mode: Mode = .drag
    /// The eight cards, in slot order.
    fileprivate(set) var cards: [PaletteCard] = PaletteSlots.default.resolved(layouts: [])
    /// What is under the pointer, or in the keys' focus.
    fileprivate(set) var hovered: SnapTarget?
    /// The ⇧ grid (or G) instead of the cards.
    fileprivate(set) var grid = false
    /// The grid's selection, on the 24 × 12 grid.
    fileprivate(set) var gridSelection: GridFrame?
    /// The display the zones apply to; nil for the window's own.
    fileprivate(set) var targetDisplay: Int?
    /// Each display's name, in `DisplayOrder`.
    fileprivate(set) var displayNames: [String] = []
    /// The saved desks, as the Desks side lists them: by key, then by name.
    fileprivate(set) var desks: [DeskSummary] = []
    /// The keyboard palette's side, focus, grid cell and desk.
    fileprivate(set) var keys = SnapKeys.State()
    /// Where the window would land, y-down like every frame snapping handles;
    /// the footprint panel flips it into AppKit's space (`DesktopSpace`).
    /// Nil with the footprint turned off.
    fileprivate(set) var footprint: CGRect?
    /// The size the window would land at, for the header to read out, with
    /// the footprint on or off; nil with nothing hovered, or no window.
    fileprivate(set) var landingSize: CGSize?
    /// The display the window is on: where the zones land until a chip says
    /// otherwise.
    fileprivate(set) var windowDisplay: Int?

    /// The display a zone would land on: the chip rested on, else the window's own.
    var landingDisplay: Int? { targetDisplay ?? windowDisplay }

    /// A palette set out as given: what a snapshot or a test draws. The live
    /// one starts empty and only `SnapService` moves it.
    init(mode: Mode = .drag, cards: [PaletteCard] = PaletteSlots.default.resolved(layouts: []),
         hovered: SnapTarget? = nil, grid: Bool = false, gridSelection: GridFrame? = nil,
         targetDisplay: Int? = nil, displayNames: [String] = [], desks: [DeskSummary] = [],
         keys: SnapKeys.State = SnapKeys.State(), footprint: CGRect? = nil,
         landingSize: CGSize? = nil, windowDisplay: Int? = nil) {
        self.mode = mode
        self.cards = cards
        self.hovered = hovered
        self.grid = grid
        self.gridSelection = gridSelection
        self.targetDisplay = targetDisplay
        self.displayNames = displayNames
        self.desks = desks
        self.keys = keys
        self.footprint = footprint
        self.landingSize = landingSize
        self.windowDisplay = windowDisplay
    }

    /// Writes only a change: the drag feeds the model sixty times a second.
    fileprivate func update<Value: Equatable>(_ keyPath: ReferenceWritableKeyPath<SnapPaletteModel, Value>,
                                              _ value: Value) {
        if self[keyPath: keyPath] != value { self[keyPath: keyPath] = value }
    }
}
