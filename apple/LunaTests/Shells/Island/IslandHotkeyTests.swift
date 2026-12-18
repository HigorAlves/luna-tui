import Testing
import Foundation
import AppKit
import Carbon.HIToolbox
@testable import Luna
import LunaCore
import LunaDesign

/// The island's shortcut was an `NSEvent` global monitor, which macOS feeds key
/// presses only when the app is trusted for Accessibility — never in the App
/// Store build, and in the direct one only once Snapping had asked. It is a
/// Carbon hotkey now, which needs no permission. These bind for real, on
/// combinations nothing uses.
@MainActor
@Suite(.serialized, .tags(.ui))
struct IslandHotkeyTests {

    /// ⌃⌥⇧⌘ plus a function-row key — nothing claims these.
    private func odd(_ keyCode: UInt16) -> KeyboardShortcut {
        KeyboardShortcut(keyCode: keyCode, modifiers: [.control, .option, .shift, .command])
    }

    @Test func modifiersMapOntoCarbonMasks() {
        #expect(KeyboardShortcut.carbonModifiers([.command, .shift]) == UInt32(cmdKey) | UInt32(shiftKey))
        #expect(KeyboardShortcut.carbonModifiers([.control, .option]) == UInt32(controlKey) | UInt32(optionKey))
        #expect(KeyboardShortcut.carbonModifiers([]) == 0)
    }

    @Test func aShortcutBinds() {
        let hotkey = IslandHotkey()
        defer { hotkey.bind(nil) }
        hotkey.bind(odd(122))
        #expect(hotkey.status == .bound)
    }

    @Test func noShortcutIsOff() {
        let hotkey = IslandHotkey()
        hotkey.bind(odd(122))
        hotkey.bind(nil)
        #expect(hotkey.status == .off)
    }

    @Test func aCombinationAlreadyBoundIsReportedTaken() {
        let first = IslandHotkey(), second = IslandHotkey()
        defer { first.bind(nil); second.bind(nil) }
        first.bind(odd(120))
        second.bind(odd(120))
        #expect(second.status == .taken)
    }

    @Test func suspendingLetsTheCombinationGo() {
        // While a recorder listens, the bound keys must reach it, not open the island.
        let hotkey = IslandHotkey(), other = IslandHotkey()
        defer { hotkey.bind(nil); other.bind(nil) }
        hotkey.bind(odd(99))
        hotkey.isSuspended = true
        other.bind(odd(99))
        #expect(other.status == .bound)
        other.bind(nil)
        hotkey.isSuspended = false
        #expect(hotkey.status == .bound)
    }

    // MARK: - Press and release

    /// Hold-to-talk needs the key's release as well as its press; Carbon
    /// sends both to the same handler, told apart by the event's kind.
    @Test func pressAndReleaseAreToldApart() {
        #expect(IslandHotkey.Edge(kind: UInt32(kEventHotKeyPressed)) == .pressed)
        #expect(IslandHotkey.Edge(kind: UInt32(kEventHotKeyReleased)) == .released)
        #expect(IslandHotkey.Edge(kind: 99) == nil)
    }

    @Test func aReleaseHandlerLeavesTheBindingAlone() {
        let hotkey = IslandHotkey()
        defer { hotkey.bind(nil) }
        hotkey.onRelease = {}
        hotkey.bind(odd(118))
        #expect(hotkey.status == .bound)
    }

    // MARK: - Write with Luna's two shortcuts

    @Test func writingBindsBothShortcutsAndUnbindsWhenOff() {
        var settings = WritingSettings()
        settings.polishShortcut = odd(111)
        settings.speakShortcut = odd(103)
        let keys = WritingHotkeys()
        defer { keys.stop() }
        keys.apply(settings)
        #expect(keys.polish.status == .bound)
        #expect(keys.speak.status == .bound)
        settings.speakOn = false
        keys.apply(settings)
        #expect(keys.speak.status == .off)
        #expect(keys.polish.status == .bound)
    }
}
