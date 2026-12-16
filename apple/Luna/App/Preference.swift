import Foundation

/// Where each of Luna's settings is kept in UserDefaults. The keys are the
/// ones every earlier build wrote: renaming one forgets the user's choice.
enum Preference: String {
    case soundEnabled, soundVolume, muteWhenTerminalFocused
    case autoCloseInterval, absenceInterval, greetThreshold
    case hotkeyEnabled, hotkeyFlags, hotkeyCode
    case islandRestItem, pomodoroConfig, githubAlerts, focusRules
    case vercelProjectFilter, activeIntegrations
    case agentsFontSize, appIcon
    case deviceId, iCloudSync
    case assistantEngine, privateCloud, assistantAccounts
    case writing
    case actions
    case chatRules, teams, teamsInbox
    case harness, harnessKeys, harnessSpend
    case featureFlags, labsUnlocked
    case sessionSnippets
    case machineEndpoint, machineFolder, machineCommand, machineZoneTold, machineNotices

    /// Writes `value`. Not from the test host, which runs as Luna.app and
    /// would overwrite the user's own settings.
    func save(_ value: Any) {
        guard !HookServer.isTestHost else { return }
        UserDefaults.standard.set(value, forKey: rawValue)
    }

    /// Writes `value` as JSON, for what UserDefaults cannot hold itself.
    func save(json value: some Encodable) {
        if let data = try? JSONEncoder().encode(value) { save(data) }
    }

    /// The saved value, or nil when there is none or it is of another type.
    func read<Value>(_ type: Value.Type, from defaults: UserDefaults = .standard) -> Value? {
        defaults.object(forKey: rawValue) as? Value
    }

    func read<Value: Decodable>(json type: Value.Type, from defaults: UserDefaults = .standard) -> Value? {
        defaults.data(forKey: rawValue).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }
}
