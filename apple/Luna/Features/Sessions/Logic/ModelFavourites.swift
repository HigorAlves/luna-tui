import Foundation

/// Model favourites (GxComposer.dc.html, pin 30), pure: starred models lead every model picker in the
/// order they were starred, the rest after; the search reads a model's id, names and what it is for.
/// Kept per Mac in defaults (`agents.modelFavourites`, as `SessionsSettings` keeps its `agents.…` keys),
/// each a harness and a model id; none read or written in the test host.
enum ModelFavourites {
    nonisolated static let defaultsKey = "agents.modelFavourites"
    nonisolated static var live: UserDefaults? { HookServer.isTestHost ? nil : .standard }

    /// A star names the harness too: "claudeCode/sonnet".
    nonisolated static func key(_ kind: AgentKind, _ model: String) -> String { "\(kind.rawValue)/\(model)" }

    nonisolated static func ordered(_ models: [AgentModel], kind: AgentKind, starred: [String]) -> [AgentModel] {
        let lead = starred.compactMap { key in models.first { Self.key(kind, $0.id) == key } }
        return lead + models.filter { m in !lead.contains { $0.id == m.id } }
    }

    nonisolated static func isStarred(_ model: AgentModel, kind: AgentKind, starred: [String]) -> Bool {
        starred.contains(key(kind, model.id))
    }

    nonisolated static func matches(_ model: AgentModel, query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return true }
        return [model.id, model.label, ModelNames.label(model), model.resolvedModel ?? "", model.description ?? ""]
            .contains { $0.lowercased().contains(q) }
    }

    nonisolated static func toggled(_ starred: [String], _ key: String) -> [String] {
        starred.contains(key) ? starred.filter { $0 != key } : starred + [key]
    }

    nonisolated static func starred(in defaults: UserDefaults? = live) -> [String] {
        defaults?.stringArray(forKey: defaultsKey) ?? []
    }

    nonisolated static func save(_ starred: [String], in defaults: UserDefaults? = live) {
        defaults?.set(starred, forKey: defaultsKey)
    }
}
