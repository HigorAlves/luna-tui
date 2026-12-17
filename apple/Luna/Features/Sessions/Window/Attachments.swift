import Foundation

/// Files attached to a message: listed as chips, mentioned by name, sent as
/// a footer the agent can read. The draft never shows a path.
enum Attachments {
    /// A name the user can type after `@`: the file's name, made unique.
    nonisolated static func names(_ urls: [URL]) -> [String] {
        var seen: [String: Int] = [:], out: [String] = []
        for url in urls {
            let base = url.lastPathComponent
            let n = (seen[base] ?? 0) + 1
            seen[base] = n
            out.append(n == 1 ? base : "\(url.deletingPathExtension().lastPathComponent)-\(n).\(url.pathExtension)")
        }
        return out
    }

    /// The attachments as the palette lists them.
    nonisolated static func commands(_ urls: [URL]) -> [AgentCommand] {
        zip(names(urls), urls).map { AgentCommand(name: $0, description: $1.deletingLastPathComponent().path, isSkill: false, path: $1.path, symbol: "paperclip") }
    }

    /// The message as sent: the text, then every attachment's name and path,
    /// so an `@name` in the text means something to the agent.
    nonisolated static func compose(text: String, attachments: [URL]) -> String {
        guard !attachments.isEmpty else { return text }
        let lines = zip(names(attachments), attachments).map { "- @\($0): \($1.path)" }
        return text + "\n\nAttached files (read them as needed):\n" + lines.joined(separator: "\n")
    }
}
