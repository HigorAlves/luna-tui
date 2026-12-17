import AppKit
import Observation
import BuddyEngine

/// Each buddy's menu bar icon, so the chosen buddy is the one in the menu bar too.
///
/// Drawn by docs/design/icons/buddy-icons.html and exported into Assets.xcassets by
/// scripts/notch/export-buddy-icons.py. The app's own icon is Luna's mark, not the
/// buddy's: see `AppIcons`.
@MainActor
enum BuddyIcons {
    /// Today's status item size, in points.
    static let menuBarSize = NSSize(width: 24, height: 18)

    static func menuBarName(_ id: BuddyID) -> String { "MenuBarIcon-\(id.rawValue)" }

    /// The template image the status item shows for `id`: black on clear, tinted by macOS.
    static func menuBarImage(_ id: BuddyID) -> NSImage? {
        // A copy: the named image is shared, and the status item sizes its own.
        guard let image = NSImage(named: menuBarName(id))?.copy() as? NSImage else { return nil }
        image.size = menuBarSize
        image.isTemplate = true
        image.accessibilityDescription = "Luna"
        return image
    }

    /// Shows `id` in the menu bar.
    static func apply(_ id: BuddyID, to button: NSButton?) {
        if let image = menuBarImage(id) { button?.image = image }
    }

    /// Applies `buddy()` now, and again whenever what it reads changes.
    ///
    /// `withObservationTracking` is one-shot and calls `onChange` before the
    /// write lands, so it re-applies and re-registers on the next main-actor turn.
    static func follow(_ buddy: @escaping @MainActor () -> BuddyID, button: NSButton?) {
        withObservationTracking {
            apply(buddy(), to: button)
        } onChange: {
            Task { @MainActor in follow(buddy, button: button) }
        }
    }
}
