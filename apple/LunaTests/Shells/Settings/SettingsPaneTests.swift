import Testing
import LunaDesign
import AppKit
@testable import Luna
import LunaCore
@testable import BuddyEngine

struct SettingsPaneTests {
    @Test func everyPaneAppearsInExactlyOneSidebarGroup() {
        let listed = SettingsPane.Group.allCases.flatMap(\.panes)
        #expect(listed.count == SettingsPane.allCases.count)
        #expect(Set(listed) == Set(SettingsPane.allCases))
    }

    @Test func everyToggleableIntegrationHasAPane() {
        // GitHub's accounts are the machine's (Settings → Integrations → GitHub): the pill has no pane of its own.
        let ids = SettingsPane.allCases.compactMap(\.integrationId)
        #expect(Set(ids) == Set(AgentTask.toggleableIntegrationIds).subtracting([Integration.github.agentId]))
    }

    /// The study's Settings: chat tools are a section of their own, after Integrations and the Machine group.
    @Test func chatToolsSitInTheirOwnSectionAfterIntegrations() {
        let groups = SettingsPane.Group.allCases
        #expect(SettingsPane.Group.chat.title == "Chat")
        #expect(SettingsPane.Group.chat.panes == [.teams, .machineSlack])
        #expect(!SettingsPane.Group.integrations.panes.contains(.teams))
        #expect(groups.firstIndex(of: .chat) == groups.firstIndex(of: .machine).map { $0 + 1 })
    }

    /// Labs sits under System after About, and shows only once ten taps on About's logo unlocked it.
    @Test func labsShowsOnlyOnceUnlocked() {
        let everyFlag: (FeatureFlag) -> Bool = { _ in true }
        #expect(SettingsPane.Group.system.panes == [.about, .labs])
        #expect(SettingsPane.Group.system.visiblePanes(labsUnlocked: false, isOn: everyFlag) == [.about])
        #expect(SettingsPane.Group.system.visiblePanes(labsUnlocked: true, isOn: everyFlag) == [.about, .labs])
        #expect(SettingsPane.Group.app.visiblePanes(labsUnlocked: false, isOn: everyFlag) == SettingsPane.Group.app.panes)
        #expect(SettingsPane.labs.title == "Labs")
    }

    /// A flag off in Labs hides its pane; a section left with none hides its heading too.
    @Test func aFlagOffHidesItsPane() {
        let noFlag: (FeatureFlag) -> Bool = { _ in false }
        #expect(SettingsPane.teams.flag == .integrationsTeams)
        #expect(SettingsPane.vercel.flag == .integrationsVercel)
        #expect(SettingsPane.machine.flag == nil, "Integrations → Machine is always there")
        #expect(SettingsPane.Group.app.visiblePanes(labsUnlocked: true, isOn: noFlag) == [.general, .buddy, .writing, .focus, .snapping])
        // With no Harness connected only Settings → Harness is listed of its panes; connected, GitHub, Jira and Slack join it.
        #expect(SettingsPane.Group.integrations.visiblePanes(labsUnlocked: true, isOn: noFlag) == [.island, .machine])
        #expect(SettingsPane.Group.integrations.visiblePanes(labsUnlocked: true, isOn: noFlag, machine: .live) == [.island, .machine, .machineGitHub, .machineJira])
        #expect(SettingsPane.Group.chat.visiblePanes(labsUnlocked: true, isOn: noFlag).isEmpty)
        #expect(SettingsPane.Group.chat.visiblePanes(labsUnlocked: true, isOn: noFlag, machine: .live) == [.machineSlack])
        #expect(SettingsPane.Group.chat.visiblePanes(labsUnlocked: true, isOn: { $0 == .integrationsTeams }, machine: .live) == [.teams, .machineSlack])
        #expect(SettingsPane.machine.isShown(labsUnlocked: true, isOn: noFlag), "the machine's address is where it is connected")
        #expect(SettingsPane.labs.isShown(labsUnlocked: false, isOn: { _ in true }) == false)
    }

    @Test func generalIsTheFirstPane() {
        #expect(SettingsPane.Group.allCases.first?.panes.first == .general)
    }

    /// Sound and the island's shortcut are sections of General, not panes of their own.
    @Test func generalHoldsSoundAndTheShortcut() {
        #expect(SettingsPane.Group.app.panes == [.general, .buddy, .writing, .focus, .snapping])
        #expect(SettingsPane(rawValue: "sound") == nil)
        #expect(SettingsPane(rawValue: "shortcut") == nil)
    }

    /// Anthropic became Assistant: the chat's engines, Claude's key among them.
    @Test func theChatsEnginesHaveAPane() {
        #expect(SettingsPane.Group.claudeCode.panes.contains(.assistant))
        #expect(SettingsPane(rawValue: "anthropic") == nil)
        #expect(SettingsPane.assistant.title == "Assistant" && SettingsPane.assistant.symbol == "sparkles")
    }
}

/// Settings → Snapping: five tabs in the direct build, one notice in the
/// App Store's, which cannot move another app's windows.
struct SnappingPaneTabsTests {
    @Test func theTabsAreInTheOrderTheStudyHasThem() {
        #expect(SnappingPane.tabs(available: true) == [.palette, .shortcuts, .desks, .layouts, .behaviour])
        #expect(SnappingPane.tabs(available: true).map(\.title) == ["Palette", "Shortcuts", "Desks", "Layouts", "Behaviour"])
    }

    @Test func theAppStoreBuildShowsOnlyItsNotice() {
        #expect(SnappingPane.tabs(available: false).isEmpty)
        #expect(SnappingPane.unavailableNotice == "Window snapping is not available in the App Store build.")
        #expect(SnappingPane.unavailableReason.contains("Accessibility"))
    }

    @MainActor @Test func theBuildDecidesWhichTabsThereAre() {
        #if APPSTORE
        #expect(SnappingPane.tabs(available: SnapService.shared.isAvailable).isEmpty)
        #else
        #expect(SnappingPane.tabs(available: SnapService.shared.isAvailable).count == 5)
        #endif
    }

    /// Nothing moves without Accessibility: until it is given, the pane opens
    /// where it is asked for.
    @Test func thePaneOpensOnBehaviourUntilThePermissionIsGiven() {
        #expect(SnappingPane.firstTab(hasPermission: false) == .behaviour)
        #expect(SnappingPane.firstTab(hasPermission: true) == .palette)
    }

    @Test func everyTabHasASymbol() {
        for tab in SnappingTab.allCases {
            #expect(NSImage(systemSymbolName: tab.symbol, accessibilityDescription: nil) != nil, "\(tab) has no symbol")
        }
    }
}

/// Settings → Writing's words for how a polish reads text, in each build.
struct WritingPaneTests {
    @Test func theFootnoteSaysWhatTheCardReads() {
        #if APPSTORE
        #expect(WritingPane.howItReads(trusted: false).contains("Services"))
        #else
        #expect(WritingPane.howItReads(trusted: true).contains("the selection"))
        #expect(WritingPane.howItReads(trusted: false).contains("Allow it"))
        #endif
    }
}
