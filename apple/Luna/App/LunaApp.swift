import SwiftUI
import AppKit
import LunaDesign

/// Luna has no window of its own: the island is a panel `AppDelegate` puts
/// up, and Settings is a window it opens.
@main
struct LunaApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() { Composition.install() }

    /// SwiftUI needs one scene. This one is built only if it is ever shown.
    var body: some Scene {
        Settings { DeferredView { SettingsView() }.lunaEnvironment() }
    }
}
