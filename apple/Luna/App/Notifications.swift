import Foundation
import BuddyEngine

/// Every `Notification.Name` the app posts, in one place.
///
/// These were split across `IslandWindowController` (7) and `HookServer` (1).
/// Note CLAUDE.md's rule: the buddy is commanded only through `BuddyController`, so
/// nothing here may be used to drive the buddy — these are island, greeting
/// and hook-server signals only.
extension Notification.Name {
    // Island window
    static let islandCollapse    = Notification.Name("luna.islandCollapse")
    static let openFullSettings  = Notification.Name("luna.openFullSettings")

    // Hook server -> controller
    static let hookReveal        = Notification.Name("luna.hookReveal")
    static let hookExpand        = Notification.Name("luna.hookExpand")

    // Greeting <-> IslandWindowController
    static let greetComplete     = Notification.Name("luna.greetComplete")
    static let greetingHover     = Notification.Name("luna.greetingHover")
    static let greetingInterrupt = Notification.Name("luna.greetingInterrupt")
}

extension NotificationCenter {
    /// Asks the island to close, as Escape or a click outside it does.
    static func closeIsland() {
        NotificationCenter.default.post(Notification(name: .islandCollapse))
    }
}
