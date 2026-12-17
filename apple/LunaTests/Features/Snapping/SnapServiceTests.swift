import Testing
import Foundation
import CoreGraphics
import AppKit
import SwiftData
@testable import Luna
import LunaCore
import LunaDesign

/// The service's settings, and the palette model the island draws: what the
/// drag and the keys put in it, and what they do through the coordinator.
/// Every service here reads a throwaway defaults suite, so nothing of the
/// user's is read or written.
@MainActor
@Suite(.serialized)
struct SnapServiceTests {

    private func suite() -> UserDefaults {
        let name = "SnapServiceTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    // MARK: - Settings

    @Test func aFreshServiceHasTheDefaults() {
        let s = SnapService(defaults: suite(), persists: false)
        #expect(s.layouts.isEmpty)
        #expect(s.slots == .default)
        #expect(s.repeatBehaviour == .cycleSizes)
        #expect(s.showFootprint == true)
        #expect(s.portraitThirds == true)
        #expect(s.rules.isEmpty)
        #expect(s.sessionEditor == nil)
        #expect(s.focusDeskID == nil)
        #expect(s.hideWhileFocusing.isEmpty)
    }

    @Test func aGarbledValueKeepsItsDefault() {
        let d = suite()
        for key in ["snapLayouts", "snapSlots", "snapRules"] { d.set(Data("not json".utf8), forKey: key) }
        d.set("sideways", forKey: "snapRepeat")
        d.set("yes", forKey: "snapShowFootprint")
        d.set("no", forKey: "snapPortraitThirds")
        d.set(Data([1, 2, 3]), forKey: "snapSessionEditor")
        d.set("not a uuid", forKey: "snapFocusDesk")
        d.set(42, forKey: "snapHideWhileFocusing")
        let s = SnapService(defaults: d, persists: false)
        #expect(s.layouts.isEmpty)
        #expect(s.slots == .default)
        #expect(s.repeatBehaviour == .cycleSizes)
        #expect(s.showFootprint == true)
        #expect(s.portraitThirds == true)
        #expect(s.rules.isEmpty)
        #expect(s.sessionEditor == nil)
        #expect(s.focusDeskID == nil)
        #expect(s.hideWhileFocusing.isEmpty)
    }

    @Test func eachSettingIsKeptUnderItsOwnKeyAndReadBack() {
        let d = suite()
        let s = SnapService(defaults: d, persists: true)
        let layout = SnapLayout(name: "Stack", zones: [GridFrame(col: 0, row: 0, cols: 24, rows: 4)])
        var slots = PaletteSlots.default
        slots.slots[7] = .custom(layout.id)
        let rule = AppRule(bundleId: "com.apple.Terminal", appName: "Terminal",
                           target: .init(frame: GridFrame(col: 16, row: 0, cols: 8, rows: 12), command: .rightThird),
                           display: .windowsOwn, when: .everyNewWindow)
        let desk = UUID()
        s.layouts = [layout]
        s.slots = slots
        s.repeatBehaviour = .nextDisplay
        s.showFootprint = false
        s.portraitThirds = false
        s.rules = [rule]
        s.sessionEditor = "com.apple.dt.Xcode"
        s.focusDeskID = desk
        s.hideWhileFocusing = ["com.tinyspeck.slackmacgap"]

        for key in ["snapLayouts", "snapSlots", "snapRepeat", "snapShowFootprint", "snapPortraitThirds",
                    "snapRules", "snapSessionEditor", "snapFocusDesk", "snapHideWhileFocusing"] {
            #expect(d.object(forKey: key) != nil, "\(key) was not written")
        }

        let again = SnapService(defaults: d, persists: false)
        #expect(again.layouts == [layout])
        #expect(again.slots == slots)
        #expect(again.repeatBehaviour == .nextDisplay)
        #expect(again.showFootprint == false)
        #expect(again.portraitThirds == false)
        #expect(again.rules == [rule])
        #expect(again.sessionEditor == "com.apple.dt.Xcode")
        #expect(again.focusDeskID == desk)
        #expect(again.hideWhileFocusing == ["com.tinyspeck.slackmacgap"])
    }

    @Test func clearingAnOptionalSettingForgetsIt() {
        let d = suite()
        let s = SnapService(defaults: d, persists: true)
        s.sessionEditor = "com.microsoft.VSCode"
        s.focusDeskID = UUID()
        s.sessionEditor = nil
        s.focusDeskID = nil
        let again = SnapService(defaults: d, persists: false)
        #expect(again.sessionEditor == nil)
        #expect(again.focusDeskID == nil)
    }

    @Test func theTestHostWritesNothing() {
        let d = suite()
        let s = SnapService(defaults: d, persists: false)
        s.layouts = [SnapLayout(name: "Stack", zones: [GridFrame(col: 0, row: 0, cols: 24, rows: 4)])]
        s.repeatBehaviour = .nextDisplay
        s.showFootprint = false
        s.sessionEditor = "com.apple.dt.Xcode"
        s.hideWhileFocusing = ["com.apple.Music"]
        s.padding = 8
        #expect(d.dictionaryRepresentation().keys.filter { $0.hasPrefix("snap") }.isEmpty)
    }

    @Test func theCardsFollowTheSlotsAndTheLayouts() {
        let s = SnapService(defaults: suite(), persists: false)
        #expect(s.cards.map(\.name) == BuiltinCard.allCases.map(\.name))
        let layout = SnapLayout(name: "Stack", zones: [GridFrame(col: 0, row: 0, cols: 24, rows: 4)])
        s.layouts = [layout]
        var slots = PaletteSlots.default
        slots.slots[2] = .custom(layout.id)
        s.slots = slots
        #expect(s.cards[2].name == "Stack")
        #expect(s.palette.cards == s.cards, "the view reads the cards off the palette model")
    }

    // MARK: - A layout's own shortcut

    private let review = SnapLayout(name: "Review",
                                    zones: [.init(col: 0, row: 0, cols: 6, rows: 12), .init(col: 6, row: 0, cols: 18, rows: 12)],
                                    shortcut: KeyboardShortcut(keyCode: 15, modifiers: [.control, .option]))

    /// A layout's shortcut is bound beside the commands' as the layouts
    /// change; a rename leaves the keys alone, and with snapping off
    /// nothing is bound.
    @Test func aLayoutsShortcutIsBoundWithTheCommands() {
        let s = SnapService(defaults: suite(), persists: false)
        let bound = Box<[(commands: Int, layouts: [UUID])]>([])
        s.bindHotkeys = { commands, layouts in bound.value.append((commands.count, layouts.map(\.id))); return [:] }
        s.layouts = [review]
        #expect(bound.value.last?.layouts == [review.id])
        // Every command but the nine desk keys: no desk is on any of them.
        #expect(bound.value.last?.commands == SnapCommand.defaults.count - 9)
        s.layouts[0].name = "Code review"
        #expect(bound.value.count == 1)
        s.layouts[0].shortcut = nil
        #expect(bound.value.count == 2)
        s.isEnabled = false
        #expect(bound.value.last?.commands == 0)
        #expect(bound.value.last?.layouts == [])
    }

    /// A recorder listening holds the snapping keys once, and lets go once.
    @Test func aRecorderListeningHoldsTheSnappingKeys() {
        let s = SnapService(defaults: suite(), persists: false)
        let told = Box<[Bool]>([])
        s.suspendHotkeys = { told.value.append($0); return [:] }
        s.hotkeysSuspended = true
        s.hotkeysSuspended = true
        s.hotkeysSuspended = false
        #expect(told.value == [true, false])
    }

    /// What macOS or another app would not let Luna bind is kept, for its
    /// row to say; a recorder listening (nothing bound) does not wipe it,
    /// and letting go reports it afresh.
    @Test func aShortcutThatCouldNotBeBoundIsKeptForItsRow() {
        let s = SnapService(defaults: suite(), persists: false)
        let refused = Box<[SnapHotkey: ShortcutRefusal]>([.command(.left): .system])
        s.bindHotkeys = { _, _ in refused.value }
        s.suspendHotkeys = { on in on ? [:] : [.command(.right): .system] }
        s.rebindShortcuts()
        #expect(s.refusedShortcuts == [.command(.left): .system])

        s.hotkeysSuspended = true
        refused.value = [:]
        s.rebindShortcuts()
        #expect(s.refusedShortcuts == [.command(.left): .system], "nothing is bound while a recorder listens")
        s.hotkeysSuspended = false
        #expect(s.refusedShortcuts == [.command(.right): .system])

        s.isEnabled = false
        #expect(s.refusedShortcuts.isEmpty, "snapping off binds nothing, and refuses nothing")
    }

    /// A new default the island's shortcut already has arrives unbound.
    @Test func atLaunchANewDefaultTheIslandHasArrivesUnbound() throws {
        let d = suite()
        let saved = SnapCommand.defaults.filter { $0.id != .wideCenter }
        d.set(try JSONEncoder().encode(saved), forKey: SnapService.Key.commands.rawValue)
        d.set(true, forKey: Preference.hotkeyEnabled.rawValue)
        d.set(Int(NSEvent.ModifierFlags([.control, .option]).rawValue), forKey: Preference.hotkeyFlags.rawValue)
        d.set(45, forKey: Preference.hotkeyCode.rawValue)
        let s = SnapService(defaults: d, persists: false)
        #expect(s.commands.first { $0.id == .wideCenter }?.shortcut == nil)
    }

    /// The service hands its layouts to the coordinator, whose key cycles them.
    @Test func theCoordinatorCyclesTheServicesLayouts() {
        let r = rig()
        r.service.bindHotkeys = { _, _ in [:] }
        r.service.layouts = [review]
        r.coordinator.handle(.layout(review.id))
        // A is the left quarter of the 2400 × 1200 display.
        #expect(r.moves.value.last?.1 == CGRect(x: 0, y: 0, width: 600, height: 1200))
    }

    // MARK: - The keyboard palette

    /// One display, 2400 × 1200, so a grid column is 100 pt and a row 100 pt.
    private let display = CGRect(x: 0, y: 0, width: 2400, height: 1200)
    private let window = DraggedWindow(id: 5, frame: CGRect(x: 300, y: 300, width: 600, height: 400))

    private struct Rig {
        var service: SnapService
        var coordinator: SnapCoordinator
        var focused: Box<DraggedWindow?>
        /// Which window moved, and where to.
        var moves: Box<[(DraggedWindow, CGRect)]>
    }

    private func rig(displays: [CGRect]? = nil, focused: DraggedWindow? = nil,
                     probe: @escaping SnapSession.Probe = { _ in nil },
                     notch: CGRect = .zero, clock: Box<TimeInterval> = Box(0)) -> Rig {
        let service = SnapService(defaults: suite(), persists: false)
        let screens = displays ?? [display]
        let focusedBox = Box<DraggedWindow?>(focused ?? window)
        let moves = Box<[(DraggedWindow, CGRect)]>([])
        let controller = SnapController(
            mover: { w, target in moves.value.append((w, target)); return .success(target) },
            displays: { screens }
        )
        let coordinator = SnapCoordinator(controller: controller, focusedWindow: { focusedBox.value })
        service.attach(probe: probe, track: { $0.frame.offsetBy(dx: 40, dy: 0) }, notchRect: { notch },
                       displays: { screens.count }, shiftDown: { false }, now: { clock.value },
                       coordinator: coordinator)
        return Rig(service: service, coordinator: coordinator, focused: focusedBox, moves: moves)
    }

    private func press(_ s: SnapService, _ key: UInt16, _ modifiers: NSEvent.ModifierFlags = []) {
        s.handleKey(key, modifiers)
    }

    @Test func thePaletteKeyOpensTheKeyboardPalette() {
        let r = rig()
        let changes = Box<[Bool]>([])
        r.service.onKeyboardPaletteChange = { changes.value.append($0) }
        r.coordinator.performOnFocusedWindow(.palette)
        #expect(r.service.palette.mode == .keyboard)
        #expect(changes.value == [true])
    }

    @Test func theFocusedWindowIsCapturedBeforeLunaTakesKey() {
        let r = rig()
        r.service.openKeyboardPalette()
        // Luna is key now: the frontmost app's focused window is Luna's own,
        // which the provider does not report.
        r.focused.value = nil
        press(r.service, SnapKeys.Key.right)
        press(r.service, SnapKeys.Key.return)
        #expect(r.moves.value.map { $0.0 } == [window], "the window that was in front when ⌃⌥S was pressed")
        // The halves card's left zone: half of 2400.
        #expect(r.moves.value.map { $0.1 } == [CGRect(x: 0, y: 0, width: 1200, height: 1200)])
    }

    @Test func applyingClosesThePalette() {
        let r = rig()
        let changes = Box<[Bool]>([])
        r.service.onKeyboardPaletteChange = { changes.value.append($0) }
        r.service.openKeyboardPalette()
        press(r.service, SnapKeys.Key.right)
        press(r.service, SnapKeys.Key.return)
        #expect(r.service.palette.mode == .drag)
        #expect(changes.value == [true, false])
        #expect(r.service.palette.footprint == nil)
    }

    @Test func theFocusedZoneIsHoveredWithItsFootprint() {
        let r = rig()
        r.service.openKeyboardPalette()
        press(r.service, SnapKeys.Key.right)
        #expect(r.service.palette.hovered == .zone(card: 0, id: .left, frame: GridFrame(col: 0, row: 0, cols: 12, rows: 12)))
        #expect(r.service.palette.footprint == CGRect(x: 0, y: 0, width: 1200, height: 1200))
        // ↓ goes to the card below: Two Thirds Left, its first zone.
        press(r.service, SnapKeys.Key.down)
        #expect(r.service.palette.hovered == .zone(card: 4, id: .leftTwoThirds, frame: GridFrame(col: 0, row: 0, cols: 16, rows: 12)))
        #expect(r.service.palette.footprint == CGRect(x: 0, y: 0, width: 1600, height: 1200))
        #expect(r.service.palette.keys.focus == SnapKeys.Focus(card: 4, zone: 0))
        #expect(r.moves.value.isEmpty, "moving the focus moves no window")
    }

    @Test func withTheFootprintOffThereIsNone() {
        let r = rig()
        r.service.showFootprint = false
        r.service.openKeyboardPalette()
        press(r.service, SnapKeys.Key.right)
        #expect(r.service.palette.hovered != nil)
        #expect(r.service.palette.footprint == nil)
    }

    @Test func theGridsSelectionIsApplied() {
        let r = rig()
        r.service.openKeyboardPalette()
        press(r.service, SnapKeys.Key.g)
        #expect(r.service.palette.grid)
        #expect(r.service.palette.hovered == .grid(col: 4, row: 2), "the cell in focus, as a drag's pointer would be")
        // The grid starts at cell (4, 2): columns 8–9 and rows 4–5 of 24 × 12.
        #expect(r.service.palette.gridSelection == GridFrame(col: 8, row: 4, cols: 2, rows: 2))
        #expect(r.service.palette.footprint == CGRect(x: 800, y: 400, width: 200, height: 200))
        press(r.service, SnapKeys.Key.return)
        #expect(r.moves.value.map { $0.1 } == [CGRect(x: 800, y: 400, width: 200, height: 200)])
    }

    @Test func escapeClosesWithoutMoving() {
        let r = rig()
        r.service.openKeyboardPalette()
        press(r.service, SnapKeys.Key.right)
        press(r.service, SnapKeys.Key.escape)
        #expect(r.service.palette.mode == .drag)
        #expect(r.moves.value.isEmpty)
    }

    @Test func pParksTheCapturedWindow() {
        let r = rig()
        let parked = Box<[DraggedWindow]>([])
        r.coordinator.onPark = { parked.value.append($0) }
        r.service.openKeyboardPalette()
        r.focused.value = nil
        press(r.service, SnapKeys.Key.p)
        #expect(parked.value == [window])
        #expect(r.service.palette.mode == .drag)
    }

    // MARK: - Desks

    /// Xcode where a desk put it, on the one 2400 × 1200 display: its left half.
    private var xcode: CandidateWindow {
        CandidateWindow(pid: 5, windowID: 50, bundleId: "com.apple.dt.Xcode", ownerName: "Xcode",
                        bounds: CGRect(x: 0, y: 0, width: 1200, height: 1200), layer: 0)
    }

    /// Desks on an in-memory store, on the rig's display, moving windows
    /// through the rig's coordinator: "Call" with no key, then "Coding" on 2.
    private func attachDesks(_ r: Rig, windows: Box<[CandidateWindow]>) throws -> DeskService {
        let store = try LunaStore(mode: .local(.testHost), inMemory: true)
        let screen = DeskScreen(frame: display, usable: display, name: "Studio Display")
        let desks = DeskService(context: { store.mainContext }, windows: { windows.value }, screens: { [screen] },
                                apply: { [coordinator = r.coordinator] rect, window in coordinator.apply(rect: rect, to: window) })
        desks.save(name: "Call", slot: 0)
        desks.save(name: "Coding", slot: 2)
        r.service.attachDesks(desks)
        return desks
    }

    /// ⌃⌥1–9 swallow their keystroke system-wide, so a desk key is bound
    /// only while a desk holds it: saving, rekeying, deleting, or a desk
    /// arriving from another Mac binds the keys again; a rename does not.
    @Test func aDeskKeyIsBoundOnlyWhileADeskHoldsIt() throws {
        let s = SnapService(defaults: suite(), persists: false)
        let bound = Box<[[SnapCommand.ID]]>([])
        s.bindHotkeys = { commands, _ in
            bound.value.append(commands.filter { SnapCoordinator.deskNumber($0.id) != nil }.map(\.id))
            return [:]
        }
        s.rebindShortcuts()
        #expect(bound.value.last == [], "no desk, no desk key")

        let store = try LunaStore(mode: .local(.testHost), inMemory: true)
        let desks = DeskService(context: { store.mainContext }, windows: { [] }, screens: { [] },
                                apply: { _, _ in .noWindow })
        s.attachDesks(desks)
        #expect(bound.value.last == [])

        let coding = try #require(desks.save(name: "Coding", slot: 2))
        #expect(bound.value.last == [.desk2])
        desks.save(name: "Call", slot: 0)
        #expect(bound.value.last == [.desk2])
        let count = bound.value.count
        desks.rename(coding.id, to: "Code")
        #expect(bound.value.count == count, "a rename binds nothing again")

        desks.setSlot(coding.id, 5)
        #expect(bound.value.last == [.desk5])

        // A desk saved on another Mac, merged into the store by iCloud.
        store.mainContext.insert(DeskRecord(name: "Review", slot: 7))
        try store.mainContext.save()
        desks.reload()
        #expect(bound.value.last == [.desk5, .desk7])

        desks.delete(coding.id)
        #expect(bound.value.last == [.desk7])

        s.isEnabled = false
        #expect(bound.value.last == [])
    }

    @Test func theDesksSideListsTheDesksByKeyAndADigitPutsBackTheDeskOnIt() async throws {
        let r = rig()
        let windows = Box([xcode])
        let desks = try attachDesks(r, windows: windows)
        windows.value = [CandidateWindow(pid: 5, windowID: 50, bundleId: "com.apple.dt.Xcode", ownerName: "Xcode",
                                         bounds: CGRect(x: 600, y: 200, width: 900, height: 700), layer: 0)]

        r.service.openKeyboardPalette()
        #expect(r.service.palette.desks.map(\.name) == ["Coding", "Call"])
        #expect(r.service.palette.desks.map(\.slot) == [2, 0])
        press(r.service, SnapKeys.Key.tab)
        press(r.service, SnapKeys.Key.digits[0])
        #expect(r.service.palette.mode == .keyboard, "nothing is on key 1: the palette stays")
        press(r.service, SnapKeys.Key.digits[1])
        #expect(r.service.palette.mode == .drag)
        _ = await desks.underWay?.value
        #expect(r.moves.value.map(\.1) == [CGRect(x: 0, y: 0, width: 1200, height: 1200)], "Coding, on key 2")
    }

    @Test func returnPutsBackTheDeskInFocus() async throws {
        let r = rig()
        let desks = try attachDesks(r, windows: Box([xcode]))
        r.service.openKeyboardPalette()
        press(r.service, SnapKeys.Key.tab)
        press(r.service, SnapKeys.Key.down)
        press(r.service, SnapKeys.Key.return)
        let result = await desks.underWay?.value
        #expect(result?.placed == 1, "Call, the second listed")
    }

    @Test func commandSSavesTheWindowsAsTheNextDesk() throws {
        let r = rig()
        let desks = try attachDesks(r, windows: Box([xcode]))
        r.service.openKeyboardPalette()
        press(r.service, SnapKeys.Key.tab)
        press(r.service, SnapKeys.Key.s, .command)
        #expect(desks.desks.map(\.name) == ["Desk 1", "Coding", "Call"])
        #expect(r.moves.value.isEmpty)
    }

    @Test func aDeskKeyPutsBackTheDeskOnThatKeyAndAnEmptyOneDoesNothing() async throws {
        let r = rig()
        let windows = Box([xcode])
        let desks = try attachDesks(r, windows: windows)
        windows.value = [CandidateWindow(pid: 5, windowID: 50, bundleId: "com.apple.dt.Xcode", ownerName: "Xcode",
                                         bounds: CGRect(x: 600, y: 200, width: 900, height: 700), layer: 0)]
        r.focused.value = nil
        #expect(r.coordinator.performOnFocusedWindow(.desk5) == .handedOff)
        #expect(desks.underWay == nil, "no desk on 5: nothing is put back")
        #expect(r.service.lastFailure == nil, "and nothing is said")
        r.coordinator.performOnFocusedWindow(.desk2)
        _ = await desks.underWay?.value
        #expect(r.moves.value.map(\.1) == [CGRect(x: 0, y: 0, width: 1200, height: 1200)])
    }

    // MARK: - The parked shelf

    /// The shelf on a fake bridge with the rig's focused window in it, and
    /// an island that counts what it is asked.
    private func attachShelf(_ r: Rig) -> (shelf: ParkedShelf, bridge: ParkedShelfTests.Bridge, island: ParkedShelfTests.Island) {
        let bridge = ParkedShelfTests.Bridge()
        bridge.add(pid: 5, window.frame)
        bridge.apps = [5: ("com.apple.Safari", "Safari")]
        let island = ParkedShelfTests.Island()
        let shelf = ParkedShelf(bridge: bridge, island: island.hooks)
        r.service.attachShelf(shelf)
        return (shelf, bridge, island)
    }

    /// The park key, ⌃⌥S then P, the rail and the menu all reach the shelf
    /// through the coordinator.
    @Test func theParkKeyPutsTheFocusedWindowOnTheShelf() {
        let r = rig()
        let (shelf, bridge, _) = attachShelf(r)
        #expect(r.coordinator.performOnFocusedWindow(.park) == .handedOff)
        #expect(shelf.parked.map(\.appName) == ["Safari"])
        #expect(bridge.windows.first?.minimized == true)
        #expect(r.moves.value.isEmpty, "parking moves nothing through the apply path")
    }

    @Test func pFromTheKeyboardPaletteParksOnTheShelf() {
        let r = rig()
        let (shelf, _, _) = attachShelf(r)
        r.service.openKeyboardPalette()
        r.focused.value = nil
        press(r.service, SnapKeys.Key.p)
        #expect(shelf.count == 1)
    }

    /// The shelf's view waits for its keys, like the palette and Fill.
    @Test func theShelfShownHoldsTheIslandAndAnotherViewLetsItGo() {
        let r = rig()
        let (shelf, _, island) = attachShelf(r)
        r.coordinator.performOnFocusedWindow(.park)
        #expect(!r.service.holdsIsland)
        r.service.islandShows(.parked, open: true)
        #expect(shelf.isShowing && island.holdsKeys)
        #expect(r.service.holdsIsland)
        r.service.islandShows(.inbox, open: true)
        #expect(!shelf.isShowing && !island.holdsKeys)
        #expect(!r.service.holdsIsland)
    }

    // MARK: - What the header reads

    @Test func theFocusedZonesSizeIsReadOut() {
        let r = rig()
        r.service.openKeyboardPalette()
        #expect(r.service.palette.landingSize == nil, "nothing in focus, nothing to size")
        press(r.service, SnapKeys.Key.right)
        // The halves card's left zone on the 2400 × 1200 display.
        #expect(r.service.palette.landingSize == CGSize(width: 1200, height: 1200))
        press(r.service, SnapKeys.Key.down)
        #expect(r.service.palette.landingSize == CGSize(width: 1600, height: 1200))
        press(r.service, SnapKeys.Key.escape)
        #expect(r.service.palette.landingSize == nil)
    }

    @Test func theSizeIsReadOutWithTheFootprintOff() {
        let r = rig()
        r.service.showFootprint = false
        r.service.openKeyboardPalette()
        press(r.service, SnapKeys.Key.right)
        #expect(r.service.palette.footprint == nil)
        #expect(r.service.palette.landingSize == CGSize(width: 1200, height: 1200))
    }

    @Test func theWindowsDisplayIsWhereTheZonesLandUntilAChipSaysOtherwise() {
        let second = CGRect(x: 2400, y: 0, width: 1600, height: 1200)
        let onSecond = DraggedWindow(id: 5, frame: CGRect(x: 2600, y: 100, width: 600, height: 400))
        let r = rig(displays: [display, second], focused: onSecond)
        r.service.openKeyboardPalette()
        #expect(r.service.palette.windowDisplay == 1)
        #expect(r.service.palette.landingDisplay == 1)
        press(r.service, SnapKeys.Key.right)
        // The left half of the 1600-wide second display.
        #expect(r.service.palette.landingSize == CGSize(width: 800, height: 1200))
    }

    // MARK: - Holding the island

    @Test func theKeyboardPaletteHoldsTheIslandOpen() {
        let r = rig()
        #expect(r.service.holdsIsland == false)
        r.service.openKeyboardPalette()
        #expect(r.service.holdsIsland)
        press(r.service, SnapKeys.Key.escape)
        #expect(r.service.holdsIsland == false)
    }

    @Test func theIslandShowingAnotherViewClosesTheKeyboardPalette() {
        let r = rig()
        let changes = Box<[Bool]>([])
        r.service.onKeyboardPaletteChange = { changes.value.append($0) }
        r.service.openKeyboardPalette()
        r.service.islandShows(.snapping, open: true)
        #expect(r.service.palette.mode == .keyboard, "the palette's own view")
        r.service.islandShows(.inbox, open: true)
        #expect(r.service.palette.mode == .drag, "an approval took the island: the keys go back")
        #expect(changes.value == [true, false])
    }

    @Test func theIslandClosingClosesTheKeyboardPalette() {
        let r = rig()
        r.service.openKeyboardPalette()
        r.service.islandShows(.snapping, open: false)
        #expect(r.service.palette.mode == .drag)
        r.service.islandShows(.overview, open: true)
        #expect(r.service.palette.mode == .drag, "nothing to close twice")
    }

    @Test func aKeyWithThePaletteClosedIsNotTaken() {
        let r = rig()
        #expect(r.service.handleKey(SnapKeys.Key.return, []) == false)
        #expect(r.moves.value.isEmpty)
    }

    @Test func thePaletteKeyAgainClosesIt() {
        let r = rig()
        r.service.openKeyboardPalette()
        r.service.openKeyboardPalette()
        #expect(r.service.palette.mode == .drag)
    }

    @Test func withNothingFocusedTheSizesSideSaysSo() {
        let r = rig()
        r.focused.value = nil
        r.service.openKeyboardPalette()
        press(r.service, SnapKeys.Key.right)
        press(r.service, SnapKeys.Key.return)
        #expect(r.moves.value.isEmpty)
        #expect(r.coordinator.lastFailure == "No window to snap")
    }

    @Test func aNewPaletteStartsWithNothingInFocus() {
        let r = rig()
        r.service.openKeyboardPalette()
        press(r.service, SnapKeys.Key.right)
        press(r.service, SnapKeys.Key.escape)
        r.service.openKeyboardPalette()
        #expect(r.service.palette.keys == SnapKeys.State())
        #expect(r.service.palette.hovered == nil)
    }

    // MARK: - Without Accessibility

    /// A snapping key before Accessibility is granted opens the island on
    /// what to do, and holds it there until it is acted on.
    @Test func withoutThePermissionAKeyShowsWhatToDoAndHoldsTheIsland() {
        let r = rig()
        r.service.permitted = { false }
        let changes = Box<[Bool]>([])
        r.service.onKeyboardPaletteChange = { changes.value.append($0) }
        r.coordinator.handle(.command(.left))
        #expect(r.service.palette.mode == .permission)
        #expect(r.service.holdsIsland)
        #expect(changes.value == [true])
        #expect(r.moves.value.isEmpty)
        // Asked again while it shows: still the one notice.
        r.coordinator.handle(.command(.right))
        #expect(changes.value == [true])
    }

    @Test func thePaletteKeyWithoutThePermissionShowsTheNoticeAndAgainClosesIt() {
        let r = rig()
        r.service.permitted = { false }
        r.service.openKeyboardPalette()
        #expect(r.service.palette.mode == .permission)
        r.service.openKeyboardPalette()
        #expect(r.service.palette.mode == .drag)
        #expect(r.service.holdsIsland == false)
    }

    /// ⏎ asks macOS for the permission — its prompt, then System Settings —
    /// and lets the island go; esc only lets it go.
    @Test func returnAsksForThePermissionAndEscapeOnlyCloses() {
        let r = rig()
        r.service.permitted = { false }
        let asked = Box(0)
        r.service.onRequestPermission = { asked.value += 1 }
        let changes = Box<[Bool]>([])
        r.service.onKeyboardPaletteChange = { changes.value.append($0) }
        r.coordinator.handle(.command(.left))
        #expect(r.service.handleKey(SnapKeys.Key.return, []))
        #expect(asked.value == 1)
        #expect(r.service.palette.mode == .drag)
        r.coordinator.handle(.command(.left))
        #expect(r.service.handleKey(SnapKeys.Key.escape, []))
        #expect(asked.value == 1)
        #expect(r.service.palette.mode == .drag)
        #expect(changes.value == [true, false, true, false])
    }

    @Test func anotherViewTakingTheIslandLetsTheNoticeGo() {
        let r = rig()
        r.service.permitted = { false }
        r.coordinator.handle(.command(.left))
        r.service.islandShows(.snapping, open: true)
        #expect(r.service.palette.mode == .permission, "its own view")
        r.service.islandShows(.inbox, open: true)
        #expect(r.service.palette.mode == .drag)
    }

    /// A window carried to the notch before the permission is granted shows
    /// the notice at once, and it stays after the drop so it can be acted on.
    @Test func aDragToTheNotchWithoutThePermissionShowsTheNoticeAndMovesNothing() throws {
        let r = rig(probe: { [w = window] _ in w }, notch: island)
        r.service.permitted = { false }
        let zone = try dragToLeftZone(r)
        #expect(r.service.palette.mode == .permission)
        r.service.session?.mouseUp(at: zone)
        r.service.pollPresentation()
        #expect(r.moves.value.isEmpty)
        #expect(r.service.palette.mode == .permission)
        #expect(r.service.holdsIsland)
    }

    @Test func aDropOnTheBuddyWithoutThePermissionParksNothing() throws {
        let r = rig(probe: { [w = window] _ in w }, notch: island)
        r.service.permitted = { false }
        let parked = Box<[DraggedWindow]>([])
        r.coordinator.onPark = { parked.value.append($0) }
        _ = try dragToLeftZone(r)
        let rail = CGPoint(x: island.minX + SnapPaletteGeometry.parkCentre.x,
                           y: island.maxY - SnapPaletteGeometry.parkCentre.y)
        r.service.session?.mouseDragged(at: rail)
        r.service.session?.mouseUp(at: rail)
        #expect(parked.value.isEmpty)
    }

    // MARK: - The drag, in the model

    /// The open island, y-up, and the halves card's zones on screen.
    private let island = CGRect(x: 400, y: 700, width: IslandConst.expandedWidth, height: 248)
    private func onIsland(_ r: CGRect) -> CGPoint { CGPoint(x: island.minX + r.midX, y: island.maxY - r.midY) }

    /// Picks `window` up and carries it into the notch, over the halves card's left zone.
    private func dragToLeftZone(_ r: Rig) throws -> CGPoint {
        let session = try #require(r.service.session)
        let zone = onIsland(SnapPaletteGeometry.zoneRect(card: 0, frame: GridFrame(col: 0, row: 0, cols: 12, rows: 12)))
        session.mouseDown(at: CGPoint(x: 500, y: 300))
        session.mouseDragged(at: CGPoint(x: 540, y: 300))
        session.mouseDragged(at: zone)
        r.service.pollPresentation()
        return zone
    }

    @Test func theDragsHoverReachesTheModel() throws {
        let r = rig(probe: { [w = window] _ in w }, notch: island)
        _ = try dragToLeftZone(r)
        #expect(r.service.isPresenting)
        #expect(r.service.palette.mode == .drag)
        #expect(r.service.palette.hovered == .zone(card: 0, id: .left, frame: GridFrame(col: 0, row: 0, cols: 12, rows: 12)))
        #expect(r.service.palette.footprint == CGRect(x: 0, y: 0, width: 1200, height: 1200))
        #expect(r.service.palette.landingSize == CGSize(width: 1200, height: 1200))
        #expect(r.service.palette.windowDisplay == 0, "the dragged window's own display")
    }

    @Test func aDropOnAZoneMovesTheDraggedWindow() throws {
        let r = rig(probe: { [w = window] _ in w }, notch: island)
        let zone = try dragToLeftZone(r)
        r.service.session?.mouseUp(at: zone)
        r.service.pollPresentation()
        #expect(r.moves.value.map { $0.0.id } == [5])
        #expect(r.moves.value.map { $0.1 } == [CGRect(x: 0, y: 0, width: 1200, height: 1200)])
        #expect(r.service.palette.hovered == nil)
        #expect(r.service.palette.footprint == nil)
    }

    @Test func aDropOnAZoneAfterChoosingADisplayLandsThere() throws {
        let second = CGRect(x: 2400, y: 0, width: 1600, height: 1200)
        let clock = Box<TimeInterval>(0)
        let r = rig(displays: [display, second], probe: { [w = window] _ in w }, notch: island, clock: clock)
        let zone = try dragToLeftZone(r)
        let session = try #require(r.service.session)
        let chip = onIsland(try #require(SnapPaletteGeometry.displayChip(1, of: 2)))
        session.mouseDragged(at: chip)
        clock.value = 1
        session.mouseDragged(at: chip)
        session.mouseDragged(at: zone)
        r.service.pollPresentation()
        #expect(r.service.palette.targetDisplay == 1)
        #expect(r.service.palette.footprint == CGRect(x: 2400, y: 0, width: 800, height: 1200))
        session.mouseUp(at: zone)
        #expect(r.moves.value.map { $0.1 } == [CGRect(x: 2400, y: 0, width: 800, height: 1200)])
    }

    /// A drag that rested on a display chip, then left the notch and was let
    /// go elsewhere, leaves nothing for ⌃⌥S: the keyboard palette lands on
    /// the window's own display, with nothing hovered and no grid.
    @Test func theKeyboardPaletteForgetsWhatAnEarlierDragChose() throws {
        let second = CGRect(x: 2400, y: 0, width: 1600, height: 1200)
        let clock = Box<TimeInterval>(0)
        let r = rig(displays: [display, second], probe: { [w = window] _ in w }, notch: island, clock: clock)
        _ = try dragToLeftZone(r)
        let session = try #require(r.service.session)
        let chip = onIsland(try #require(SnapPaletteGeometry.displayChip(1, of: 2)))
        session.mouseDragged(at: chip)
        clock.value = 1
        session.mouseDragged(at: chip)
        r.service.pollPresentation()
        #expect(r.service.palette.targetDisplay == 1)

        // Out of the notch, and let go there: nothing moves.
        let away = CGPoint(x: 200, y: 200)
        session.mouseDragged(at: away)
        r.service.pollPresentation()
        session.mouseUp(at: away)
        r.service.pollPresentation()
        #expect(r.moves.value.isEmpty)

        r.service.openKeyboardPalette()
        #expect(r.service.palette.targetDisplay == nil)
        #expect(r.service.palette.hovered == nil)
        #expect(!r.service.palette.grid)
        press(r.service, SnapKeys.Key.right)
        press(r.service, SnapKeys.Key.return)
        #expect(r.moves.value.map(\.1) == [CGRect(x: 0, y: 0, width: 1200, height: 1200)], "the window's own display")
    }

    @Test func aDropOnTheBuddyParksTheWindow() throws {
        let r = rig(probe: { [w = window] _ in w }, notch: island)
        let parked = Box<[DraggedWindow]>([])
        r.coordinator.onPark = { parked.value.append($0) }
        _ = try dragToLeftZone(r)
        let rail = CGPoint(x: island.minX + SnapPaletteGeometry.parkCentre.x,
                           y: island.maxY - SnapPaletteGeometry.parkCentre.y)
        r.service.session?.mouseDragged(at: rail)
        r.service.session?.mouseUp(at: rail)
        #expect(parked.value == [window])
        #expect(r.moves.value.isEmpty)
    }

    @Test func theDisplaysAreNamedWhenThePaletteOpens() throws {
        let r = rig(probe: { [w = window] _ in w }, notch: island)
        r.service.displayNames = { ["Built-in Retina Display", "Studio Display"] }
        _ = try dragToLeftZone(r)
        #expect(r.service.palette.displayNames == ["Built-in Retina Display", "Studio Display"])
    }

    // MARK: - Fill the rest and linked edges

    /// Another app's window on the display, to fill the space a snap leaves.
    private let other = CandidateWindow(pid: 7, windowID: 70, bundleId: "com.apple.Safari", ownerName: "Safari",
                                        bounds: CGRect(x: 1300, y: 100, width: 800, height: 600), layer: 0)

    @MainActor final class Keys {
        var opened = 0
        var held: Set<Int> = []
        var next = 0
    }

    private func attachFill(_ r: Rig, links: LinkedEdgesController? = nil) -> Keys {
        let keys = Keys()
        r.service.attachFill(
            island: FillController.Island(
                open: { keys.opened += 1 },
                close: {},
                takeKeys: { _, _ in keys.next += 1; keys.held.insert(keys.next); return keys.next },
                releaseKeys: { keys.held.remove($0) },
                mayOffer: { true }),
            candidates: { [other] in [other] },
            links: links,
            footprint: { _ in },
            sleep: { _ in await ManualSleeper().sleep(.seconds(6)) })
        return keys
    }

    /// A drop on a zone: Fill opens to be clicked, and the app the window
    /// belongs to keeps the keyboard.
    @Test func aSnapThatLeavesSpaceOffersFillAndHoldsTheIsland() {
        let r = rig()
        let keys = attachFill(r)
        r.coordinator.apply(frame: GridFrame(col: 0, row: 0, cols: 12, rows: 12), to: window)
        #expect(r.service.fill?.isOpen == true)
        #expect(r.service.fill?.current?.gap.rect == CGRect(x: 1200, y: 0, width: 1200, height: 1200))
        #expect(r.service.holdsIsland, "Fill waits for a click, not the idle timer")
        #expect(keys.opened == 1 && keys.held.isEmpty)
        #expect(r.service.fill?.current?.keyed == false)

        r.service.islandShows(.snapFill, open: true)
        #expect(r.service.fill?.isOpen == true)
        r.service.islandShows(.inbox, open: true)
        #expect(r.service.fill?.isOpen == false)
        #expect(!r.service.holdsIsland && keys.held.isEmpty)
    }

    /// The palette closes first, so Fill opening after its move stays open.
    @Test func aSizeChosenFromTheKeysOffersFill() {
        let r = rig()
        let keys = attachFill(r)
        r.service.openKeyboardPalette()
        press(r.service, SnapKeys.Key.right)
        press(r.service, SnapKeys.Key.return)
        #expect(r.service.palette.mode == .drag)
        #expect(r.service.fill?.isOpen == true)
        #expect(r.service.holdsIsland)
        #expect(keys.held.count == 1, "after ⌃⌥S the keys go on to Fill's 1–4")
        #expect(r.service.fill?.current?.keyed == true)
    }

    /// ⌃⌥← and a layout's key: the next keystroke is the user's, for their
    /// app, so Fill takes no keys after them.
    @Test func aSizesShortcutOffersFillWithoutTheKeys() {
        let r = rig()
        let keys = attachFill(r)
        r.coordinator.performOnFocusedWindow(.left)
        #expect(r.service.fill?.isOpen == true)
        #expect(keys.held.isEmpty)
        #expect(r.service.fill?.current?.keyed == false)

        let layout = SnapLayout(name: "Wide", zones: [GridFrame(col: 0, row: 0, cols: 16, rows: 12)])
        r.service.bindHotkeys = { _, _ in [:] }
        r.service.layouts = [layout]
        r.coordinator.performLayout(layout.id)
        #expect(r.service.fill?.current?.gap.name == "the right third")
        #expect(keys.held.isEmpty)
    }

    /// On a portrait display a gap is already where it goes: a column left
    /// of a snap is offered as that column, never turned into a row as a
    /// third of the palette's would be.
    @Test func onAPortraitDisplayAGapIsPlacedAsItIs() {
        let portrait = CGRect(x: 0, y: 0, width: 1200, height: 2400)
        let r = rig(displays: [portrait])
        let beside = CandidateWindow(pid: 7, windowID: 70, bundleId: "com.apple.Safari", ownerName: "Safari",
                                     bounds: CGRect(x: 100, y: 1500, width: 800, height: 600), layer: 0)
        r.service.attachFill(
            island: FillController.Island(open: {}, close: {}, takeKeys: { _, _ in 1 }, releaseKeys: { _ in },
                                          mayOffer: { true }),
            candidates: { [beside] }, links: nil, footprint: { _ in },
            sleep: { _ in await ManualSleeper().sleep(.seconds(6)) })
        r.coordinator.apply(frame: GridFrame(col: 8, row: 0, cols: 4, rows: 12), to: window)
        #expect(r.service.fill?.current?.gap.frame == GridFrame(col: 0, row: 0, cols: 8, rows: 12))
        #expect(r.service.fill?.current?.gap.rect == CGRect(x: 0, y: 0, width: 400, height: 2400), "a column, as offered")
    }

    @Test func aWindowFillPlacesIsLinkedWithTheSnap() {
        let r = rig()
        let watch = FakeWindowWatch()
        watch.add(pid: 5, CGRect(x: 0, y: 0, width: 1200, height: 1200))
        watch.add(pid: 7, CGRect(x: 1200, y: 0, width: 1200, height: 1200))
        let links = LinkedEdgesController(watch: watch, now: { 0 })
        _ = attachFill(r, links: links)
        r.coordinator.apply(frame: GridFrame(col: 0, row: 0, cols: 12, rows: 12), to: window)
        r.service.fill?.choose(0)
        #expect(r.moves.value.map(\.1) == [CGRect(x: 0, y: 0, width: 1200, height: 1200),
                                            CGRect(x: 1200, y: 0, width: 1200, height: 1200)])
        #expect(links.links.count == 1)
        #expect(r.service.fill?.isOpen == false, "the only gap is filled")
    }

    /// A linked window closing takes what restore and undo remembered of it.
    @Test func aLinkedWindowClosingIsForgottenByRestoreAndUndo() {
        let r = rig()
        let watch = FakeWindowWatch()
        let snapped = watch.add(pid: 5, CGRect(x: 0, y: 0, width: 1200, height: 1200))
        watch.add(pid: 7, CGRect(x: 1200, y: 0, width: 1200, height: 1200))
        let links = LinkedEdgesController(watch: watch, now: { 0 })
        _ = attachFill(r, links: links)
        let numbered = DraggedWindow(id: 5, frame: window.frame, windowID: 50)
        r.coordinator.apply(frame: GridFrame(col: 0, row: 0, cols: 12, rows: 12), to: numbered)
        r.service.fill?.choose(0)
        #expect(links.links.count == 1)
        #expect(r.coordinator.controller.memory.hasOriginal(for: .window(50)))
        watch.close(snapped)
        #expect(!r.coordinator.controller.memory.hasOriginal(for: .window(50)))
    }

    /// Any app quitting takes what restore and undo remembered of its
    /// windows: a pid is given to a later app, which must not inherit them.
    @Test func anAppQuittingIsForgottenByRestoreAndUndo() {
        let service = SnapService(defaults: suite(), persists: false)
        let controller = SnapController(mover: { _, t in .success(t) }, displays: { [self.display] })
        let coordinator = SnapCoordinator(controller: controller, focusedWindow: { nil })
        let quit = Box<(@MainActor (pid_t) -> Void)?>(nil)
        service.attach(probe: { _ in nil }, track: { _ in nil }, notchRect: { .zero }, displays: { 1 },
                       shiftDown: { false }, coordinator: coordinator,
                       appQuits: { heard in quit.value = heard; return nil })
        coordinator.apply(frame: GridFrame(col: 0, row: 0, cols: 12, rows: 12), to: window)
        #expect(controller.memory.hasOriginal(for: window.key))
        quit.value?(5)
        #expect(!controller.memory.hasOriginal(for: window.key))
    }

    /// Linked edges read the gap from the service's setting, as it is now.
    @Test func theLinksKeepTheServicesGap() {
        let r = rig()
        let links = LinkedEdgesController(watch: FakeWindowWatch(), now: { 0 })
        _ = attachFill(r, links: links)
        r.service.padding = 8
        #expect(links.gap() == 8)
        r.service.padding = 12
        #expect(links.gap() == 12)
    }

    /// "Enable window snapping" off: linked edges let go, an open Fill
    /// closes, Up next offers no desk and Open terminal tiles nothing. On
    /// again, they come back.
    @Test func turningSnappingOffHoldsWhatElseItRunsAndOnBringsItBack() throws {
        let r = rig()
        r.service.bindHotkeys = { _, _ in [:] }
        let watch = FakeWindowWatch()
        watch.add(pid: 5, CGRect(x: 0, y: 0, width: 1200, height: 1200))
        watch.add(pid: 7, CGRect(x: 1200, y: 0, width: 1200, height: 1200))
        let links = LinkedEdgesController(watch: watch, now: { 0 })
        _ = attachFill(r, links: links)
        r.coordinator.apply(frame: GridFrame(col: 0, row: 0, cols: 12, rows: 12), to: window)
        r.service.fill?.choose(0)
        #expect(links.links.count == 1)
        r.coordinator.apply(frame: GridFrame(col: 0, row: 0, cols: 12, rows: 12), to: window)
        #expect(r.service.fill?.isOpen == true)

        let store = try LunaStore(mode: .local(.testHost), inMemory: true)
        let desks = DeskService(context: { store.mainContext }, windows: { [] }, screens: { [] },
                                apply: { _, _ in .noWindow })
        r.service.attachDesks(desks)
        desks.offerRestore(desks.capture())
        r.service.sessionEditor = "com.microsoft.VSCode"
        #expect(r.service.deskOffer == .restoreBeforeFocus)
        #expect(r.service.tilingEditor == "com.microsoft.VSCode")

        r.service.isEnabled = false
        #expect(links.links.isEmpty && watch.liveCount == 0)
        #expect(r.service.fill?.isOpen == false)
        #expect(r.service.deskOffer == nil)
        #expect(r.service.tilingEditor == nil)

        r.service.isEnabled = true
        #expect(r.service.deskOffer == .restoreBeforeFocus, "the offer was held, not dropped")
        #expect(r.service.tilingEditor == "com.microsoft.VSCode")
    }

    // MARK: - App rules

    /// A desk opening Xcode puts its window where the desk has it, and
    /// Xcode's rule, waiting for the frame to settle, leaves it there.
    @Test func aRuleLeavesAWindowTheDeskPutBack() async throws {
        let r = rig()
        let watch = FakeWindowWatch()
        let launched = RunningApp(pid: 5, bundleId: "com.apple.dt.Xcode")
        let ruled = Box<[GridFrame]>([])
        let sleeper = ManualSleeper()
        let rules = AppRulesController(
            rules: { [AppRule(bundleId: "com.apple.dt.Xcode", appName: "Xcode",
                              target: .init(frame: GridFrame(col: 16, row: 0, cols: 8, rows: 12), command: .rightThird),
                              display: .windowsOwn, when: .everyNewWindow)] },
            active: { true }, watch: watch, displayNames: { [] },
            apply: { frame, _, _ in ruled.value.append(frame); return .noWindow },
            sleep: { await sleeper.sleep($0) }, mouseDown: { false })
        r.service.attachRules(rules)
        let windows = Box([xcode])
        let desks = try attachDesks(r, windows: windows)
        windows.value = [CandidateWindow(pid: 5, windowID: 50, bundleId: "com.apple.dt.Xcode", ownerName: "Xcode",
                                         bounds: CGRect(x: 600, y: 200, width: 900, height: 700), layer: 0)]

        watch.launch(launched)
        let opening = watch.create(pid: 5, CGRect(x: 600, y: 200, width: 900, height: 700))
        await sleeper.untilWaiting(1)   // the rule waits for its frame to settle
        // The desk's move lands it where the desk has it.
        opening.frame = CGRect(x: 0, y: 0, width: 1200, height: 1200)
        _ = await desks.startPutBack(slot: 2)?.value
        for _ in 0...AppRulesController.maxChecks {
            sleeper.fire()
            await sleeper.untilWaiting(1)
        }
        await rules.settle()
        #expect(r.moves.value.map(\.1) == [CGRect(x: 0, y: 0, width: 1200, height: 1200)], "the desk's place")
        #expect(ruled.value.isEmpty, "the rule moved nothing")
    }

    /// The service's rules are what the controller follows: changing them,
    /// or turning snapping off, adds and removes the observers at once.
    @Test func changingTheRulesMovesTheObservers() {
        let service = SnapService(defaults: suite(), persists: false)
        let watch = FakeWindowWatch()
        watch.running = [RunningApp(pid: 50, bundleId: "com.apple.Terminal")]
        service.attachRules(AppRulesController(
            rules: { [weak service] in service?.rules ?? [] },
            active: { [weak service] in service?.isEnabled ?? false },
            watch: watch, displayNames: { [] },
            apply: { _, _, _ in .noWindow }))
        #expect(watch.liveCount == 0, "no rule, nothing followed")

        service.rules = [AppRule(bundleId: "com.apple.Terminal", appName: "Terminal",
                                 target: .init(frame: GridFrame(col: 16, row: 0, cols: 8, rows: 12), command: .rightThird),
                                 display: .windowsOwn, when: .everyNewWindow)]
        #expect(watch.live(50).count == 1)

        service.isEnabled = false
        #expect(watch.liveCount == 0, "snapping off follows nothing")
        service.isEnabled = true
        #expect(watch.live(50).count == 1)

        service.rules = []
        #expect(watch.liveCount == 0)
    }
}
