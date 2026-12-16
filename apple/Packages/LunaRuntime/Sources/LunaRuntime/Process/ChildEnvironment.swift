import Foundation

/// What a child process may inherit from Luna.
public enum ChildEnvironment {
    /// The Luna machine's token: never handed to a child.
    public static let machineTokenKey = "MACHINE_API_TOKEN"

    /// An environment for a child process: Luna's, without the machine's token.
    public static func withoutMachineToken(_ environment: [String: String]) -> [String: String] {
        environment.filter { $0.key != machineTokenKey }
    }
}
