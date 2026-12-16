import Foundation
import LunaDesign

/// The running app's icon, picked in Settings → General. Finder and Launchpad
/// always show the bundle's own icon, Eclipse: macOS has no alternate app icons.
/// The raw value is what is stored, so it never changes.
enum AppIconChoice: String, CaseIterable, Codable, Sendable {
    case eclipse, twoDots, island

    static let `default` = AppIconChoice.eclipse

    var displayName: String {
        switch self {
        case .eclipse: "Eclipse"
        case .twoDots: "Two Dots"
        case .island:  "Island"
        }
    }

    /// The image set in Assets.xcassets/AppIcons, written by export-buddy-icons.py.
    var assetName: String { "AppIcon-\(rawValue)" }

    static func load(from defaults: UserDefaults = .standard) -> AppIconChoice {
        Preference.appIcon.read(String.self, from: defaults).flatMap(AppIconChoice.init(rawValue:)) ?? .default
    }
}
