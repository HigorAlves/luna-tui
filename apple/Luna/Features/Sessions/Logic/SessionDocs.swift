import Foundation

/// A doc Claude wrote or edited in a session (the inspector's Docs): a plan,
/// notes, a doc of the repository's, the task list. Each write is a version.
struct SessionDoc: Identifiable, Equatable, Sendable {
    enum Kind: String, Sendable {
        case plan, notes, edited, tasks

        /// The tag beside its name: "PLAN".
        var tag: String { rawValue.uppercased() }
    }

    struct Version: Equatable, Sendable {
        /// 1, 2, …: "v2".
        let number: Int
        /// The turn that wrote it, counted from 1.
        let turn: Int
        /// The whole text; nil when it couldn't be rebuilt (read from disk when shown).
        let text: String?
        let added: Int
        let removed: Int
    }

    /// The file's whole path; a plan or task list with no file has none ("").
    let path: String
    let kind: Kind
    /// Oldest first.
    var versions: [Version]
    /// The plan `ExitPlanMode` waits on you with.
    var waiting = false
    /// "~/.claude/plans/", "docs/", "session task list".
    let folder: String
    /// Inside the session's folder: its diff is in Changes too.
    let inProject: Bool

    var id: String { path.isEmpty ? "doc:\(kind.rawValue)" : path }
    var latest: Version? { versions.last }

    /// The file's name, or what it is when it has no file.
    var name: String {
        if !path.isEmpty { return (path as NSString).lastPathComponent }
        return kind == .tasks ? "Tasks" : "Plan"
    }

    /// The newest version's first heading, else its name.
    var title: String { latest?.text.flatMap(SessionDocs.title(of:)) ?? name }

    /// The task list's ticks: done, of all.
    var tasksDone: (done: Int, of: Int) {
        let lines = (latest?.text ?? "").split(separator: "\n")
        return (lines.filter { $0.hasPrefix("- [x]") }.count, lines.filter { $0.hasPrefix("- [") }.count)
    }
}

/// The session's docs, read off its tool calls: no file is watched, and a
/// version that can't be rebuilt from them is read from disk when shown.
enum SessionDocs {
    /// What counts as a doc: Markdown and plain text. Code stays in Changes.
    nonisolated static let extensions: Set<String> = ["md", "markdown", "mdx", "txt"]

    nonisolated static func isDoc(_ path: String) -> Bool {
        extensions.contains((path as NSString).pathExtension.lowercased())
    }

    /// The first heading, without its marks.
    nonisolated static func title(of markdown: String) -> String? {
        for line in markdown.split(separator: "\n", omittingEmptySubsequences: true) {
            let t = line.trimmingCharacters(in: .whitespaces)
            guard t.hasPrefix("#") else { continue }
            let words = t.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces)
            if !words.isEmpty { return words }
        }
        return nil
    }

    /// Numbered items: a plan's steps.
    nonisolated static func steps(in markdown: String) -> Int {
        DocBlocks.parse(markdown).filter { if case .item(let n) = $0.kind { return n != nil } else { return false } }.count
    }

    nonisolated static func lineCount(_ text: String) -> Int {
        text.split(separator: "\n", omittingEmptySubsequences: false).count - (text.hasSuffix("\n") ? 1 : 0)
    }

    /// Every doc of the session: the plan waiting on you first, then the
    /// newest written first. `pendingPlan`: the plan `ExitPlanMode` holds.
    nonisolated static func collect(_ messages: [AgentMessage], root: URL, pendingPlan: String?,
                                    home: String = NSHomeDirectory()) -> [SessionDoc] {
        let rootPath = root.standardizedFileURL.path
        let plans = home + "/.claude/plans/"
        var docs: [String: SessionDoc] = [:]
        var touched: [String: Int] = [:]
        var lastPlan: String?
        var turn = 0

        func add(_ key: String, make: () -> SessionDoc, text: String?, record: ToolRecord, at index: Int) {
            var doc = docs[key] ?? make()
            // The same text again (a plan asked again unchanged) is no new version.
            if let text, doc.latest?.text == text { touched[key] = index; docs[key] = doc; return }
            let counts = Diff.counts(record.diff)
            doc.versions.append(.init(number: doc.versions.count + 1, turn: max(turn, 1), text: text,
                                      added: counts.added, removed: counts.removed))
            docs[key] = doc
            touched[key] = index
        }

        for (index, m) in messages.enumerated() {
            if m.role == .user { turn += 1; continue }
            guard let t = m.tool else { continue }
            // A doc's edit whose text wasn't carried (a session saved before writes
            // were kept, Codex's file changes): a version read from disk when shown.
            guard let write = t.write ?? (t.kind == .edit && isDoc(t.detail) ? .whole("") : nil) else { continue }
            let carried = t.write != nil
            switch write {
            case .whole, .replace:
                let path = t.detail
                guard isDoc(path) else { continue }
                let previous = docs[path]?.latest?.text
                let rebuilt: String? = switch write {
                case .whole(let s): s
                case .replace(let old, let new, let all):
                    previous.flatMap { p in
                        guard !old.isEmpty, p.contains(old) else { return nil }
                        return all ? p.replacingOccurrences(of: old, with: new) : p.replacingFirst(old, with: new)
                    }
                default: nil
                }
                let text = carried ? rebuilt : nil
                let isEdit = if case .replace = write { true } else { !carried && t.label.hasPrefix("Edit") }
                add(path, make: {
                    let kind: SessionDoc.Kind = path.hasPrefix(plans) ? .plan : isEdit ? .edited : .notes
                    let inside = path.hasPrefix(rootPath + "/")
                    return SessionDoc(path: path, kind: kind, versions: [], folder: folder(of: path, root: rootPath, home: home),
                                      inProject: inside)
                }, text: text, record: t, at: index)
                if path.hasPrefix(plans) { lastPlan = path }
            case .plan(let text):
                // The plan file it names, else the newest plan file, else a plan with no file.
                let key = !t.detail.isEmpty ? t.detail : lastPlan ?? "doc:plan"
                add(key, make: {
                    key == "doc:plan"
                        ? SessionDoc(path: "", kind: .plan, versions: [], folder: "plan mode", inProject: false)
                        : SessionDoc(path: key, kind: .plan, versions: [], folder: folder(of: key, root: rootPath, home: home), inProject: false)
                }, text: text, record: t, at: index)
                lastPlan = key
            case .tasks(let list):
                add("doc:tasks", make: {
                    SessionDoc(path: "", kind: .tasks, versions: [], folder: "session task list", inProject: false)
                }, text: list, record: t, at: index)
            }
        }

        if let pendingPlan {
            if let key = lastPlan ?? docs.first(where: { $0.value.kind == .plan && $0.value.latest?.text == pendingPlan })?.key {
                docs[key]?.waiting = true
            } else {
                var doc = SessionDoc(path: "", kind: .plan, versions: [], folder: "plan mode", inProject: false)
                doc.versions = [.init(number: 1, turn: max(turn, 1), text: pendingPlan, added: lineCount(pendingPlan), removed: 0)]
                doc.waiting = true
                docs["doc:plan"] = doc
                touched["doc:plan"] = messages.count
            }
        }
        return docs.sorted { a, b in
            if a.value.waiting != b.value.waiting { return a.value.waiting }
            return (touched[a.key] ?? 0) > (touched[b.key] ?? 0)
        }.map(\.value)
    }

    /// Where it lives, as its row says: inside the folder, relative; else from ~.
    nonisolated static func folder(of path: String, root: String, home: String) -> String {
        let dir = (path as NSString).deletingLastPathComponent
        if dir == root { return "./" }
        if dir.hasPrefix(root + "/") { return String(dir.dropFirst(root.count + 1)) + "/" }
        if dir == home { return "~/" }
        if dir.hasPrefix(home + "/") { return "~/" + dir.dropFirst(home.count + 1) + "/" }
        return dir + "/"
    }
}

extension String {
    /// The first `target` replaced, as an Edit without replace_all does.
    nonisolated func replacingFirst(_ target: String, with replacement: String) -> String {
        guard let r = range(of: target) else { return self }
        return replacingCharacters(in: r, with: replacement)
    }
}

/// The Docs tab's words, as the session study writes them.
enum DocWords {
    /// A row's last line: what the doc is up to.
    nonisolated static func subline(_ doc: SessionDoc) -> String {
        guard let v = doc.latest else { return "" }
        switch doc.kind {
        case .tasks:
            let t = doc.tasksDone
            return "\(t.done) of \(t.of) done · updates live"
        case _ where doc.waiting:
            return v.number > 1 ? "v\(v.number) · rewritten in turn \(v.turn) after your review · approve or comment"
                                : "v1 · turn \(v.turn) · approve or comment"
        case .edited:
            return "Turn \(v.turn) · +\(v.added) −\(v.removed)" + (doc.inProject ? " · also in Changes" : "")
        case .plan, .notes:
            let lines = v.text.map { " · \(SessionDocs.lineCount($0)) lines" } ?? ""
            return "Turn \(v.turn)\(lines)" + (doc.versions.count > 1 ? " · v\(v.number)" : "")
        }
    }

    /// Where it lives, under its name.
    nonisolated static func place(_ doc: SessionDoc) -> String {
        doc.inProject ? "\(doc.folder) · in the folder" : doc.folder
    }

    /// The reader's subline: "v1 · turn 1 · outside the folder".
    nonisolated static func header(_ doc: SessionDoc, version: Int) -> String {
        let turn = doc.versions.first { $0.number == version }?.turn ?? doc.latest?.turn ?? 1
        let where_ = doc.path.isEmpty ? doc.folder : doc.inProject ? "in the folder" : "outside the folder"
        return "v\(version) · turn \(turn) · \(where_)"
    }

    /// A version's line in the versions card.
    nonisolated static func versionLine(texts: [String], version: Int, turn: Int) -> String {
        guard version > 1, texts.indices.contains(version - 1) else { return "turn \(turn) · first draft" }
        let changes = DocBlocks.compare(old: texts[version - 2], new: texts[version - 1])
        let steps = changes.filter { c in
            guard c.isChanged, case .item(let n) = c.block.kind else { return false }
            return n != nil
        }.count
        let blocks = changes.filter(\.isChanged).count + DocBlocks.removed(old: texts[version - 2], new: texts[version - 1]).count
        if steps > 0 { return "turn \(turn) · \(steps) step\(steps == 1 ? "" : "s") changed" }
        return "turn \(turn) · \(blocks) block\(blocks == 1 ? "" : "s") changed"
    }

    /// A sent comment's line, from its state.
    nonisolated static func state(_ state: DocBlocks.CommentState) -> String {
        switch state {
        case .open: "Sent in your review"
        case .addressed(let v): "Addressed in v\(v)"
        case .outdated: "Outdated"
        }
    }
}
