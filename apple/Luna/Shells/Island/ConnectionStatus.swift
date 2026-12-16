import Foundation

/// One connection in Quick settings: whether it works, what it knows, and
/// where to go about it (docs/design/island/island-redesign.html, "Quick settings").
struct ConnectionStatus: Equatable {
    enum Action: Equatable { case settings(SettingsPane), tab(IslandTab), integration(Integration) }

    let name: String
    let ok: Bool
    let detail: String
    let action: Action

    /// Claude Code, Chat (the route a message would take now), Calendar,
    /// GitHub, then each integration Luna follows (true when its key is saved).
    static func all(sessions: Int, modInstalled: Bool, chat: AssistantRoute, calendar: CalendarAccessState,
                    githubLogin: String?, followed: [Integration: Bool]) -> [ConnectionStatus] {
        var out: [ConnectionStatus] = [
            ConnectionStatus(name: "Claude Code", ok: modInstalled,
                             detail: !modInstalled ? "mod not installed"
                                 : sessions == 0 ? "mod installed" : sessions == 1 ? "1 session" : "\(sessions) sessions",
                             action: .settings(.mod)),
        ]
        switch chat {
        case .engine(let engine, _): out.append(.init(name: "Chat", ok: true, detail: engine.displayName, action: .settings(.assistant)))
        case .unavailable(let reason): out.append(.init(name: "Chat", ok: false, detail: reason.short, action: .settings(.assistant)))
        }
        switch calendar {
        case .authorized: out.append(.init(name: "Calendar", ok: true, detail: "", action: .tab(.today)))
        case .notDetermined, .requesting: out.append(.init(name: "Calendar", ok: false, detail: "not allowed yet", action: .tab(.today)))
        case .denied: out.append(.init(name: "Calendar", ok: false, detail: "access off", action: .tab(.today)))
        case .restricted: out.append(.init(name: "Calendar", ok: false, detail: "restricted", action: .tab(.today)))
        }
        out.append(githubLogin.map { .init(name: "GitHub", ok: true, detail: "@\($0)", action: .tab(.inbox)) }
                   ?? .init(name: "GitHub", ok: false, detail: "not connected", action: .settings(.machine)))
        for i in Integration.allCases where i != .github {
            guard let configured = followed[i] else { continue }
            out.append(configured
                       ? .init(name: i.displayName, ok: true, detail: "", action: .integration(i))
                       : .init(name: i.displayName, ok: false, detail: "needs its key", action: .settings(SettingsPane(integration: i))))
        }
        return out
    }
}
