import Foundation
import LunaCore

extension ModelFavourites {
    /// The stars the pickers read: none while Session tools is off, as if never set (they stay in defaults).
    @MainActor static var current: [String] { FeatureFlags.shared.isOn(.sessionsPro) ? starred() : [] }
}
