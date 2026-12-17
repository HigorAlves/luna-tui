import AppKit
import LunaDesign
import LunaCore
import SwiftUI

/// Puts Luna up at launch — the menu bar icon, the island, the socket the mod
/// talks to, the pollers — and owns the Settings window.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private(set) var islandController: IslandWindowController?
    /// Built on first use, at launch after the retired integrations are removed and focus.json is
    /// imported, so nothing it creates reads the store before the import has run.
    private lazy var c = Collaborators()
    private var menuBarIcon: NSStatusItem?

    /// This delegate. `NSApp.delegate` is SwiftUI's own wrapper under `@NSApplicationDelegateAdaptor`,
    /// never this class, so a cast of it to `AppDelegate` is always nil.
    private(set) static weak var shared: AppDelegate?

    func applicationDidFinishLaunching(_ notification: Notification) {
        Self.shared = self
        // Ignore SIGPIPE — a Claude Code session can close its socket (an
        // interrupted permission request) before Luna writes the answer.
        signal(SIGPIPE, SIG_IGN)
        // n8n and Cal.com are gone; take their secrets and settings with them,
        // once. Not from the test host, which shares the app's real defaults.
        if !HookServer.isTestHost { Integration.removeRetired() }
        // focus.json moves into the store before the focus timer first reads it.
        let imported = LegacyImport.atLaunch()
        let c = c
        // A root's environment may have made the focus timer already (it reads the history as it is
        // made), so what was just imported is read again.
        if imported > 0 { c.pomodoro.history?.reload() }
        // The Keychain is read on the main thread once, here, so no poller or
        // view is the first to wait on it.
        _ = c.keychain
        // No Dock icon: Luna lives in the notch and the menu bar, and joins
        // the Dock only while one of its windows is open (`DockPresence`).
        NSApp.setActivationPolicy(.accessory)
        #if APPSTORE
        MainMenu.prepare(target: self, settings: #selector(openSettings), about: #selector(openAbout))
        #else
        MainMenu.prepare(target: self, settings: #selector(openSettings), about: #selector(openAbout),
                         updates: #selector(checkForUpdates))
        #endif
        menuBarIcon = makeMenuBarIcon()
        // Luna's mark, as picked in Settings → General: About, alerts, the Dock while a window is open.
        AppIcons.follow { c.state.appIcon }
        startIsland()
        startWriting()
        startActions()
        startBoard()
        // The chat's route asks the on-device model's size; read once now, off the main thread.
        if !HookServer.isTestHost { LiveAssistantSystem.warm() }
        startOnboarding()
        // Sparkle, direct build only; it never starts in the test host or a Debug build.
        #if !APPSTORE
        c.updater.start()
        #endif
    }

    // MARK: - The board

    /// The board's runs, its clock and Quick capture; focus on a task counts
    /// toward the task. Nothing of it polls.
    private func startBoard() {
        let c = c
        _ = c.runs
        WindowOpener.open = { [weak self] in self?.openAgents() }
        c.pomodoro.onFocusRecorded = { seconds, task in
            guard let task else { return }
            c.board.addActual(seconds: Int(seconds.rounded()), to: task)
        }
        c.planClock.start()
        c.planHotkeys.start()
        // ⌘⇧B from any app: the window, opened or brought to its desktop.
        c.boardHotkey.start { [weak self] in self?.openAgents() }
        c.focus.start()
    }

    /// A machine command under way is asked about, whoever quits Luna (an update's relaunch too): never
    /// ended, and never in the way, without a word.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let c = c
        #if !APPSTORE
        guard !HookServer.isTestHost, let question = MachineLifecycle.quitQuestion(.shared) else { return .terminateNow }
        let reason = NSAppleEventManager.shared().currentAppleEvent?.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason))?.typeCodeValue
        if MachineLifecycle.endsSession(reason: reason) {
            c.lifecycle.quitting()
            return .terminateNow
        }
        let alert = NSAlert()
        alert.messageText = question
        alert.informativeText = "What it had already started may keep running. Settings → Integrations → Harness says it was cut short."
        alert.addButton(withTitle: "Keep Luna open")
        alert.addButton(withTitle: "Quit and end it")
        // Luna has no Dock icon and may have no window: the question comes to the front by itself.
        NSApp.activate()
        alert.window.level = .modalPanel
        alert.window.makeKeyAndOrderFront(nil)
        alert.window.orderFrontRegardless()
        guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        c.lifecycle.quitting()
        #endif
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        let c = c
        c.board.flush()
        if !HookServer.isTestHost { c.archive.flush() }
    }

    // MARK: - The menu bar icon

    private func makeMenuBarIcon() -> NSStatusItem {
        let c = c
        let icon = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = icon.button {
            // The chosen buddy, in the menu bar; it follows Settings → Buddy.
            BuddyIcons.follow({ c.state.buddySettings.buddy }, button: button)
        }
        let menu = NSMenu()
        // Each item wears an SF Symbol, as macOS's own menus do (`UpdateMenu.symbolItem`). "B" upper-case = ⌘⇧B.
        var entries: [(String, String, Selector, String)] = [
            ("Open Luna", "capsule.fill", #selector(openIsland), ""),
            ("Board", "rectangle.split.3x1", #selector(openAgents), "B"),
            ("Practice Speaking…", "waveform", #selector(practiceSpeaking), ""),
            ("Settings…", "gearshape", #selector(openSettings), ","),
        ]
        // The direct build updates itself (Sparkle); the App Store does it for its own.
        #if !APPSTORE
        entries.insert(("Set up Luna…", "wand.and.stars", #selector(openOnboarding), ""), at: 3)
        entries.append((UpdateMenu.title, UpdateMenu.symbol, #selector(checkForUpdates), ""))
        #endif
        entries.append(("Quit Luna", "power", #selector(NSApplication.terminate(_:)), "q"))
        for (title, symbol, action, key) in entries {
            if title == "Settings…" { addSnapping(to: menu) }
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            menu.addItem(UpdateMenu.symbolItem(title, symbol: symbol, action: action, key: key))
        }
        icon.menu = menu
        return icon
    }

    /// Desks ▸, from the direct build: the App Store's cannot move a window.
    private func addSnapping(to menu: NSMenu) {
        let c = c
        #if !APPSTORE
        guard c.snapping.isAvailable else { return }
        menu.addItem(c.snapMenu.separator)
        c.snapMenu.items().forEach(menu.addItem)
        // Off, "Enable window snapping" takes them out of the menu; Parked
        // Windows ▸ shows only while a window is parked.
        c.snapMenu.follow({ c.snapping.isEnabled }, parked: { c.snapping.shelf?.count ?? 0 })
        #endif
    }

    #if !APPSTORE
    /// "Check for Updates…", from either menu; enabled while Sparkle can check (`validateMenuItem`).
    @objc private func checkForUpdates() {
        let c = c
        c.updater.checkForUpdates()
    }
    #endif

    @objc private func openAbout() {
        let c = c
        c.state.openSettings(at: .about)
    }

    @objc private func practiceSpeaking() {
        let c = c
        c.writing.openPractice()
    }

    @objc private func openIsland() {
        let c = c
        islandController?.open(to: .overview)
        // The user's own opening: they are back (Home's Digest line).
        c.state.digest.looked()
    }

    private(set) var settingsWindow: NSWindow?

    @objc private func openSettings() {
        if let w = settingsWindow, w.isVisible { bringToFront(w); return }
        let hosting = NSHostingView(rootView: SettingsView().lunaEnvironment())
        // The view draws under the title bar itself, so no safe-area inset.
        hosting.safeAreaRegions = []
        // A full-size, transparent title bar: the traffic lights float over
        // the sidebar and the page title takes the title bar's place.
        let win = NSWindow(contentRect: .zero,
                           styleMask: [.titled, .closable, .fullSizeContentView],
                           backing: .buffered, defer: false)
        // macOS names this window "<App> Settings", like every first-party app.
        // It stays set for the Window menu and accessibility, just not drawn.
        win.title = "Luna Settings"
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = true
        // An empty unified toolbar insets the traffic lights into the sidebar.
        win.toolbar = NSToolbar(identifier: "LunaSettings")
        win.toolbarStyle = .unified
        win.contentView = hosting
        win.setContentSize(hosting.fittingSize)
        win.center()   // the first time; macOS remembers where the user puts it after that
        keepSettingsWindow(win)
        bringToFront(win)
    }

    private(set) var agentsWindow: NSWindow?
    private(set) var onboardingWindow: NSWindow?

    #if !APPSTORE
    // MARK: - First run

    /// At launch, once: the first-run window for an install that never had it,
    /// never for one that already has settings, and only with the flag on. What
    /// the flow decided is kept, so it never comes up twice by itself.
    private func startOnboarding() {
        let c = c
        let record = OnboardingRecord.live
        guard !HookServer.isTestHost, record.outcome == nil else { return }
        let existing = OnboardingRecord.isExistingInstall(keys: Set(UserDefaults.standard.dictionaryRepresentation().keys))
        if existing { record.outcome = .existing; return }
        guard OnboardingRecord.showsAtLaunch(outcome: record.outcome, existingInstall: existing,
                                             flagOn: c.flags.isOn(.onboarding), testHost: false) else { return }
        // A turn later: the notch and the menu bar are up before a window takes the front.
        DispatchQueue.main.async { [weak self] in self?.openOnboarding() }
    }

    /// "Set up Luna…": the first-run window, from the menu bar or Settings → General, at the step it was left on.
    @objc func openOnboarding() {
        let c = c
        if let w = onboardingWindow { bringToFront(w); return }
        let hosting = NSHostingController(rootView: OnboardingView(state: .shared, onFinish: { [weak self] outcome in
            self?.onboardingWindow?.close()
            // Done: the notch opens on its own, the buddy there to meet.
            if outcome == .completed { NotificationCenter.default.post(name: .hookExpand, object: IslandView.overview) }
        }).lunaEnvironment())
        hosting.sizingOptions = []
        let win = NSWindow(contentViewController: hosting)
        win.styleMask = [.titled, .closable, .fullSizeContentView]
        win.title = "Set up Luna"
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = true
        win.setContentSize(OnboardingView.size)
        win.center()
        win.isReleasedWhenClosed = false
        win.delegate = self
        onboardingWindow = win
        c.dock.opened(win)
        bringToFront(win)
    }
    #else
    private func startOnboarding() {}
    #endif

    /// The Agents window: sessions Luna runs, beside the notch and Settings.
    /// Held like Settings; ⌘⇧B from anywhere (`BoardHotkey`), shown on the
    /// menu's Board item. A window already open is brought forward: back from
    /// the Dock when minimised (never a second window), and activating Luna
    /// takes the user to the desktop it is on.
    @objc func openAgents() {
        let c = c
        if let w = agentsWindow {
            if w.isMiniaturized { w.deminiaturize(nil) }
            bringToFront(w)
            return
        }
        let win = AgentsView.makeWindow()
        win.setFrameAutosaveName("LunaAgents")
        win.center()
        win.isReleasedWhenClosed = false
        win.delegate = self
        agentsWindow = win
        c.dock.opened(win)
        bringToFront(win)
    }

    /// Holds the Settings window for as long as it is open. ARC owns it, not
    /// AppKit's release-on-close, and `windowWillClose` lets go of it.
    func keepSettingsWindow(_ window: NSWindow) {
        let c = c
        window.isReleasedWhenClosed = false
        window.delegate = self
        settingsWindow = window
        c.dock.opened(window)
    }

    /// Puts Settings in front of every other app's windows. Luna is an
    /// accessory app, and `NSApp.activate()` is only a request since macOS 14:
    /// with another app in use the system can turn it down, and the window
    /// opened behind that app's, as if nothing had happened.
    /// `orderFrontRegardless` orders it front whether or not Luna is active.
    private func bringToFront(_ window: NSWindow) {
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    // MARK: - The island and what feeds it

    private func startIsland() {
        let c = c
        #if !APPSTORE
        // The board is the Luna machine's: hooked to it before anything reads it.
        c.machineBoard.start()
        #endif
        let island = IslandWindowController()
        islandController = island
        // Session tiling frames Luna's Agents window, which this delegate holds.
        c.snapping.agentsWindow = { [weak self] in self?.agentsWindow }
        island.showWindow(nil)
        island.fsm.launch()
        // These three stand still under the test host, which runs as this app
        // and as the user: no socket bound, no calendar read, no transcript
        // scanned. Each refuses by itself, since views ask them for more later.
        c.hooks.start()
        c.calendar.start()
        c.usage.start()
        // Each IntegrationDriver is an actor; starting its loop is a hop.
        // The drivers stagger themselves via IntegrationSource.startDelay.
        Task {
            // A driver cannot refuse by itself — tests start their own — and
            // these would poll with the user's tokens.
            guard !HookServer.isTestHost else { return }
            VercelSource.followFlag()
            await Composition.vercel.start()
            #if !APPSTORE
            // The Luna machine, once one is set up: GitHub, Jira, Slack, the board and the Inbox read and acted on there.
            c.machine.start()
            #endif
            // Hooks Jira's readers to the machine's domain; refuses the test host by itself.
            c.jira.start()
            // Reads only once you signed in to Teams; hears sleep and wake; refuses the test host too.
            c.teams.start()
        }
        // The island's gear asks for Settings this way; it has no reference to the delegate.
        NotificationCenter.default.addObserver(forName: .openFullSettings, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.openSettings() }
        }
        #if DEBUG
        // `-LunaSettingsPane usage` opens Settings at launch, on that pane.
        if UserDefaults.standard.string(forKey: "LunaSettingsPane") != nil { openSettings() }
        // `-LunaIslandView claude` opens the island on a view once the greeting
        // has played, to look at one tab in the real app.
        if let raw = UserDefaults.standard.string(forKey: "LunaIslandView"), let view = IslandView(rawValue: raw) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in self?.islandController?.expand(to: view) }
        }
        #endif
    }
}

// MARK: - Write with Luna

extension AppDelegate {
    /// ⌃⌥W's card, the talk shortcut, the coach. The shortcuts stay unbound
    /// in the test host, which runs as Luna and would take them from the user's.
    private func startWriting() {
        let c = c
        let coach = WritingCoach(context: Composition.mainContext)
        WritingCoach.shared = coach
        c.writingService.coach = coach
        let writing = c.writing
        writing.openInNotch = { [weak self] view in self?.islandController?.open(to: view) }
        writing.closeNotch = { [weak self] in self?.islandController?.collapse() }
        guard !HookServer.isTestHost else { return }
        NSApp.servicesProvider = WritingServicesProvider()
        NSUpdateDynamicServices()
        c.speak.coach = coach
        c.writingHotkeys.start(onPolish: { writing.startPolish() },
                                    onSpeakDown: { writing.speakDown() },
                                    onSpeakUp: { writing.speakUp() })
    }
}

// MARK: - Luna Actions

extension AppDelegate {
    /// Ask Luna: the island's hooks, the chat's router, ⌃⌥Z for the group
    /// Luna moved, and the held key; Open Chat's key and Talk to Chat's held
    /// one. Built whole in the test host too — it runs nothing until asked —
    /// but the keys stay unbound there, which runs as Luna and would take
    /// them from the user's.
    private func startActions() {
        let c = c
        let ask = c.ask
        ask.island = AskController.Island(
            show: { [weak self] height in self?.islandController?.open(to: height == .read ? .ask : .askDone) },
            close: { [weak self] in
                let state = c.state
                guard [.ask, .askDone].contains(state.view), state.mode == .expanded else { return }
                self?.islandController?.collapse()
            },
            takeKeys: { [weak self] handle, lost in self?.islandController?.takeKeys(withRepeats: handle, lost: lost) ?? 0 },
            releaseKeys: { [weak self] owner in self?.islandController?.releaseKeys(owner) },
            hasKeyboard: { [weak self] in self?.islandController?.hasKeyboard ?? false },
            chatShows: {
                let state = c.state
                return state.mode == .expanded && IslandTab.of(state.view) == .chat
            })
        // A take for Chat's field: typed after the draft, never sent; ↩ sends it.
        ask.dictated = { words in
            c.drafts.chat = NotchChat.dictated(words, into: c.drafts.chat)
        }
        // A spoken question is the chat's: it opens, and the question goes as typed.
        ask.chat = { [weak self] question in
            self?.islandController?.open(to: .prompt)
            await c.assistant.send(question, routeActions: false)
        }
        c.assistant.actions = { await c.ask.handle($0) }
        c.assistant.offer = { await c.ask.offer($0) }
        c.assistant.showOffer = { await c.ask.show($0) }
        // A chat on a subscription knows whether its CLI is signed in before the first message.
        if c.state.assistantAccounts.claude == .subscription || c.state.assistantAccounts.codex == .subscription {
            c.signIn.refresh()
        }
        c.assistant.askHoldsIsland = { c.ask.holdsIsland }
        // ⌃⌥Z is Snapping's Undo: while a group Luna moved is live, it puts
        // the whole group back. Any other move ends that group's undo.
        if let coordinator = c.snapping.coordinator {
            coordinator.onUndo = {
                guard c.ask.canUndo else { return false }
                Task { await c.ask.undo() }
                return true
            }
            coordinator.onMoved = { c.ask.windowMoved() }
        }
        guard !HookServer.isTestHost else { return }
        c.actionHotkeys.start(onDown: { c.ask.askKeyDown() },
                                   onUp: { c.ask.askKeyUp() },
                                   onChat: { [weak self] in self?.openChat() },
                                   onTalkDown: { [weak self] in
                                       self?.openChat()
                                       c.ask.talkDown()
                                   },
                                   onTalkUp: { c.ask.talkUp() })
    }

    /// The island open on Chat, its field ready to type: the panel is made
    /// key for it (`KeyHandback.typedInto`) and the field takes the caret.
    private func openChat() {
        let c = c
        islandController?.open(to: .prompt)
        c.state.digest.looked()
    }
}

extension AppDelegate: NSWindowDelegate {
    /// A closed Settings window is never shown again — the next open builds a
    /// new one — but while it was kept, its whole SwiftUI graph lived on: the
    /// sidebar still observing sessions, the Buddy pane's twelve canvases
    /// still drawing every frame. Its content goes when it closes.
    func windowWillClose(_ notification: Notification) {
        let c = c
        guard let window = notification.object as? NSWindow,
              window === settingsWindow || window === agentsWindow || window === onboardingWindow else { return }
        c.dock.closed(window)
        #if !APPSTORE
        // Closed before the end: skipped, and the helper panel goes with it.
        if window === onboardingWindow {
            c.handoff.hide()
            let record = OnboardingRecord.live
            if record.outcome == nil { record.outcome = .skipped }
        }
        #endif
        // The Inbox's chat tabs keep nothing past the window: what you typed, the thread read.
        if window === agentsWindow {
            c.slackPane.windowClosed()
            c.teamsPane.windowClosed()
        }
        // A turn later: a window must not be released inside its own `close`.
        DispatchQueue.main.async { [weak self] in
            window.contentView = nil
            if self?.settingsWindow === window { self?.settingsWindow = nil }
            if self?.agentsWindow === window { self?.agentsWindow = nil }
            if self?.onboardingWindow === window { self?.onboardingWindow = nil }
        }
    }
}

extension AppDelegate: NSMenuItemValidation {
    /// "Check for Updates…" is enabled only while Sparkle can start a check:
    /// not during one, and never with no updater (a Debug build, the test host).
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        let c = c
        #if !APPSTORE
        if menuItem.action == #selector(checkForUpdates) { return c.updater.canCheck }
        // Hidden with its flag off, as if never set up.
        if menuItem.action == #selector(openOnboarding) {
            let on = c.flags.isOn(.onboarding)
            menuItem.isHidden = !on
            return on
        }
        #endif
        return true
    }
}

/// What the delegate starts and wires, named once: `Composition` owns the objects, each handed in here.
@MainActor
private struct Collaborators {
    var state: IslandState = .shared
    var keychain: KeychainStore = .shared
    var runs: RunController = .shared
    var pomodoro: PomodoroEngine = .shared
    var board: BoardStore = .shared
    var planClock: PlanClock = .shared
    var planHotkeys: PlanHotkeys = .shared
    var boardHotkey: BoardHotkey = .shared
    var focus: FocusSession = .shared
    var archive: SessionArchive = .shared
    var snapping: SnapService = .shared
    var writing: WritingController = .shared
    var dock: DockPresence = .shared
    var hooks: HookServer = .shared
    var calendar: CalendarService = .shared
    var usage: UsageTracker = .shared
    var jira: JiraStore = .shared
    var teams: TeamsInbox = .shared
    var writingService: WritingService = .shared
    var speak: SpeakController = .shared
    var writingHotkeys: WritingHotkeys = .shared
    var ask: AskController = .shared
    var drafts: IslandDrafts = .shared
    var assistant: AssistantService = .shared
    var signIn: AssistantSignIn = .shared
    var actionHotkeys: ActionHotkeys = .shared
    var slackPane: InboxSlackPane = .shared
    var teamsPane: InboxTeamsPane = .shared
    var flags: FeatureFlags = .shared
    #if !APPSTORE
    var snapMenu: SnapMenu = .shared
    var updater: Updater = .shared
    var lifecycle: MachineLifecycle = .shared
    var machineBoard: MachineBoard = .shared
    var machine: MachineConnection = .shared
    var handoff: SettingsHandoff = .shared
    #endif
}
