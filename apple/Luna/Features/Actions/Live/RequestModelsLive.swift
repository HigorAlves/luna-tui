import Foundation

extension RequestModels {
    /// Whether Claude is on the user's API key: what `pick` reads unless a test says.
    static func claudeOnKey(_ state: IslandState = .shared) -> Bool { state.assistantAccounts.claude == .apiKey }
}
