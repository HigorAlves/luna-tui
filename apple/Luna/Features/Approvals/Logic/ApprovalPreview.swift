import Foundation

/// What an approval would change, shown in its card (Labs: Session tools,
/// the Ghostex study's pin 20): an edit's or a write's diff as the thread's
/// diffs draw it (`Diff`'s rules), eight lines and "⋯ N more lines"; a
/// command whole, with the folder it would run in. Pure, made from the held
/// request's own input as it arrives; nothing is read from disk.
struct ApprovalPreview: Equatable, Sendable {
    enum Body: Equatable, Sendable {
        /// The file's name, the lines shown, how many more there are.
        case diff(file: String, lines: [DiffLine], more: Int)
        case command(String, folder: String?)
    }

    let body: Body
    /// The whole change, for Show all.
    let all: [DiffLine]
    let added: Int
    let removed: Int

    nonisolated static let shownLines = 8

    /// "+5 −1", the whole change's.
    var counts: String { "+\(added) −\(removed)" }

    /// "⋯ 3 more lines", nil when nothing was cut.
    nonisolated static func moreLine(_ more: Int) -> String? {
        more > 0 ? "⋯ \(more) more line\(more == 1 ? "" : "s")" : nil
    }

    /// From a PermissionRequest's payload: its tool, input and folder.
    nonisolated static func make(payload: [String: Any]) -> ApprovalPreview? {
        make(tool: payload["tool_name"] as? String ?? "", input: payload["tool_input"] as? [String: Any] ?? [:],
             cwd: payload["cwd"] as? String ?? "")
    }

    nonisolated static func make(tool: String, input: [String: Any], cwd: String) -> ApprovalPreview? {
        let file = (input["file_path"] as? String).map { URL(filePath: $0).lastPathComponent } ?? ""
        let lines: [DiffLine]
        switch tool {
        case "Edit":
            guard let old = input["old_string"] as? String, let new = input["new_string"] as? String else { return nil }
            lines = Diff.lines(old: old, new: new)
        case "MultiEdit":
            let edits = (input["edits"] as? [[String: Any]] ?? []).compactMap { e -> [DiffLine]? in
                guard let old = e["old_string"] as? String, let new = e["new_string"] as? String else { return nil }
                return Diff.lines(old: old, new: new)
            }
            guard !edits.isEmpty else { return nil }
            lines = Array(edits.joined(separator: [DiffLine(mark: .hunk, text: "⋯")]))
        case "Write":
            guard let content = input["content"] as? String else { return nil }
            lines = Diff.lines(old: "", new: content)
        case "Bash":
            guard let command = input["command"] as? String, !command.isEmpty else { return nil }
            return ApprovalPreview(body: .command(command, folder: cwd.isEmpty ? nil : cwd), all: [], added: 0, removed: 0)
        default:
            return nil
        }
        let counts = Diff.counts(lines)
        return ApprovalPreview(body: .diff(file: file, lines: Array(lines.prefix(shownLines)), more: max(0, lines.count - shownLines)),
                               all: lines, added: counts.added, removed: counts.removed)
    }
}
