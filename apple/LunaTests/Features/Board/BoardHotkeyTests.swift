import Testing
import Foundation
import AppKit
import Carbon.HIToolbox
@testable import Luna
import LunaCore
import LunaDesign

/// ⌘⇧B opens Luna's window from anywhere, as a Carbon hotkey (no permission,
/// both builds), not only while the menu bar's menu is open.
@MainActor
struct BoardHotkeyTests {
    @Test func itIsCommandShiftA() {
        #expect(BoardHotkey.open == KeyboardShortcut(keyCode: UInt16(kVK_ANSI_B), modifiers: [.command, .shift]))
    }

    /// The test host binds nothing: a test run never takes ⌘⇧B from the user's apps.
    @Test func theTestHostLeavesItAlone() {
        let hotkey = BoardHotkey()
        hotkey.start { }
        #expect(hotkey.hotkey.status == .off)
    }
}
