import Foundation
import LunaCore
import LunaMachine
import LunaRuntime

/// Where the machine is, as this Mac is set: a preference, the default until
/// one is kept. The test host reads nothing.
enum MachineEndpointSetting {
    nonisolated static func live() -> Result<MachineEndpoint, MachineEndpoint.Problem> {
        read(from: HookServer.isTestHost ? nil : .standard)
    }

    nonisolated static func read(from defaults: UserDefaults?) -> Result<MachineEndpoint, MachineEndpoint.Problem> {
        guard let saved = text(in: defaults) else { return .success(.default) }
        do { return .success(try MachineEndpoint(saved)) } catch { return .failure(error) }
    }

    /// What is kept, as it was typed; nil when nothing is.
    nonisolated static func text(in defaults: UserDefaults?) -> String? {
        guard let saved = defaults.flatMap({ Preference.machineEndpoint.read(String.self, from: $0) }) else { return nil }
        let typed = saved.trimmingCharacters(in: .whitespacesAndNewlines)
        return typed.isEmpty ? nil : typed
    }

    /// The default is no preference at all, so a later build may move it.
    nonisolated static func save(_ endpoint: MachineEndpoint, to defaults: UserDefaults?) {
        if endpoint == .default { defaults?.removeObject(forKey: Preference.machineEndpoint.rawValue) }
        else { defaults?.set(endpoint.url.absoluteString, forKey: Preference.machineEndpoint.rawValue) }
    }
}

/// The machine's token, asked at each request for the endpoint that request
/// goes to. On this Mac it is the machine's own (environment, then file),
/// held in memory only; for a machine on another host, and for any in the
/// App Store build, whose sandbox can't read that file, it is the one the
/// user pasted, in the Keychain under that host's name. Never in an agent's
/// environment.
enum MachineTokens {
    nonisolated static let environmentKey = ChildEnvironment.machineTokenKey

    /// The Keychain item of a machine's pasted token: its address, in its one spelling.
    nonisolated static func item(_ endpoint: MachineEndpoint) -> String { "machine-token:" + endpoint.url.absoluteString }

    nonisolated static func takesPasted(_ endpoint: MachineEndpoint, sandboxed: Bool) -> Bool { sandboxed || !endpoint.isLoopback }

    nonisolated static var sandboxed: Bool {
        #if APPSTORE
        true
        #else
        false
        #endif
    }

    nonisolated static func read(_ endpoint: MachineEndpoint, keychain: KeychainStore, sandboxed: Bool,
                                 environment: [String: String], home: URL) -> String? {
        if takesPasted(endpoint, sandboxed: sandboxed) { return keychain.get(item(endpoint)) }
        return MachineToken.read(for: endpoint, environment: environment, home: home)
    }

    /// What Luna's requests send. Nothing of this Mac's is read in the test host.
    nonisolated static let live: @Sendable (MachineEndpoint) -> String? = { endpoint in
        guard !HookServer.isTestHost else { return nil }
        return read(endpoint, keychain: .shared, sandboxed: sandboxed,
                    environment: ProcessInfo.processInfo.environment, home: FileManager.default.homeDirectoryForCurrentUser)
    }

    /// The last four of a token long enough not to be given away by them.
    nonisolated static func last4(_ token: String) -> String? { token.count >= 12 ? String(token.suffix(4)) : nil }

    /// An environment for a child process: Luna's, without the machine's token.
    nonisolated static func withoutToken(_ environment: [String: String]) -> [String: String] {
        ChildEnvironment.withoutMachineToken(environment)
    }
}
