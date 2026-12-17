import Testing
import AppKit
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The menu bar icon's snapping items: Desks ▸ with each desk and a way to
/// save one, each item wearing an SF Symbol that macOS 27 is asked to show.
@MainActor
struct SnapMenuTests {

    private func desk(_ name: String, slot: Int) -> DeskSummary {
        DeskSummary(id: UUID(), name: name, slot: slot, apps: [], displays: [], windowCount: 0,
                    displayShape: "", openMissingApps: false, offerOnConnect: false)
    }

    private func expectSymbol(_ item: NSMenuItem, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(item.image != nil, "\(item.title) wears a symbol", sourceLocation: sourceLocation)
        if #available(macOS 27, *) {
            #expect(item.preferredImageVisibility == .visible, sourceLocation: sourceLocation)
        }
    }

    @Test func desksHasASubmenu() throws {
        let items = SnapMenu.shared.items()
        let desks = try #require(items.first { $0.title == "Desks" })
        expectSymbol(desks)
        #expect(desks.submenu != nil)
        #expect(desks.submenu?.delegate === SnapMenu.shared, "filled when it opens, from the desks as they are")
    }

    /// Park Window sits beside Desks and parks the window in front; the
    /// windows parked come back from Parked Windows ▸ after it.
    @Test func parkWindowIsBesideDesks() throws {
        let items = SnapMenu.shared.items()
        #expect(items.map(\.title) == ["Desks", "Park Window", "Parked Windows"])
        let park = try #require(items.first { $0.title == "Park Window" })
        expectSymbol(park)
        #expect(park.action == #selector(SnapMenu.parkWindow(_:)))
        #expect(park.target === SnapMenu.shared)
        let parked = try #require(items.last)
        expectSymbol(parked)
        #expect(parked.submenu?.delegate === SnapMenu.shared, "filled when it opens, from the shelf as it is")
    }

    // MARK: - Parked windows

    private let utc = TimeZone(identifier: "UTC")!
    private let tenTwelve = Date(timeIntervalSince1970: 1_792_145_520)   // 2026-10-16 10:12 UTC

    private func shelf(parking: Bool = true) -> (ParkedShelf, ParkedShelfTests.Bridge) {
        let bridge = ParkedShelfTests.Bridge()
        bridge.add(pid: 20, CGRect(x: 200, y: 120, width: 900, height: 700))
        bridge.add(pid: 30, CGRect(x: 1000, y: 300, width: 400, height: 500))
        bridge.apps = [20: ("com.apple.Safari", "Safari"), 30: ("com.apple.Notes", "Notes")]
        let island = ParkedShelfTests.Island()
        let at = tenTwelve
        let shelf = ParkedShelf(bridge: bridge, island: island.hooks, now: { at })
        if parking {
            shelf.park(DraggedWindow(id: 20, frame: CGRect(x: 200, y: 120, width: 900, height: 700), windowID: 200))
            shelf.park(DraggedWindow(id: 30, frame: CGRect(x: 1000, y: 300, width: 400, height: 500), windowID: 300))
        }
        return (shelf, bridge)
    }

    /// One item a parked window — its app and when — each wearing its app's
    /// icon, or a window's symbol; then Put All Back.
    @Test func eachParkedWindowThenPuttingAllBack() throws {
        let (shelf, _) = shelf()
        let items = SnapMenu.parkedItems(shelf.parked, target: SnapMenu.shared,
                                         locale: Locale(identifier: "en_GB"), timeZone: utc)
        #expect(items.map(\.title) == ["Safari · parked 10:12", "Notes · parked 10:12", "", "Put All Back"])
        #expect(items[2].isSeparatorItem)
        #expect(items[0].representedObject as AnyObject? === shelf.parked[0])
        #expect(items[1].representedObject as AnyObject? === shelf.parked[1])
        #expect(items[0].action == #selector(SnapMenu.putBackParked(_:)))
        #expect(items[3].action == #selector(SnapMenu.putAllBack(_:)))
        for item in items where !item.isSeparatorItem {
            expectSymbol(item)
            #expect(item.target === SnapMenu.shared)
        }
    }

    /// Choosing one puts that window back where it was; Put All Back, every one.
    @Test func choosingAParkedWindowPutsItBack() throws {
        let (shelf, bridge) = shelf()
        let menu = SnapMenu()
        menu.shelf = { shelf }
        let items = SnapMenu.parkedItems(shelf.parked, target: menu)
        menu.putBackParked(items[1])
        #expect(shelf.parked.map(\.appName) == ["Safari"])
        #expect(bridge.windows[1].minimized == false)
        #expect(bridge.windows[0].minimized == true)
        // Chosen again from a menu opened before: it is no longer parked.
        menu.putBackParked(items[1])
        #expect(shelf.parked.map(\.appName) == ["Safari"])

        menu.putAllBack(items[3])
        #expect(shelf.parked.isEmpty)
        #expect(bridge.windows.allSatisfy { !$0.minimized })
    }

    /// Parked Windows ▸ shows only while a window is parked, and never while
    /// window snapping is off.
    @Test func parkedWindowsShowsOnlyWhileSomethingIsParked() async throws {
        let service = SnapService(defaults: UserDefaults(suiteName: "SnapMenuTests-\(UUID().uuidString)")!, persists: false)
        let (shelf, _) = shelf(parking: false)
        let menu = SnapMenu()
        let parked = try #require(menu.items().last)
        menu.follow({ service.isEnabled }, parked: { shelf.count })
        #expect(parked.isHidden, "nothing parked")

        shelf.park(DraggedWindow(id: 20, frame: CGRect(x: 200, y: 120, width: 900, height: 700), windowID: 200))
        await until { !parked.isHidden }
        #expect(!parked.isHidden)
        shelf.putBack(0)
        await until { parked.isHidden }
        #expect(parked.isHidden, "the last one put back")
    }

    @Test func parkedWindowsHidesWhileSnappingIsOff() async throws {
        let service = SnapService(defaults: UserDefaults(suiteName: "SnapMenuTests-\(UUID().uuidString)")!, persists: false)
        let (shelf, _) = shelf()
        let menu = SnapMenu()
        let parked = try #require(menu.items().last)
        menu.follow({ service.isEnabled }, parked: { shelf.count })
        #expect(!parked.isHidden)
        service.isEnabled = false
        await until { parked.isHidden }
        #expect(parked.isHidden)
        service.isEnabled = true
        await until { !parked.isHidden }
        #expect(!parked.isHidden)
    }

    @Test func eachDeskThenSaving() throws {
        let coding = desk("Coding", slot: 1), call = desk("Call", slot: 0)
        let items = SnapMenu.deskItems([coding, call], target: SnapMenu.shared)
        #expect(items.map(\.title) == ["Coding", "Call", "", "Save Current Windows as Desk…"])
        #expect(items[2].isSeparatorItem)
        #expect(items[0].representedObject as? UUID == coding.id)
        #expect(items[1].representedObject as? UUID == call.id)
        #expect(items[0].action == #selector(SnapMenu.putBack(_:)))
        #expect(items[3].action == #selector(SnapMenu.saveDesk(_:)))
        for item in items where !item.isSeparatorItem {
            expectSymbol(item)
            #expect(item.target === SnapMenu.shared)
        }
    }

    /// With window snapping off the menu offers no desk and no parking:
    /// Desks, Park Window and the line above them hide, and come back on.
    @Test func theItemsHideWhileSnappingIsOff() async {
        let service = SnapService(defaults: UserDefaults(suiteName: "SnapMenuTests-\(UUID().uuidString)")!, persists: false)
        let menu = SnapMenu()
        let items = menu.items().filter { $0.title != "Parked Windows" } + [menu.separator]
        menu.follow({ service.isEnabled }, parked: { 0 })
        #expect(items.allSatisfy { !$0.isHidden })

        service.isEnabled = false
        await until { items.allSatisfy { $0.isHidden } }
        #expect(items.allSatisfy { $0.isHidden })

        service.isEnabled = true
        await until { items.allSatisfy { !$0.isHidden } }
        #expect(items.allSatisfy { !$0.isHidden })
    }

    /// The observation lands on a later turn of the main actor.
    private func until(_ done: () -> Bool) async {
        for _ in 0..<200 where !done() { await Task.yield() }
    }

    /// Saving names the key the desk will be on as it is bound — moved to
    /// another combination, or none — never a ⌃⌥ it may not have.
    @Test func savingNamesTheDesksKeyAsItIsBound() {
        #expect(SnapMenu.saveMessage(slot: 2, key: "⌃⌥2") == "Every window on every display, by app. ⌃⌥2 puts them back.")
        #expect(SnapMenu.saveMessage(slot: 2, key: "⌃⌥⌘2") == "Every window on every display, by app. ⌃⌥⌘2 puts them back.")
        let unbound = SnapMenu.saveMessage(slot: 2, key: nil)
        #expect(!unbound.contains("⌃⌥"))
        #expect(unbound.contains("Desk 2"))
        #expect(SnapMenu.saveMessage(slot: 0, key: nil) == "Every window on every display, by app.")
    }

    /// The key a desk on slot N gets is Desk N's, as Settings has it.
    @Test func aSlotsKeyIsItsDeskCommands() {
        var commands = SnapCommand.defaults
        #expect(SnapMenu.deskKey(slot: 2, commands: commands) == "⌃⌥2")
        if let i = commands.firstIndex(where: { $0.id == .desk2 }) { commands[i].shortcut = nil }
        #expect(SnapMenu.deskKey(slot: 2, commands: commands) == nil)
        #expect(SnapMenu.deskKey(slot: 0, commands: commands) == nil)
    }

    @Test func withNoDesksThereIsOnlySaving() {
        let items = SnapMenu.deskItems([], target: SnapMenu.shared)
        #expect(items.map(\.title) == ["Save Current Windows as Desk…"])
    }
}
