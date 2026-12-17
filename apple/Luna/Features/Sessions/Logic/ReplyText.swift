import Foundation
import LunaDesign

/// What Copy takes from a reply (Labs: Session tools): its Markdown as written, or its words
/// plain; the last finished reply (⌘⇧C) and the last code block (⌘⇧;); and what a code block's
/// fence names, its language and the file and line it quotes.
enum ReplyText {
    typealias Fence = CodeFence

    nonisolated static func markdown(_ message: AgentMessage) -> String { message.text }

    /// The words without their Markdown: what pastes into a plain field.
    nonisolated static func plain(_ markdown: String) -> String {
        func words(_ run: String) -> String { String(MarkdownParser.inline(run).characters) }
        return MarkdownParser.parse(markdown).map { block -> String in
            switch block {
            case .heading(_, let run), .paragraph(let run), .quote(let run): words(run)
            case .bullets(let items): items.map { "• " + words($0) }.joined(separator: "\n")
            case .numbered(let items): items.enumerated().map { "\($0.offset + 1). " + words($0.element) }.joined(separator: "\n")
            case .code(_, let code): code
            case .table(let rows): rows.joined(separator: "\n")
            case .rule: "—"
            }
        }.joined(separator: "\n\n")
    }

    /// The newest answer of a finished turn: the turn under way doesn't count while it works.
    nonisolated static func lastReply(_ messages: [AgentMessage], busy: Bool) -> AgentMessage? {
        let sent = messages.filter { $0.waiting == nil }
        let cut = busy ? (sent.lastIndex { $0.role == .user } ?? sent.endIndex) : sent.endIndex
        return sent[..<cut].last { $0.role == .assistant }
    }

    /// The last fenced block's body.
    nonisolated static func lastCodeBlock(_ text: String) -> String? {
        for block in MarkdownParser.parse(text).reversed() {
            if case .code(_, let code) = block { return code }
        }
        return nil
    }

    /// The last code block of the newest finished reply that has one.
    nonisolated static func lastCodeBlock(_ messages: [AgentMessage], busy: Bool) -> String? {
        guard let last = lastReply(messages, busy: busy), let end = messages.firstIndex(where: { $0.id == last.id }) else { return nil }
        for m in messages[...end].reversed() where m.role == .assistant {
            if let code = lastCodeBlock(m.text) { return code }
        }
        return nil
    }

    /// A fence's info string: its first word the language, a `file:line` the place it quotes.
    nonisolated static func fence(_ info: String?) -> Fence { CodeFence.parse(info) }

    /// The time under a message, in the Mac's own way of saying it.
    nonisolated static func time(_ date: Date?) -> String? {
        date?.formatted(date: .omitted, time: .shortened)
    }
}
