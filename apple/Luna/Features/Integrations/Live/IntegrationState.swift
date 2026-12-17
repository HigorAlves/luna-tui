import Foundation
import LunaCore

/// An integration against what Luna holds now: its Keychain item and the Labs flags.
extension Integration {
    /// True when the user has stored this integration's credential.
    var isConfigured: Bool { keychainKey.map { KeychainStore.shared.get($0) != nil } ?? false }

    /// Shown, followed and polled only while its flag is on (Labs).
    @MainActor func isShown(_ isOn: ((FeatureFlag) -> Bool)? = nil, flags: FeatureFlags = .shared) -> Bool {
        flag.map { isOn?($0) ?? flags.isOn($0) } ?? true
    }

    /// The integrations shown, in order.
    @MainActor static func shown(_ isOn: ((FeatureFlag) -> Bool)? = nil, flags: FeatureFlags = .shared) -> [Integration] {
        allCases.filter { $0.isShown(isOn, flags: flags) }
    }
}
