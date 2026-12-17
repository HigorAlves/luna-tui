import Foundation

/// The inspector's decisions, kept apart from its views so they can be
/// tested: what Changes lists, how a diff is numbered and folded, what Shell
/// says of each command, and the Session's meters.

/// Which changes Changes shows: the whole session's, or the last turn's.
enum ChangeScope: Hashable, CaseIterable {
    case session, lastTurn
    var label: String { self == .session ? "Session" : "Last turn" }

    /// The edits in scope, in the order they happened.
    nonisolated func tools(_ messages: [AgentMessage]) -> [ToolRecord] {
        switch self {
        case .session: messages.compactMap(\.tool)
        case .lastTurn: Turn.split(messages).last?.tools ?? []
        }
    }
}

/// Changes as a tree: the files under the folders that hold them, each with
/// whether it was written new or modified.
enum ChangeTree {
    enum Status: String, Equatable { case added = "A", modified = "M" }

    struct File: Identifiable, Equatable {
        let path: String
        let status: Status
        let added: Int, removed: Int
        var id: String { path }
        var name: String { (path as NSString).lastPathComponent }
    }

    struct Folder: Identifiable, Equatable {
        /// Relative to the session's folder; "" for files at its root.
        let path: String
        let files: [File]
        var id: String { path }
    }

    /// A file's first edit decides its letter: a Write whose diff only adds
    /// is a new file; anything else changed one that was there.
    nonisolated static func folders(_ tools: [ToolRecord], root: URL) -> [Folder] {
        let rootPath = root.standardizedFileURL.path
        var first: [String: ToolRecord] = [:]
        for t in tools where t.kind == .edit && first[t.detail] == nil { first[t.detail] = t }
        var byFolder: [String: [File]] = [:], order: [String] = []
        for f in ChangedFiles.collect(tools) {
            let edit = first[f.path]
            let isNew = edit.map { $0.label.hasPrefix("Write") && $0.diff.allSatisfy { $0.mark == .added } } ?? false
            let folder = relative((f.path as NSString).deletingLastPathComponent, to: rootPath)
            if byFolder[folder] == nil { order.append(folder) }
            byFolder[folder, default: []].append(File(path: f.path, status: isNew ? .added : .modified, added: f.added, removed: f.removed))
        }
        return order.map { Folder(path: $0, files: byFolder[$0] ?? []) }
    }

    /// The file a step up (-1) or down (+1) the list from `path`; nil at
    /// either end, or the first file when none is picked.
    nonisolated static func neighbour(of path: String?, in files: [File], step: Int) -> String? {
        guard let path, let i = files.firstIndex(where: { $0.path == path }) else { return files.first?.path }
        let j = i + step
        return files.indices.contains(j) ? files[j].path : nil
    }

    /// `path` under `root`, or the whole path when it is elsewhere.
    nonisolated static func relative(_ path: String, to root: String) -> String {
        if path == root { return "" }
        let prefix = root.hasSuffix("/") ? root : root + "/"
        return path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : path
    }
}

/// The summary's bar: how much of the change is added, the rest removed.
enum ChangeSummary {
    /// The added share, 0…1; 0 when nothing changed.
    nonisolated static func addedShare(added: Int, removed: Int) -> Double {
        let total = added + removed
        return total > 0 ? Double(added) / Double(total) : 0
    }
}

/// Where a file's change came from: how many edits, in which turns.
enum FileHistory {
    /// The turns (counted from 1, as the thread shows them) whose edits touched `path`.
    nonisolated static func turns(editing path: String, in messages: [AgentMessage]) -> [Int] {
        Turn.split(messages).enumerated().compactMap { i, turn in
            turn.tools.contains { $0.kind == .edit && $0.detail == path } ? i + 1 : nil
        }
    }

    /// "From 2 edits in turns 1 and 3", "From 1 edit in turn 2", "From 3 edits".
    nonisolated static func line(edits: Int, turns: [Int]) -> String {
        let head = "From \(edits) edit\(edits == 1 ? "" : "s")"
        guard !turns.isEmpty else { return head }
        let names = turns.map(String.init)
        let list = names.count == 1 ? names[0] : names.dropLast().joined(separator: ", ") + " and " + names.last!
        return head + " in turn\(turns.count == 1 ? "" : "s") " + list
    }
}

/// A diff with its line numbers, read off each hunk header
/// ("@@ -411,7 +411,9 @@"), and long unchanged runs folded.
enum NumberedDiff {
    enum Row: Equatable {
        /// `index` is the line's place in the diff, for a comment on it.
        case line(DiffLine, old: Int?, new: Int?, index: Int)
        /// Unchanged lines left out: how many, and where in `lines` they start.
        case fold(count: Int, from: Int)
    }

    /// Each line with its old and new numbers. A diff with no hunk header
    /// (Claude's Edit sends the snippet alone) has no numbers to give.
    nonisolated static func numbered(_ lines: [DiffLine]) -> [(DiffLine, old: Int?, new: Int?)] {
        var old: Int?, new: Int?
        return lines.map { line in
            switch line.mark {
            case .hunk:
                (old, new) = hunkStarts(line.text)
                return (line, nil, nil)
            case .same:
                defer { old = old.map { $0 + 1 }; new = new.map { $0 + 1 } }
                return (line, old, new)
            case .removed:
                defer { old = old.map { $0 + 1 } }
                return (line, old, nil)
            case .added:
                defer { new = new.map { $0 + 1 } }
                return (line, nil, new)
            }
        }
    }

    /// Where "@@ -411,7 +411,9 @@" starts each side.
    nonisolated static func hunkStarts(_ header: String) -> (old: Int?, new: Int?) {
        func start(after sign: Character) -> Int? {
            guard let i = header.firstIndex(of: sign) else { return nil }
            return Int(header[header.index(after: i)...].prefix { $0.isNumber })
        }
        return (start(after: "-"), start(after: "+"))
    }

    /// The rows to draw: a run of more than `keep * 2 + 1` unchanged lines
    /// keeps `keep` at each end around a fold, unless it is opened.
    nonisolated static func rows(_ lines: [DiffLine], keep: Int = 3, opened: Set<Int> = []) -> [Row] {
        let numbered = numbered(lines)
        var rows: [Row] = [], i = 0
        while i < numbered.count {
            guard numbered[i].0.mark == .same else {
                rows.append(.line(numbered[i].0, old: numbered[i].old, new: numbered[i].new, index: i)); i += 1; continue
            }
            var end = i
            while end < numbered.count, numbered[end].0.mark == .same { end += 1 }
            let run = end - i
            let leading = i == 0 ? 0 : keep, trailing = end == numbered.count ? 0 : keep
            if run > leading + trailing + 1, !opened.contains(i + leading) {
                for k in i..<(i + leading) { rows.append(.line(numbered[k].0, old: numbered[k].old, new: numbered[k].new, index: k)) }
                rows.append(.fold(count: run - leading - trailing, from: i + leading))
                for k in (end - trailing)..<end { rows.append(.line(numbered[k].0, old: numbered[k].old, new: numbered[k].new, index: k)) }
            } else {
                for k in i..<end { rows.append(.line(numbered[k].0, old: numbered[k].old, new: numbered[k].new, index: k)) }
            }
            i = end
        }
        return rows
    }
}

/// Every command the session ran: its exit, how long, and the end of what it printed.
enum ShellLog {
    struct Row: Identifiable, Equatable {
        let id: String, command: String, ok: Bool, lines: Int, output: String
        var exitCode: Int? = nil
        var duration: TimeInterval? = nil
        var running = false
        var startedAt: Date? = nil

        /// The last lines it printed, for the row's foot.
        var tail: [String] {
            Array(output.split(whereSeparator: \.isNewline).suffix(ShellLog.tailLines).map(String.init))
        }

        /// Its last `count` lines.
        func tail(_ count: Int) -> [String] {
            Array(output.split(whereSeparator: \.isNewline).suffix(count).map(String.init))
        }

        /// "exit 0 · 0.2 s · 3 lines", or "Running · 24 s" while it runs,
        /// counted from when it started at the moment it is drawn.
        func meta(now: Date = Date()) -> String {
            if running {
                guard let startedAt else { return "Running" }
                return "Running · " + ShellLog.duration(max(0, now.timeIntervalSince(startedAt)))
            }
            var parts = [status ?? "failed"]
            if let duration { parts.append(ShellLog.duration(duration)) }
            parts.append(lines == 0 ? "no output" : "\(lines) line\(lines == 1 ? "" : "s")")
            return parts.joined(separator: " · ")
        }

        /// "exit 65", "exit 0" or nothing while it runs.
        var status: String? {
            if running { return nil }
            if let exitCode { return "exit \(exitCode)" }
            return ok ? "exit 0" : "failed"
        }
    }

    static let tailLines = 3

    nonisolated static func rows(from tools: [ToolRecord]) -> [Row] {
        tools.filter { $0.kind == .command }.map { t in
            let out = t.output ?? ""
            return Row(id: t.id, command: t.detail, ok: !t.isError, lines: out.split(whereSeparator: \.isNewline).count,
                       output: out, exitCode: t.exitCode, duration: t.duration, running: !t.finished, startedAt: t.startedAt)
        }
    }

    /// The list's filter: every command, or the failed ones.
    enum Filter: Hashable, CaseIterable {
        case all, failed
        nonisolated func apply(_ rows: [Row]) -> [Row] { self == .all ? rows : rows.filter { !$0.ok && !$0.running } }
    }

    /// The time every finished command took, summed.
    nonisolated static func total(_ rows: [Row]) -> TimeInterval {
        rows.compactMap(\.duration).reduce(0, +)
    }

    /// "0.2 s", "6.4 s", "24 s", "1 m 12 s".
    nonisolated static func duration(_ d: TimeInterval) -> String {
        if d < 10 { return String(format: "%.1f s", d) }
        if d < 60 { return "\(Int(d.rounded())) s" }
        let s = Int(d.rounded())
        return "\(s / 60) m \(s % 60) s"
    }

    /// A line of output worth reading in red: an error, a failure.
    nonisolated static func alarming(_ line: String) -> Bool {
        let l = line.lowercased()
        return ["error", "failed", "failure", "fatal", "expectation", "panic", "exception"].contains { l.contains($0) }
    }

    /// What "Ask to fix" puts in the composer; it goes when the user sends it.
    nonisolated static func fixJob(_ row: Row) -> String {
        let exit = row.exitCode.map { " (exit \($0))" } ?? ""
        let tail = row.tail(20).joined(separator: "\n")
        return "The command `\(row.command)` failed\(exit). Its output ends:\n```\n\(tail)\n```\nFind the cause and fix it."
    }

    /// The tab's count, and how many failed.
    nonisolated static func counts(_ rows: [Row]) -> (all: Int, failed: Int) {
        (rows.count, rows.filter { !$0.ok }.count)
    }
}

/// The Session tab's meters: one bar each for the context and every plan
/// limit, with what it says beside it.
enum SessionMeters {
    struct Meter: Identifiable, Equatable {
        let id: String
        let label: String
        let fraction: Double
        let detail: String
        /// "resets 16:40", for a limit that says when.
        var resets: String? = nil
        var percent: Int { Int((fraction * 100).rounded()) }
        /// Past 80 %: drawn in the approval colour.
        var warn: Bool { fraction >= 0.8 }
    }

    nonisolated static func meters(contextUsed: Int?, contextWindow: Int?, limits: [RateLimitWindow], now: Date = Date()) -> [Meter] {
        var out: [Meter] = []
        if let used = contextUsed, let window = contextWindow, window > 0 {
            out.append(Meter(id: "context", label: "Context", fraction: min(1, Double(used) / Double(window)),
                             detail: "\(short(used)) of \(short(window))"))
        }
        for w in limits {
            out.append(Meter(id: w.kind, label: w.label, fraction: min(1, Double(w.percentUsed) / 100),
                             detail: "\(w.percentUsed)%" + (w.resetsAt.map { " · resets \(resets($0, now: now))" } ?? ""),
                             resets: w.resetsAt.map { "resets \(resets($0, now: now))" }))
        }
        return out
    }

    nonisolated static func short(_ n: Int) -> String {
        n >= 1_000_000 ? "\(n / 1_000_000)M" : n >= 1_000 ? "\(n / 1_000)K" : "\(n)"
    }

    /// "18:35" today, "Mon" within the week, a date after.
    nonisolated static func resets(_ date: Date, now: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDate(date, inSameDayAs: now) { return date.formatted(date: .omitted, time: .shortened) }
        if date.timeIntervalSince(now) < 6 * 86_400 { return date.formatted(.dateTime.weekday(.abbreviated)) }
        return date.formatted(.dateTime.day().month(.abbreviated))
    }
}

/// The inspector's tabs, with their counts. PR is there only while the
/// session's pull request is open (`shown(pullRequest:)`).
enum InspectorTab: Int, CaseIterable {
    case changes, docs, pull, shell, processes, session

    /// Processes only while the agent left something running or that ran (Labs: Session tools).
    nonisolated static func shown(pullRequest: SessionPullRequest?, processes: Int = 0) -> [InspectorTab] {
        allCases.filter { ($0 != .pull || pullRequest?.isOpen == true) && ($0 != .processes || processes > 0) }
    }

    /// The tab's name; its count is drawn apart, as a pill.
    /// `ownPullRequest`: the session opened or linked it; else it is only
    /// the pull request of the branch its folder is on, and says so.
    nonisolated func title(pullRequest: Int? = nil, ownPullRequest: Bool = true) -> String {
        switch self {
        case .changes: "Changes"
        case .docs: "Docs"
        case .pull: (ownPullRequest ? "PR" : "Branch PR") + (pullRequest.map { " #\($0)" } ?? "")
        case .shell: "Shell"
        case .processes: "Processes"
        case .session: "Session"
        }
    }

    /// The pill beside the name: files changed, commands run; none when zero.
    nonisolated func count(changes: Int, commands: Int, docs: Int = 0, running: Int = 0) -> Int? {
        switch self {
        case .changes: changes > 0 ? changes : nil
        case .docs: docs > 0 ? docs : nil
        case .shell: commands > 0 ? commands : nil
        case .processes: running > 0 ? running : nil
        case .pull, .session: nil
        }
    }

    nonisolated func label(changes: Int, commands: Int, pullRequest: Int? = nil) -> String {
        switch self {
        case .pull: pullRequest.map { "PR #\($0)" } ?? "PR"
        case .changes: changes > 0 ? "Changes \(changes)" : "Changes"
        case .docs: "Docs"
        case .shell: commands > 0 ? "Shell \(commands)" : "Shell"
        case .processes: "Processes"
        case .session: "Session"
        }
    }
}
