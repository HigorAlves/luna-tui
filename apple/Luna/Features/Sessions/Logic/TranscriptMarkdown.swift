import Foundation

/// Save as Markdown and Copy as Markdown (Labs: Session tools), pure: a
/// session's conversation as Markdown, all of it, its last turns or from a
/// message on; each tool call one line, an edit's diff fenced as ```diff,
/// thinking only when asked. The window's markers are not the conversation.
/// The file goes where the save panel says, named after the title.
enum TranscriptMarkdown {
    enum Turns: Equatable, Sendable {
        case all
        case last(Int)
        /// From the turn holding this message on.
        case from(UUID)
    }

    struct Options: Equatable, Sendable {
        var turns: Turns = .all
        var tools = true
        var thinking = false
        var diffs = true
    }

    /// The conversation in turns: each starts at a prompt (anything before the first is a turn of its own).
    nonisolated static func turns(_ messages: [AgentMessage]) -> [[AgentMessage]] {
        var out: [[AgentMessage]] = []
        for m in messages where m.waiting == nil {
            if m.role == .user || out.isEmpty { out.append([m]) } else { out[out.count - 1].append(m) }
        }
        return out
    }

    nonisolated static func turnCount(_ messages: [AgentMessage]) -> Int {
        turns(messages).filter { $0.first?.role == .user }.count
    }

    nonisolated static func markdown(_ session: AgentSession, options: Options, now: Date = Date()) -> String {
        let numbers = MessageNumbers.numbers(session.messages)
        var all = turns(session.messages)
        switch options.turns {
        case .all: break
        case .last(let n): all = Array(all.suffix(max(1, n)))
        case .from(let id):
            if let i = all.firstIndex(where: { $0.contains { $0.id == id } }) { all = Array(all[i...]) }
        }
        let date = now.formatted(.dateTime.day().month(.abbreviated).year())
        var out = "# \(session.title)\n\n_\(session.kind.displayName) · \(session.cwd.lastPathComponent) · \(date)_\n"
        for turn in all {
            var agentSaid = false
            for m in turn {
                switch m.role {
                case .user:
                    out += "\n## You" + (numbers[m.id].map { " · " + MessageNumbers.label($0) } ?? "") + "\n\n\(m.text)\n"
                case .assistant:
                    if !agentSaid { out += "\n## \(session.kind.displayName)\n"; agentSaid = true }
                    out += "\n\(m.text)\n"
                case .tool:
                    guard options.tools, let tool = m.tool else { continue }
                    if !agentSaid { out += "\n## \(session.kind.displayName)\n\n"; agentSaid = true }
                    out += "- \(tool.label)\n"
                    if options.diffs, !tool.diff.isEmpty { out += "\n" + fence(tool.diff) + "\n" }
                case .thought:
                    guard options.thinking, !m.text.isEmpty else { continue }
                    if !agentSaid { out += "\n## \(session.kind.displayName)\n"; agentSaid = true }
                    out += "\n" + m.text.split(separator: "\n", omittingEmptySubsequences: false).map { "> " + $0 }.joined(separator: "\n") + "\n"
                case .marker:
                    continue
                }
            }
        }
        return out
    }

    /// An edit's lines as a ```diff block.
    nonisolated static func fence(_ lines: [DiffLine]) -> String {
        let body = lines.map { l -> String in
            switch l.mark {
            case .added: "+" + l.text
            case .removed: "-" + l.text
            case .same: " " + l.text
            case .hunk: l.text
            }
        }
        return "```diff\n" + body.joined(separator: "\n") + "\n```\n"
    }

    /// "tighten-the-hook-state.md": the title's words, lowercased, joined by dashes.
    nonisolated static func filename(_ title: String) -> String {
        let words = title.lowercased().split { !($0.isLetter || $0.isNumber) }.map(String.init)
        let stem = String(words.joined(separator: "-").prefix(80)).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return (stem.isEmpty ? "session" : stem) + ".md"
    }
}
