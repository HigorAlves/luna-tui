import AppKit
import Carbon.HIToolbox

/// ⌘⇧B, Luna's window from anywhere: a Carbon hotkey like the island's and
/// quick capture's (no permission, both builds, the keystroke taken so the
/// app in front doesn't also get it). The menu bar's Board item shows the
/// same keys; on its own that key equivalent answered only while the menu
/// was open.
@MainActor
final class BoardHotkey {
    static let shared = BoardHotkey()
    static let open = KeyboardShortcut(keyCode: UInt16(kVK_ANSI_B), modifiers: [.command, .shift])

    let hotkey = IslandHotkey()

    /// Never in the test host: a test run doesn't take ⌘⇧B from the user's apps.
    func start(_ onFire: @escaping () -> Void) {
        guard !HookServer.isTestHost else { return }
        hotkey.onFire = onFire
        hotkey.bind(Self.open)
    }
}
