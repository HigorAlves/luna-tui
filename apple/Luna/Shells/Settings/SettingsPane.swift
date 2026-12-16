import SwiftUI
import LunaDesign

/// One page of the settings window, listed in the sidebar.
enum SettingsPane: String, CaseIterable, Identifiable, Hashable {
    case general, buddy, writing, focus, snapping
    case mod, agents, sessions, mcp, assistant, usage
    case island, vercel, machine, teams
    case machineGitHub = "machine.github", machineJira = "machine.jira", machineSlack = "machine.slack"
    case projects = "machine.projects", machineTickets = "machine.tickets", machineInbox = "machine.inbox", budgets = "machine.budgets"
    case storage = "machine.storage"
    case about, labs

    var id: String { rawValue }

    /// Sidebar sections, in display order. The first has no heading.
    enum Group: String, CaseIterable {
        case app, claudeCode, integrations, machine, chat, system

        var title: String? {
            switch self {
            case .app:          nil
            case .claudeCode:   "AI Tools"
            case .integrations: "Integrations"
            case .machine:      "Harness"
            case .chat:         "Chat"
            case .system:       "System"
            }
        }

        var panes: [SettingsPane] {
            switch self {
            case .app:          [.general, .buddy, .writing, .focus, .snapping]
            case .claudeCode:   [.mod, .agents, .sessions, .mcp, .assistant, .usage]
            case .integrations: [.island, .vercel, .machine, .machineGitHub, .machineJira]
            case .machine:      [.projects, .machineTickets, .machineInbox, .budgets, .storage]
            case .chat:         [.teams, .machineSlack]
            case .system:       [.about, .labs]
            }
        }

        /// The sidebar's rows: Labs only once ten taps on About's logo
        /// unlocked it, a flagged pane only while its flag is on, the Machine group's while a machine is set up.
        func visiblePanes(labsUnlocked: Bool, isOn: (FeatureFlag) -> Bool, machine: MachineGroupState = .hidden) -> [SettingsPane] {
            panes.filter { $0.isShown(labsUnlocked: labsUnlocked, isOn: isOn, machine: machine) }
        }
    }

    /// The Labs flag that shows this pane; nil for a pane always shown.
    var flag: FeatureFlag? {
        switch self {
        case .teams: .integrationsTeams
        case .vercel: .integrationsVercel
        case .mcp:    .sessionsPro
        default:     nil
        }
    }

    /// The panes that are the Harness's: its group, GitHub, Jira and Slack. Settings → Harness itself is not one.
    var needsHarness: Bool { Group.machine.panes.contains(self) || [.machineGitHub, .machineJira, .machineSlack].contains(self) }

    /// Whether the sidebar lists it and a request may open it.
    func isShown(labsUnlocked: Bool, isOn: (FeatureFlag) -> Bool, machine: MachineGroupState = .hidden) -> Bool {
        if self == .labs { return labsUnlocked }
        #if APPSTORE
        // The sandbox can't run the CLIs it would change.
        if self == .mcp { return false }
        #endif
        // No flag: shown while the Harness is connected (or on its first connect); else only Settings → Harness shows.
        if needsHarness { return machine.isShown }
        return flag.map(isOn) ?? true
    }

    /// Where a link to this pane opens: a Harness pane's link with no connected Harness goes to Integrations → Harness,
    /// where it is set up and tested.
    func routed(machine: MachineGroupState) -> SettingsPane {
        needsHarness && !machine.isShown ? .machine : self
    }

    var title: String {
        switch self {
        case .general:   "General"
        case .buddy: "Buddy"
        case .writing:   "Writing"
        case .focus:     "Focus Timer"
        case .snapping:  "Snapping"
        case .mod:       "Mod"
        case .agents:    "Agents"
        case .sessions:  "Sessions"
        case .mcp:       "MCP servers"
        case .assistant: "Assistant"
        case .usage:     "Usage"
        case .island:    "Island"
        case .vercel:    "Vercel"
        case .machine:   "Harness"
        case .machineGitHub: "GitHub"
        case .machineJira: "Jira"
        case .machineSlack: "Slack"
        case .projects: "Projects"
        case .machineTickets: "Tickets & Planner"
        case .machineInbox: "Inbox"
        case .budgets: "Budgets"
        case .storage: "Storage"
        case .teams:     "Microsoft Teams"
        case .about:     "About"
        case .labs:      "Labs"
        }
    }

    var symbol: String {
        switch self {
        case .general:   "gearshape.fill"
        case .buddy: "face.smiling.inverse"
        case .writing:   "pencil.and.scribble"
        case .focus:     "timer"
        case .snapping:  "rectangle.split.2x2.fill"
        case .mod:       "puzzlepiece.extension.fill"
        case .agents:    "cpu"
        case .sessions:  "sparkles.rectangle.stack"
        case .mcp:       "point.3.connected.trianglepath.dotted"
        case .assistant: "sparkles"
        case .usage:     "chart.bar.fill"
        case .island:    "capsule.fill"
        case .vercel:    "triangle.fill"
        case .machine:   "server.rack"
        case .machineGitHub: "chevron.left.forwardslash.chevron.right"
        case .machineJira: "diamond.fill"
        case .machineSlack: "number"
        case .projects: "folder.fill"
        case .machineTickets: "calendar"
        case .machineInbox: "tray.full.fill"
        case .budgets: "dollarsign.circle.fill"
        case .storage: "internaldrive.fill"
        case .teams:     "person.2.fill"
        case .about:     "info"
        case .labs:      "flask.fill"
        }
    }

    /// Fill of the sidebar icon tile. Integrations use their official colour,
    /// and draw their own mark on it (`BrandTile`) instead of `symbol`.
    var tint: Color {
        switch self {
        case .general:   Color(hex: "#8E8E93")
        case .buddy: Color(hex: "#8B6CF6")
        case .writing:   Color(hex: "#2E9E6B")
        case .focus:     Color(hex: "#F2552C")
        case .snapping:  Color(hex: "#3B82F6")
        case .mod:       Color(hex: "#C96442")
        case .agents:    Color(hex: "#2F7FD0")
        case .sessions:  Color(hex: "#7A4FC4")
        case .mcp:       Color(hex: "#3E8E7E")
        case .assistant: Color(hex: "#2F9E8F")
        case .usage:     Color(hex: "#8E6CEF")
        case .island:    Color(hex: "#FF4F7B")
        case .vercel:
            Color(hex: integration!.brandColorHex)
        case .machine:   Color(hex: "#33333B")
        case .machineGitHub: Color(hex: Integration.github.brandColorHex)
        case .machineJira: Color(hex: Self.jiraColorHex)
        case .machineSlack: Color(hex: Self.slackColorHex)
        case .projects:  Color(hex: "#3B82F6")
        case .machineTickets: Color(hex: "#E0803A")
        case .machineInbox: Color(hex: "#2F7FD0")
        case .budgets:   Color(hex: "#2F9E6B")
        case .storage:   Color(hex: "#5E6AD2")
        case .teams:     Color(hex: Self.teamsColorHex)
        case .about:     Color(hex: "#6B6460")
        case .labs:      Color(hex: "#2F9E6B")
        }
    }

    /// Jira's blue, from thesvg.org: the tile behind its mark. Jira is not an
    /// `Integration` (no island pill; a site, an email and a token), so its
    /// brand is kept here.
    static let jiraColorHex = "#0052CC"

    /// Slack's aubergine, from thesvg.org's registry: the tile behind its mark.
    static let slackColorHex = "#4A154B"

    /// Teams' indigo, the study's tile (`TeamsSettings.dc.html`): behind its mark.
    static let teamsColorHex = "#4B53BC"

    /// The mark drawn on the sidebar's tile, and its brand colour: an
    /// integration's, or Jira's.
    var brand: (glyph: String, colorHex: String)? {
        if let integration { return (integration.glyphAsset, integration.brandColorHex) }
        switch self {
        case .machineJira:  return ("Glyph-jira", Self.jiraColorHex)
        case .machineSlack: return ("Glyph-slack", Self.slackColorHex)
        case .machineGitHub: return (Integration.github.glyphAsset, Integration.github.brandColorHex)
        case .teams: return ("Glyph-teams", Self.teamsColorHex)
        default:     return nil
        }
    }

    /// The pane that sets `integration` up; the raw values are the same.
    init(integration: Integration) {
        self = SettingsPane(rawValue: integration.rawValue)!
    }

    /// The integration this pane sets up, if it is one.
    var integration: Integration? { Integration(rawValue: rawValue) }

    /// The island pill this pane configures, if it is an integration.
    var integrationId: String? {
        switch self {
        case .vercel: "integration_vercel"
        default:      nil
        }
    }
}
