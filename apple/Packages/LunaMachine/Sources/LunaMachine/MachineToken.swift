import Foundation

/// The machine's API token: `MACHINE_API_TOKEN`, else the file the machine writes
/// (`~/.config/hardness/machine-api-token`). Read when a request goes out, held in
/// memory by the caller only, never copied anywhere.
public enum MachineToken {
    /// The file's path under `home`.
    public static func path(home: URL) -> URL {
        home.appending(path: ".config/hardness/machine-api-token", directoryHint: .notDirectory)
    }

    /// The token for `endpoint`. On this Mac it is the machine's own (environment, then file); for
    /// any other host it is what `remote` keeps for it, never this Mac's.
    public static func read(for endpoint: MachineEndpoint,
                            environment: [String: String] = ProcessInfo.processInfo.environment,
                            home: URL = FileManager.default.homeDirectoryForCurrentUser,
                            remote: (MachineEndpoint) -> String? = { _ in nil }) -> String? {
        if endpoint.isLoopback { return read(environment: environment, home: home) }
        let token = remote(endpoint)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return token.isEmpty ? nil : token
    }

    /// The token, or nil when neither the environment nor the file has one.
    public static func read(environment: [String: String] = ProcessInfo.processInfo.environment,
                            home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String? {
        if let given = environment["MACHINE_API_TOKEN"]?.trimmingCharacters(in: .whitespacesAndNewlines), !given.isEmpty {
            return given
        }
        guard let text = try? String(contentsOf: path(home: home), encoding: .utf8) else { return nil }
        let token = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return token.isEmpty ? nil : token
    }
}
