import LunaMachine
import Testing
@testable import Luna
import LunaCore
import LunaDesign

/// Settings' Harness panes (the group, GitHub, Jira, Slack): shown while the Harness is connected, or on its first
/// connect; with none set up or one that can't be reached only Settings → Harness is, so it says what to do.
struct MachineGroupTests {
    @Test func itFollowsTheConnectionWithoutFlickering() {
        #expect(MachineGroupState.of(isOff: true, isLive: false, down: nil) == .hidden)
        #expect(MachineGroupState.of(isOff: false, isLive: true, down: nil) == .live)
        let connecting = MachineGroupState.of(isOff: false, isLive: false, down: nil)
        #expect(connecting.isShown && connecting.off == "Off: Luna is connecting to the Harness", "a first connect keeps them")
        let down = MachineGroupState.of(isOff: false, isLive: false, down: "The Luna machine isn't running at 127.0.0.1:4318.")
        #expect(down == .unreachable("The Luna machine isn't running at 127.0.0.1:4318.") && !down.isShown)
        // Trying again after a failure stays unreachable: no flicker between the tries.
        #expect(MachineGroupState.of(isOff: false, isLive: false, down: nil, failed: "The Luna machine isn't running.") == .unreachable("The Luna machine isn't running."))
        #expect(down != .hidden, "set up, only away: the screens say offline, not Connect a Harness")
        #expect(MachineGroupState.live.off == nil && !MachineGroupState.hidden.isShown)
    }

    @Test func theAppStoreBuildShowsItOnceATokenIsKept() {
        #expect(MachineGroupState.asked(hasToken: false, failed: nil) == .hidden)
        #expect(MachineGroupState.asked(hasToken: true, failed: nil) == .live)
        #expect(MachineGroupState.asked(hasToken: true, failed: "refused") == .unreachable("refused"))
    }

    @Test func withoutAConnectedHarnessOnlyItsOwnPaneShows() {
        let noFlag: (FeatureFlag) -> Bool = { _ in false }
        let needing = SettingsPane.Group.machine.panes + [.machineGitHub, .machineJira, .machineSlack]
        for pane in needing {
            #expect(!pane.isShown(labsUnlocked: true, isOn: noFlag, machine: .hidden), "\(pane)")
            #expect(!pane.isShown(labsUnlocked: true, isOn: noFlag, machine: .unreachable("x")), "\(pane)")
            #expect(pane.isShown(labsUnlocked: true, isOn: noFlag, machine: .live), "\(pane)")
            #expect(pane.routed(machine: .unreachable("x")) == .machine && pane.routed(machine: .hidden) == .machine, "\(pane)")
        }
        for state in [MachineGroupState.hidden, .unreachable("x"), .live] {
            #expect(SettingsPane.machine.isShown(labsUnlocked: false, isOn: noFlag, machine: state), "Settings → Harness always shows")
        }
        #expect(SettingsPane.Group.chat.visiblePanes(labsUnlocked: false, isOn: noFlag, machine: .hidden).isEmpty, "Chat has nothing to list")
    }

    @Test func theGroupSitsAfterIntegrationsWithItsSevenPanes() {
        let groups = SettingsPane.Group.allCases
        #expect(groups.firstIndex(of: .machine) == groups.firstIndex(of: .integrations).map { $0 + 1 })
        #expect(SettingsPane.Group.machine.title == "Harness")
        #expect(SettingsPane.Group.machine.panes.map(\.title) == ["Projects", "Tickets & Planner", "Inbox", "Budgets", "Storage"])
        #expect(SettingsPane.machine.title == "Harness", "Integrations' machine pane, shown to the user as the Harness")
        #expect(SettingsPane.Group.integrations.panes.contains(.machine))
    }

    @Test func itsPanesShowOnlyWithAMachineAndNeedNoFlag() {
        let noFlag: (FeatureFlag) -> Bool = { _ in false }
        for pane in SettingsPane.Group.machine.panes {
            #expect(pane.flag == nil)
            #expect(!pane.isShown(labsUnlocked: true, isOn: noFlag), "\(pane)")
            #expect(pane.isShown(labsUnlocked: true, isOn: noFlag, machine: .live))
            #expect(pane.isShown(labsUnlocked: true, isOn: noFlag, machine: .away("Off: x", detail: nil)))
        }
        #expect(SettingsPane.Group.machine.visiblePanes(labsUnlocked: false, isOn: noFlag).isEmpty)
        #expect(SettingsPane.Group.machine.visiblePanes(labsUnlocked: false, isOn: noFlag, machine: .live).count == 5)
    }

    @Test func aMachinePanesLinkWithNoMachineGoesWhereOneIsSetUp() {
        for pane in SettingsPane.Group.machine.panes {
            #expect(pane.routed(machine: .live) == pane, "\(pane)")
            #expect(pane.routed(machine: .hidden) == .machine, "\(pane)")
        }
        #expect(SettingsPane.teams.routed(machine: .hidden) == .teams && SettingsPane.machine.routed(machine: .live) == .machine)
    }

    /// Integrations → Machine's form is saved from its Save; the ticket budget in Tickets & Planner is kept on
    /// Return. They must not share one draft, or a Return there would send what was typed here.
    @MainActor @Test func theSaveGatedFormAndTheBudgetFieldDoNotShareADraft() {
        #expect(MachinePanes.machineWide !== MachinePanes.ticketBudgets)
        MachinePanes.machineWide.forget()
        #expect(!MachinePanes.machineWide.isDirty && !MachinePanes.ticketBudgets.isDirty)
    }

    /// Storage reads Docker's usage and edits `settings/docker`: its own desks, forgotten with the rest.
    @MainActor @Test func storageHasTheDockerAreaAndItsOwnDesk() {
        #expect(SettingsPane.storage.rawValue == "machine.storage" && SettingsPane.storage.needsHarness)
        #expect(MachinePanes.dockerSettings.name == .docker)
        MachinePanes.forget()
        #expect(MachinePanes.docker.usage == nil && MachinePanes.docker.phase == .idle && !MachinePanes.dockerSettings.isRead)
    }

    @Test func everyPaneHasASymbolOrAMark() {
        for pane in SettingsPane.Group.machine.panes { #expect(pane.brand != nil || !pane.symbol.isEmpty) }
        #expect(SettingsPane.machineGitHub.brand?.glyph == Integration.github.glyphAsset)
        #expect(SettingsPane.machineGitHub.integration == nil && SettingsPane.machineGitHub.integrationId == nil)
    }
}
