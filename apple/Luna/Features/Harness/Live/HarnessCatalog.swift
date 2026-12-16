import Foundation
import Observation

/// Every harness Start can run: the two built in, the ones installed Claude
/// Code plugins ship, and the user's own. Plugins are read, never written:
/// `~/.claude/plugins/installed_plugins.json` says where each one is, and a
/// `luna-harness.json` at its root is its recipe.
@MainActor
@Observable
final class HarnessCatalog {
    static let shared = HarnessCatalog()

    /// A plugin's recipe that would not load, and why: Settings shows it.
    struct Refused: Equatable, Sendable {
        var plugin: String
        var why: String
    }

    private(set) var fromPlugins: [HarnessRecipe] = []
    private(set) var refused: [Refused] = []
    /// Plugin names installed, for a recipe's `needsPlugin`.
    private(set) var installedPlugins: Set<String> = []
    /// Each installed plugin's version, as the registry says it ("0.31.0"; empty when it says none):
    /// the recipe sheet's Needs a plugin lists them.
    private(set) var pluginVersions: [String: String] = [:]

    @ObservationIgnored private let pluginsFile: URL
    @ObservationIgnored private var loaded = false

    nonisolated static var defaultPluginsFile: URL {
        FileManager.default.homeDirectoryForCurrentUser.appending(path: ".claude/plugins/installed_plugins.json")
    }

    init(pluginsFile: URL = HarnessCatalog.defaultPluginsFile) {
        self.pluginsFile = pluginsFile
    }

    /// The recipes, built-ins first, then plugins', then the user's.
    func all(user: [HarnessRecipe]) -> [HarnessRecipe] {
        loadOnce()
        return HarnessRecipe.builtIns + fromPlugins + user.map { var r = $0; r.source = .user; return r }
    }

    func recipe(_ id: String?, user: [HarnessRecipe]) -> HarnessRecipe {
        all(user: user).first { $0.id == id } ?? HarnessRecipe.builtIns[0]
    }

    /// Reads the plugins again: Settings' Refresh, and the first ask.
    func refresh() {
        loaded = true
        guard !HookServer.isTestHost else { return }
        let found = Self.scan(pluginsFile: pluginsFile)
        fromPlugins = found.recipes
        refused = found.refused
        installedPlugins = found.installed
        pluginVersions = found.versions
    }

    private func loadOnce() { if !loaded { refresh() } }

    /// What the registry and each plugin's recipe say. Pure but for reading
    /// the files, so tests hand it a folder of their own.
    nonisolated static func scan(pluginsFile: URL) -> (recipes: [HarnessRecipe], refused: [Refused], installed: Set<String>, versions: [String: String]) {
        guard let data = try? Data(contentsOf: pluginsFile),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return ([], [], [], [:]) }
        let plugins = (root["plugins"] as? [String: Any]) ?? root
        var recipes: [HarnessRecipe] = [], refused: [Refused] = [], installed: Set<String> = [], versions: [String: String] = [:]
        for (key, value) in plugins.sorted(by: { $0.key < $1.key }) {
            // "orc@marketplace": the plugin's name is before the @.
            let name = String(key.split(separator: "@").first ?? Substring(key))
            installed.insert(name)
            versions[name] = ((value as? [[String: Any]])?.compactMap { $0["version"] as? String }.last) ?? versions[name] ?? ""
            guard let installs = value as? [[String: Any]],
                  let path = installs.compactMap({ $0["installPath"] as? String }).last else { continue }
            let file = URL(fileURLWithPath: path).appending(path: "luna-harness.json")
            guard let raw = try? Data(contentsOf: file) else { continue }
            do {
                var recipe = try JSONDecoder().decode(HarnessRecipe.self, from: raw)
                recipe.id = "plugin.\(name)"
                recipe.source = .plugin(name)
                if let why = recipe.problem { refused.append(Refused(plugin: name, why: why)) } else { recipes.append(recipe) }
            } catch {
                refused.append(Refused(plugin: name, why: "Its luna-harness.json isn't valid JSON for a recipe."))
            }
        }
        return (recipes, refused, installed, versions)
    }
}
