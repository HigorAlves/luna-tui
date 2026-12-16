import Foundation

/// Something the agent left running in the background (docs/notch/SESSION-ROADMAP.md
/// §2.7): a shell, a dev server, a watcher. Claude Code reports them as
/// background tasks (`task_started` with `is_backgrounded` and no subagent
/// type, `task_notification` as it ends) and stops one on `stop_task`;
/// Codex's app-server has none (its commands end with their turn) and Apple's
/// runner starts no process, so their sessions list none.
struct SessionProcess: Codable, Equatable, Sendable, Identifiable {
    enum Status: String, Codable, Sendable { case running, completed, failed, stopped }
    /// Claude's task id: what `stop_task` names.
    let id: String
    var title: String
    var status: Status
    var startedAt: Date
    var endedAt: Date? = nil

    /// "localhost:3000" when its words name a port.
    var port: Int? { SessionProcess.port(in: title) }

    nonisolated static func port(in text: String) -> Int? {
        let patterns = [#/(?:localhost|127\.0\.0\.1|0\.0\.0\.0):(\d{2,5})/#, #/--port[ =](\d{2,5})/#, #/\bPORT=(\d{2,5})/#, #/-p (\d{2,5})\b/#]
        for p in patterns { if let m = text.firstMatch(of: p), let n = Int(m.output.1) { return n } }
        return nil
    }

    /// From Claude's `task_started` / `task_notification`: a backgrounded task that is no subagent.
    nonisolated static func from(claude frame: [String: Any], now: Date = Date()) -> (id: String, process: SessionProcess?, ended: Status?)? {
        guard let task = frame["task_id"] as? String else { return nil }
        switch frame["subtype"] as? String {
        case "task_started":
            guard frame["is_backgrounded"] as? Bool == true, frame["subagent_type"] == nil else { return nil }
            let title = (frame["description"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Background task"
            return (task, SessionProcess(id: task, title: title, status: .running, startedAt: now), nil)
        case "task_notification":
            let status: Status = switch frame["status"] as? String { case "completed": .completed; case "stopped": .stopped; default: .failed }
            return (task, nil, status)
        default:
            return nil
        }
    }
}
