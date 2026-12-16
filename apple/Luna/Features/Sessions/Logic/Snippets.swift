import Foundation
import Observation

/// A saved prompt (docs/notch/SESSION-ROADMAP.md §4.15): its name, its words with
/// placeholders, and the project it belongs to (nil: every project).
struct PromptSnippet: Codable, Equatable, Sendable, Identifiable {
    var id = UUID()
    var name: String
    var text: String
    /// The project folder's path it is offered in; nil in every project.
    var folder: String? = nil
}

/// Snippets, pure: which a session's `/` offers, their command names, and
/// their placeholders filled from the session.
enum Snippets {
    /// What a snippet's text may name, filled when it is picked.
    nonisolated static let placeholders = ["ticket", "ticket.title", "branch", "pr", "folder"]

    /// `/fix-the-check`: the name, lower case, a dash between words.
    nonisolated static func command(_ s: PromptSnippet) -> String { SessionMentions.slug(s.name) }

    /// The snippets for a session in `folder`: its project's first, then every project's.
    nonisolated static func offered(_ all: [PromptSnippet], folder: URL?) -> [PromptSnippet] {
        let path = folder?.standardizedFileURL.path
        let own = all.filter { $0.folder != nil && $0.folder == path }
        return own + all.filter { $0.folder == nil }
    }

    /// The text with each `{name}` filled; an unknown or empty one left as written, for the user to fill.
    nonisolated static func fill(_ text: String, _ values: [String: String]) -> String {
        var out = text
        for (key, value) in values where !value.isEmpty { out = out.replacingOccurrences(of: "{\(key)}", with: value) }
        return out
    }

    /// The placeholders a text names that Luna doesn't know.
    nonisolated static func unknown(_ text: String) -> [String] {
        text.matches(of: /\{([a-z.]+)\}/).map { String($0.output.1) }.filter { !placeholders.contains($0) }
    }

    /// A session's values: its ticket, branch, pull request and folder.
    nonisolated static func values(ticket: String?, title: String?, branch: String?, pr: URL?, folder: URL?) -> [String: String] {
        ["ticket": ticket ?? "", "ticket.title": title ?? "", "branch": branch ?? "",
         "pr": pr?.absoluteString ?? "", "folder": folder?.lastPathComponent ?? ""]
    }
}

/// The snippets this Mac keeps (Settings → Sessions), in defaults as JSON.
@MainActor
@Observable
final class SnippetStore {
    static let shared = SnippetStore(defaults: HookServer.isTestHost ? nil : .standard)

    private(set) var all: [PromptSnippet]
    @ObservationIgnored private let defaults: UserDefaults?

    init(defaults: UserDefaults?) {
        self.defaults = defaults
        all = defaults.flatMap { Preference.sessionSnippets.read(json: [PromptSnippet].self, from: $0) } ?? []
    }

    func save(_ snippet: PromptSnippet) {
        if let i = all.firstIndex(where: { $0.id == snippet.id }) { all[i] = snippet } else { all.append(snippet) }
        persist()
    }

    func remove(_ id: UUID) {
        all.removeAll { $0.id == id }
        persist()
    }

    private func persist() {
        guard defaults != nil else { return }
        Preference.sessionSnippets.save(json: all)
    }
}
