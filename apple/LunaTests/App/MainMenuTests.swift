import Testing
import AppKit
@testable import Luna
import LunaCore
import LunaDesign

/// The menu bar a regular Luna shows: its own menu, Edit, Window.
@MainActor
struct MainMenuTests {
    private func item(_ menu: NSMenu, _ action: String) -> NSMenuItem? {
        menu.items.flatMap { $0.submenu?.items ?? [] }.first { $0.action == NSSelectorFromString(action) }
    }

    private let menu = MainMenu.make(target: NSObject(),
                                     settings: NSSelectorFromString("openSettings"),
                                     about: NSSelectorFromString("openAbout"))

    @Test func threeMenus() {
        #expect(menu.items.map { $0.submenu?.title } == ["Luna", "Edit", "Window"])
    }

    @Test func lunasOwnMenu() throws {
        let settings = try #require(item(menu, "openSettings"))
        #expect(settings.keyEquivalent == ",")
        #expect(settings.title == "Settings…")
        #expect(try #require(item(menu, "openAbout")).title == "About Luna")
        #expect(try #require(item(menu, "hide:")).keyEquivalent == "h")
        #expect(try #require(item(menu, "terminate:")).keyEquivalent == "q")
    }

    @Test func editingWorksInEveryField() throws {
        for (action, key) in [("undo:", "z"), ("redo:", "z"), ("cut:", "x"), ("copy:", "c"), ("paste:", "v"), ("selectAll:", "a")] {
            #expect(try #require(item(menu, action), "Edit has \(action)").keyEquivalent == key)
        }
        #expect(try #require(item(menu, "redo:")).keyEquivalentModifierMask == [.command, .shift])
    }

    @Test func windowMenu() throws {
        #expect(try #require(item(menu, "performMiniaturize:")).keyEquivalent == "m")
        #expect(try #require(item(menu, "performClose:")).keyEquivalent == "w")
    }

    @Test func checkForUpdatesFollowsAbout() throws {
        let delegate = NSObject()   // a menu item holds its target weakly
        let menu = MainMenu.make(target: delegate, settings: NSSelectorFromString("openSettings"),
                                 about: NSSelectorFromString("openAbout"), updates: NSSelectorFromString("checkForUpdates"))
        let luna = try #require(menu.items.first?.submenu)
        #expect(luna.items.map(\.title).prefix(2) == ["About Luna", "Check for Updates…"])
        let updates = try #require(item(menu, "checkForUpdates"))
        #expect(updates.target === delegate)
        #expect(updates.image != nil)
    }

    @Test func noUpdatesItemWithoutAnAction() {
        #expect(menu.items.flatMap { $0.submenu?.items ?? [] }.allSatisfy { $0.title != "Check for Updates…" })
    }
}
