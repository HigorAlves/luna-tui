import Foundation
import LunaCore
import BuddyEngine

@MainActor
extension AgentSessionStore {
    // MARK: - Autopilot (Labs: Session tools, `Autopilot`)

    func setAutopilot(_ settings: Autopilot.Settings, for id: UUID) {
        guard let i = index(id) else { return }
        sessions[i].autopilot = settings
        keep(id)
    }

    /// The session's autopilot as `HookServer` reads it, by the agent's own id:
    /// nil unless it is on, and the session tools with it.
    func pilot(forAgentSession agentId: String) -> Autopilot.Pilot? {
        guard flags.isOn(.sessionsPro),
              let s = sessions.first(where: { $0.agentSessionId == agentId }), s.autopilot.on else { return nil }
        let id = s.id
        return Autopilot.Pilot(settings: s.autopilot, cwd: s.cwd) { [weak self] verdict, tool, detail in
            self?.autopilotTold(verdict, tool: tool, detail: detail, in: id)
        }
    }

    /// Every answer counted on the session and drawn as a marker; an ask only counted.
    func autopilotTold(_ verdict: Autopilot.Verdict, tool: String, detail: String, in id: UUID) {
        guard let i = index(id) else { return }
        if tool == "Question", verdict == .allow { sessions[i].autopilotLog.answered += 1 } else { sessions[i].autopilotLog.note(verdict) }
        if verdict != .ask {
            let words = tool == "Question" ? "Autopilot answered \(String(detail.prefix(100)))" : Autopilot.marker(verdict, tool: tool, detail: detail)
            mark(.note(words), at: i)
        }
        keep(id)
    }
}
