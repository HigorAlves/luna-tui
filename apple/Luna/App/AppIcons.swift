import AppKit
import Observation

/// The running app's icon: the Dock and ⌘-Tab while a Luna window is open
/// (`DockPresence`), Settings → About, alerts. Picked in Settings → General.
///
/// Drawn by docs/design/icons/buddy-icons.html (Luna's mark) and exported into
/// Assets.xcassets/AppIcons by scripts/notch/export-buddy-icons.py. The bundle's own
/// icon — Finder, Launchpad, Spotlight, notifications — is Eclipse and stays
/// Eclipse: macOS has no alternate app icons (`CFBundleAlternateIcons` is iOS,
/// tvOS, visionOS and watchOS only), and rewriting a signed bundle's icon would
/// break its signature.
@MainActor
enum AppIcons {
    static func image(for choice: AppIconChoice) -> NSImage? {
        NSImage(named: choice.assetName)
    }

    static func apply(_ choice: AppIconChoice) {
        // nil puts the bundle's icon back, which is Eclipse.
        NSApp.applicationIconImage = image(for: choice)
    }

    /// Applies `choice()` now, and again whenever what it reads changes.
    ///
    /// `withObservationTracking` is one-shot and calls `onChange` before the
    /// write lands, so it re-applies and re-registers on the next main-actor turn.
    static func follow(_ choice: @escaping @MainActor () -> AppIconChoice) {
        withObservationTracking {
            apply(choice())
        } onChange: {
            Task { @MainActor in follow(choice) }
        }
    }
}
