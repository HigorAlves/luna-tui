import Testing
import Foundation
import AppKit
@testable import Luna
import LunaCore
import LunaDesign

/// ⌘⇧B opens Luna's window from anywhere, as a Carbon hotkey (no permission,
/// both builds), not only while the menu bar's menu is open.
@MainActor
struct BoardHotkeyTests {
    /// The test host binds nothing: a test run never takes ⌘⇧B from the user's apps.
    @Test func theTestHostLeavesItAlone() {
        let hotkey = BoardHotkey()
        hotkey.start { }
        #expect(hotkey.hotkey.status == .off)
    }
}
