import Foundation

/// A session's name, as the session study's "Rename a session" draws it:
/// yours once you name it, Claude Code's own (`ai-title`) until then, the
/// first prompt before Claude Code has one. Claude Code keeps both names in
/// the session's transcript, so `claude --resume` and Luna show the same one.
enum SessionName {
    /// A name is kept up to this many characters.
    static let limit = 80
    /// How long an old name still finds its session in Search.
    static let remembered: TimeInterval = 7 * 86_400

    /// Trimmed and capped; nil when nothing is left (the auto name comes back).
    nonisolated static func clean(_ name: String) -> String? {
        let trimmed = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(limit))
        return trimmed.isEmpty ? nil : trimmed
    }

    /// The names a transcript holds: Claude Code's own and the one `/rename` set.
    struct Names: Equatable, Sendable {
        var ai: String?
        var custom: String?
    }

    /// The latest of each: Claude Code appends them again as the work goes on.
    nonisolated static func names(inTranscript text: String) -> Names {
        var names = Names()
        for line in text.split(separator: "\n") where line.contains("-title\"") {
            guard let data = line.data(using: .utf8),
                  let entry = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }
            switch entry["type"] as? String {
            case "ai-title": if let t = entry["aiTitle"] as? String, !t.isEmpty { names.ai = t }
            case "custom-title": if let t = entry["customTitle"] as? String { names.custom = t.isEmpty ? nil : t }
            default: break
            }
        }
        return names
    }

    /// The line `/rename` writes, appended to the transcript so the resume
    /// picker shows the name: one JSON object, then a newline.
    nonisolated static func titleLine(_ title: String, sessionId: String) -> String {
        let entry: [String: String] = ["type": "custom-title", "customTitle": title, "sessionId": sessionId]
        let data = (try? JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self) + "\n"
    }

    /// The Session tab's line under a name the user set; nil for an auto name (it wears AUTO).
    nonisolated static func origin(renamed: Bool, auto: String?, title: String) -> String? {
        guard renamed else { return nil }
        guard let auto, auto != title else { return "Named by you" }
        return "Named by you · was “\(auto)”"
    }

    /// A name a session had: Search still finds it by that for a week.
    struct Previous: Codable, Equatable, Sendable {
        var name: String
        var at: Date
    }

    nonisolated static func aliases(_ previous: [Previous], now: Date = Date()) -> [String] {
        previous.filter { now.timeIntervalSince($0.at) < remembered }.map(\.name)
    }
}
