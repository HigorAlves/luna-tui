import SwiftUI
import SwiftData
import LunaCore
import AppKit
import LunaDesign
import BuddyEngine

/// The one place the app's long-lived objects are named and what the packages ask of the app is
/// answered, once at launch (`LunaApp.init`, which the test host runs too, so a snapshot never
/// draws before it). Members return the existing singletons until each is built here instead.
@MainActor
enum Composition {
    static var appState: IslandState { .shared }
    static var board: BoardStore { .shared }
    static var runs: RunController { .shared }
    static var sounds: SoundEngine { .shared }
    static var vercel: IntegrationDriver<VercelSource> { VercelPoller.shared }
    /// The store's main context as it is now: the store is made again when iCloud sync is switched.
    static var mainContext: ModelContext { LunaStore.shared.mainContext }

    /// What the Dock does as Luna's windows open and close (`DockPresence`).
    static func applyActivationPolicy(_ policy: NSApplication.ActivationPolicy) {
        // Not from the test host: the Settings window tests would put it in the Dock.
        guard !HookServer.isTestHost else { return }
        NSApp.setActivationPolicy(policy)
        MainMenu.show(policy == .regular)
        // A policy change can put the bundle's icon back on the Dock tile.
        if policy == .regular { AppIcons.apply(IslandState.shared.appIcon) }
    }

    /// Holds (true) or lets go of (false) every global shortcut, while a recorder listens.
    static func holdShortcuts(_ on: Bool) {
        IslandHotkey.shared.isSuspended = on
        WritingHotkeys.shared.isSuspended = on
        ActionHotkeys.shared.isSuspended = on
        SnapService.shared.hotkeysSuspended = on
    }

    static func install() {
        // The design system: the chosen buddy's theme (read inside a view's body, so Observation
        // redraws it on a new buddy) and what a Markdown reply does with links and shell fences.
        LunaThemeSource.provider = { IslandState.shared.theme }
        MarkdownHooks.linkRuns = { document, text, folder in ReplyLinkCache.shared.runs(of: document, text: text, folder: folder) }
        MarkdownHooks.openLink = { url, folder in ReplyLinksLive.open(url, folder: folder) }
        MarkdownHooks.terminalOffers = { TerminalLauncher.offers(language: $0) }
        MarkdownHooks.terminalCommand = { TerminalLauncher.command(from: $0, language: $1) }
        MarkdownHooks.runInTerminal = { TerminalLauncher.run($0, in: $1) }
        // What the buddy engine's moments read from the app.
        BuddyEnvironment.lunaColor = { IslandState.shared.buddySettings.color(for: $0, of: .luna) }
        BuddyEnvironment.playSound = { SoundEngine.shared.play($0) }
        BuddyEnvironment.droppedFileName = { IslandState.shared.droppedFile?.name ?? "file" }
    }
}

extension View {
    /// Puts every long-lived `@Observable` store in the SwiftUI environment, so a view reads
    /// `@Environment(BoardStore.self)` instead of `BoardStore.shared`. Every root applies it once:
    /// each Scene, every hosting view or controller, and the tests' renderers (`LunaEnvironmentTests`).
    /// The direct build's stores are added under `#if !APPSTORE`, as the code around them is.
    func lunaEnvironment() -> some View {
        let stores = self
            .environment(ActionHotkeys.shared)
            .environment(AgentCatalog.shared)
            .environment(AgentInstalls.shared)
            .environment(AgentSessionStore.shared)
            .environment(AskController.shared)
            .environment(AssistantSignIn.shared)
            .environment(BoardNavigator.shared)
            .environment(BoardStore.shared)
            .environment(BoostStore.shared)
            .environment(CardThumbs.shared)
            .environment(ChatDeck.shared)
            .environment(ChatRulesStore.shared)
            .environment(ClaudePluginManager.shared)
            .environment(CoordinatorDesk.shared)
            .environment(FeatureFlags.shared)
            .environment(FocusSession.shared)
            .environment(GitActions.shared)
            .environment(GitDesk.shared)
            .environment(GitHubActivity.shared)
            .environment(GitStore.shared)
            .environment(HarnessCatalog.shared)
            .environment(HarnessSetup.shared)
            .environment(InboxDeck.shared)
            .environment(InboxMachine.shared)
            .environment(InboxNeeds.shared)
            .environment(InboxSay.shared)
            .environment(InboxSlackPane.shared)
            .environment(InboxTeamsPane.shared)
            .environment(IslandDrafts.shared)
            .environment(IslandHotkey.shared)
            .environment(IslandState.shared)
            .environment(JiraStore.shared)
            .environment(JiraWindow.shared)
            .environment(LivePageStore.shared)
            .environment(MachineSettings.shared)
            .environment(NotchSessionsLive.shared)
            .environment(OutsideSessionsReader.shared)
            .environment(PomodoroEngine.shared)
            .environment(ProjectFolders.shared)
            .environment(ProposalDesk.shared)
            .environment(ReadAloud.shared)
            .environment(ReviewTray.shared)
            .environment(RunController.shared)
            .environment(SceneDirector.shared)
            .environment(ScheduledRuns.shared)
            .environment(SessionAskDesk.shared)
            .environment(SessionGitContext.shared)
            .environment(SlackInbox.shared)
            .environment(SlackSay.shared)
            .environment(SnapService.shared)
            .environment(SnippetStore.shared)
            .environment(SpeakController.shared)
            .environment(TeamsInbox.shared)
            .environment(TeamsSay.shared)
            .environment(WritingController.shared)
            .environment(WritingCoach.shared)
            .environment(WritingHotkeys.shared)
            .environment(WritingService.shared)
        let shared = stores
            // What views ask of services that are not observable.
            .environment(\.playSound, { SoundEngine.shared.play($0) })
            .environment(\.scanUsage, { UsageTracker.shared.scanNow() })
            .environment(\.assistantHasEngine, { AssistantService.shared.nextRoute.engine != nil })
            .environment(\.vercelConfigurationChanged, { await VercelPoller.shared.configurationChanged() })
            .environment(\.keychainRead, { KeychainStore.shared.get($0) })
            .environment(\.openOnboarding, {
                #if !APPSTORE
                AppDelegate.shared?.openOnboarding()
                #endif
            })
        #if !APPSTORE
        return shared
                .environment(GitPullDetails.shared)
                .environment(MachineBoard.shared)
                .environment(MachineConnection.shared)
                .environment(MachineLifecycle.shared)
                .environment(MachineWindow.shared)
                .environment(TerminalViews.shared)
                .environment(Updater.shared)
        #else
        return shared
        #endif
    }
}
