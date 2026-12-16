import Foundation

/// The hero's words: the hour and the user's name, then the buddy asking
/// what the agent should do.
enum HeroGreeting {
    nonisolated static func line(name: String, hour: Int) -> String {
        let part: String
        switch hour {
        case 5..<12:  part = "Good morning"
        case 12..<18: part = "Good afternoon"
        case 18..<23: part = "Good evening"
        default:      part = "Still up"
        }
        return name.isEmpty ? "\(part)." : "\(part), \(name)."
    }

    nonisolated static func prompt(buddy: String, agent: String) -> String {
        "\(buddy) is listening. What should \(agent) work on?"
    }

    /// Three things worth asking first; the folder's name makes them concrete.
    nonisolated static func suggestions(for folder: URL?) -> [String] {
        guard let folder else { return ["Explain this repo", "Run the tests", "Review my changes"] }
        let name = folder.lastPathComponent
        return ["Explain \(name) to me", "Run \(name)'s tests", "Review my uncommitted changes"]
    }

    /// The user's first name, from the account; empty when there is none.
    nonisolated static func firstName() -> String {
        NSFullUserName().split(separator: " ").first.map(String.init) ?? ""
    }
}
