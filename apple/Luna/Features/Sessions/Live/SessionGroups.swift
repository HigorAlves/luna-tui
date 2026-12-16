import Foundation
import BuddyEngine

/// The sidebar's rows: sessions Luna runs and the terminal sessions the mod
/// reports, under the folder they work in, newest folder first.
struct SessionGroups {
    struct Row: Identifiable, Equatable {
        enum Source: Equatable { case own(UUID), terminal(String) }
        let id: String
        let source: Source
        let kind: AgentKind
        let title: String
        /// "Claude Code · Working · 2 m"
        let subline: String
        let hex: String
        let unread: Bool
        let lastActivity: Date
        /// The names it had this past week: Search still finds it by them.
        var aliases: [String] = []
        /// Its pull request's number and checks, the row's chip (Labs: Session tools).
        var pullRequest: Int? = nil
        var checks: GitHubPullRequest.Checks? = nil
        /// A coordinator's thread, drawn under it (Labs: Session tools).
        var nested = false
        var isLunaRun: Bool { if case .own = source { return true } else { return false } }
    }
    struct Group: Identifiable, Equatable {
        let id: String
        let title: String
        var branch: String? = nil
        var rows: [Row]
        var newest: Date { rows.map(\.lastActivity).max() ?? .distantPast }
    }

    /// `names`: the terminal sessions' names from their transcripts, by session id.
    /// `pullRequest`: a session's pull request, number and checks (the poll's, else the one linked).
    /// `nest` (Labs: Session tools): a coordinator's threads under it, in its folder, whatever worktree they're in.
    static func make(own: [AgentSession], terminal: [AgentTask], names: [String: SessionName.Names] = [:], now: Date = Date(),
                     nest: Bool = false, branch: (String) -> String? = { _ in nil },
                     pullRequest: (AgentSession) -> (number: Int, checks: GitHubPullRequest.Checks?)? = { _ in nil }) -> [Group] {
        var byFolder: [String: Group] = [:]
        func add(_ row: Row, folder: String, title: String) {
            byFolder[folder, default: Group(id: folder, title: title, branch: branch(folder), rows: [])].rows.append(row)
        }
        func ago(_ d: Date) -> String {
            let m = Int(now.timeIntervalSince(d) / 60)
            return m < 1 ? "now" : m < 60 ? "\(m) m" : "\(m / 60) h"
        }
        let leads = Set(own.filter(\.leads).map(\.id))
        let threadsOf = Dictionary(grouping: own.filter { $0.coordinator.map(leads.contains) ?? false }) { $0.coordinator! }
        for s in own where !(nest && s.coordinator.map(leads.contains) == true) {
            let pr = pullRequest(s)
            let lead = nest && s.leads ? "Coordinator · \(threadsOf[s.id]?.count ?? 0) thread\(threadsOf[s.id]?.count == 1 ? "" : "s")" : s.kind.displayName
            add(Row(id: s.id.uuidString, source: .own(s.id), kind: s.kind, title: s.title,
                    subline: "\(lead) · \(s.statusLabel) · \(ago(s.lastActivity))", hex: s.status.hex,
                    unread: s.unread, lastActivity: s.lastActivity, aliases: SessionName.aliases(s.previousTitles, now: now),
                    pullRequest: pr?.number, checks: pr?.checks),
                folder: s.cwd.path, title: s.cwd.lastPathComponent)
        }
        // A headless session loads the mod too, so the notch reports it back: once is enough.
        let mine = Set(own.compactMap(\.agentSessionId).map(HookServer.taskId(forSession:)))
        for t in terminal where !mine.contains(t.id) {
            let folder = t.sessionCwd ?? t.name
            let name = names[String(t.id.dropFirst("claude_".count))].flatMap { $0.custom ?? $0.ai }
            add(Row(id: t.id, source: .terminal(t.id), kind: .claudeCode, title: name ?? t.steps.last ?? "Claude Code in the terminal",
                    subline: "Terminal · \(t.state.rawValue.capitalized) · \(ago(t.lastActivity))", hex: t.state.hex,
                    unread: false, lastActivity: t.lastActivity),
                folder: folder, title: t.sessionCwd.map { URL(fileURLWithPath: $0).lastPathComponent } ?? t.name)
        }
        return byFolder.values
            .map { g in
                var g = g
                g.rows.sort { ($0.isLunaRun ? 0 : 1, $1.lastActivity) < ($1.isLunaRun ? 0 : 1, $0.lastActivity) }
                guard nest else { return g }
                // Each coordinator's threads right under it, in the order they started.
                g.rows = g.rows.flatMap { row -> [Row] in
                    guard case .own(let id) = row.source, let threads = threadsOf[id] else { return [row] }
                    return [row] + threads.map { t in
                        Row(id: t.id.uuidString, source: .own(t.id), kind: t.kind, title: t.title,
                            subline: "\(t.kind.displayName) · \(t.statusLabel) · \(ago(t.lastActivity))", hex: t.status.hex,
                            unread: t.unread, lastActivity: t.lastActivity, nested: true)
                    }
                }
                return g
            }
            .sorted { $0.newest > $1.newest }
    }
}
