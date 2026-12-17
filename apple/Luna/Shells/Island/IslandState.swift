import Foundation
import LunaDesign
import SwiftUI
import Observation
import BuddyEngine

extension AgentTask {
    /// The integrations Luna can follow, by id. Claude Code is not one: its
    /// sessions are the island's tasks.
    static let toggleableIntegrationIds: [String] = Integration.allCases.map(\.agentId)
}

/// Everything the island and Settings show, in one observable place: the
/// sessions, the integrations' latest, the chat, the user's settings.
@MainActor
@Observable
final class IslandState {
    static let shared = IslandState()

    /// The objects the state tells of a change. Each is taken on first use, one by one: building the
    /// state, or one of them, never builds the rest (several of them take the state in their own init).
    @ObservationIgnored private lazy var inboxSay: InboxSay = .shared
    @ObservationIgnored private lazy var sounds: SoundEngine = .shared
    @ObservationIgnored private lazy var assistant: AssistantService = .shared
    @ObservationIgnored private lazy var pomodoro: PomodoroEngine = .shared
    /// Read each time: the coach is set during launch (`startWriting`), after this state may exist.
    private var coach: WritingCoach? { .shared }
    @ObservationIgnored private lazy var snap: SnapService = .shared
    /// Read each time: `LunaStore.reopen` replaces the store whenever iCloud sync is switched.
    private var lunaStore: LunaStore { .shared }

    /// The one way to command the buddy. See `BuddyController`.
    let buddy = BuddyController()

    // MARK: - Island state
    //
    // `mode` (open/close) is owned by IslandStateMachine, which drives it through
    // IslandWindowController.setMode. `view` (which card is showing) is a
    // different axis the FSM has no concept of — 20 cases against the FSM's 4 —
    // so many places legitimately choose it. Both are private(set) so each has a
    // single assignment point and an invariant has somewhere to live.
    private(set) var mode: IslandMode = .hidden
    private(set) var view: IslandView = .overview

    /// The one place `mode` is assigned. Callers outside IslandState go through
    /// IslandWindowController.setMode, which owns the open/close animation.
    func setMode(_ newMode: IslandMode) {
        mode = newMode
        if newMode == .expanded {
            unseenFinished = false
            refreshModInstalled()
        }
        islandChangedForDigest()
    }

    /// What happened while you were away: Home's Digest line on return.
    /// Not observed: it changes as the pointer comes and goes; views read
    /// `digestLine`, which changes only with the words.
    @ObservationIgnored var digest = HomeDigest() {
        didSet { let line = digest.line; if line != digestLine { digestLine = line } }
    }
    /// The Digest line as Home shows it (`HomeDigest.line`).
    private(set) var digestLine: String? = nil

    /// The island's mode or view changed: whether Home is on screen.
    private func islandChangedForDigest() {
        digest.island(open: mode == .expanded, home: view == .overview || view == .empty)
    }

    /// Whether the Luna mod is installed, read when the island opens rather
    /// than in a view's body, where it re-read a file on every hook event.
    private(set) var modInstalled = false

    func refreshModInstalled() {
        guard !HookServer.isTestHost else { return }
        modInstalled = ClaudePluginInstaller.isInstalled
    }

    /// A session finished while the island was closed: the closed island
    /// says "Done" until it is opened.
    var unseenFinished = false

    /// The session that finished last, for Home to mention once all is quiet.
    struct FinishedSession: Equatable { let name: String; let at: Date }
    var lastFinished: FinishedSession? = nil

    /// A session finished. Seen if the island is open; remembered if not.
    func noteFinished() {
        if mode != .expanded { unseenFinished = true }
    }

    /// What the closed island rests on when nothing else applies (Settings → Island).
    var restItem: IslandRestItem = .nothing {
        didSet { Preference.islandRestItem.save(restItem.rawValue) }
    }

    /// The one place `view` is assigned.
    ///
    /// Order matters when both change: set the mode first. `onChange(of:
    /// state.view)` in IslandContainer guards on `.expanded`, so assigning a view
    /// while already compact must not trigger a spurious open animation.
    func setView(_ newView: IslandView) {
        // Leaving the Inbox after GitHub's news was on screen: it is old now.
        if view == .inbox && newView != .inbox { githubAnnouncement = nil; inboxSay.left() }
        // The chat is one tab at two heights: fresh, or with a conversation going.
        view = newView == .prompt || newView == .conversation ? Self.chatView(hasHistory: !chatHistory.isEmpty, menuOpen: chatEngineMenu) : newView
        islandChangedForDigest()
    }

    // MARK: - Sessions and what the buddy shows

    /// The Claude Code sessions, one row each (`HookServer` keeps them).
    var tasks: [AgentTask] = [] {
        didSet {
            syncEffectiveState()
            // A dismissed Done row is back once its session's next turn starts.
            if !dismissedDone.isEmpty {
                let kept = NotchSessions.keptDismissals(dismissedDone, tasks: tasks)
                if kept != dismissedDone { dismissedDone = kept }
            }
        }
    }
    /// The session the island is about; the busiest one when none is chosen.
    var focusId: String? = nil { didSet { syncEffectiveState() } }
    /// A state the buddy shows whatever the sessions say: thinking over a chat.
    var stateOverride: BotState? = nil { didSet { syncEffectiveState() } }

    // MARK: - The notch and the pointer

    /// The notch's size on this Mac; IslandWindowController measures it.
    var notchWidth: CGFloat = IslandConst.notchWidth
    var notchHeight: CGFloat = IslandConst.notchHeight
    /// Whether the island hangs from a camera, which the header leaves a gap
    /// for. A display with no notch has none.
    var hasCamera = true
    /// The app in front before Luna was, whose window a chat can be about.
    var lastExternalApp: NSRunningApplication? = nil
    /// The buddy is being dragged out to a window; the island's own hides.
    var isDraggingBot = false
    var mousePosition = CGPoint.zero
    var lastMouseMove = Date.now
    var lastActivity = Date.now
    /// Someone is at the Mac: the pointer moved or a session spoke lately.
    var isPresent = true
    /// An alert the island keeps open until it is answered.
    var isPinned = false

    // MARK: - A dropped file

    /// 1 once the file is in; the bar in between runs on the clock.
    var uploadProgress: Double = 0
    /// When the bar started, and how long it takes to fill.
    var uploadStartTime: Date?
    var uploadDuration = 2.4
    /// A file is being dragged over the island: the buddy opens its mouth.
    var fileDragOver = false

    // MARK: - Settings, kept in UserDefaults (`Preference`)

    var soundEnabled = true {
        didSet { Preference.soundEnabled.save(soundEnabled) }
    }
    /// Hold sounds while the terminal running Claude Code is frontmost.
    var muteWhenTerminalFocused = true {
        didSet { Preference.muteWhenTerminalFocused.save(muteWhenTerminalFocused) }
    }
    /// 0 to 0.2, which Settings shows as 0 to 100 %.
    var soundVolume = 0.12 {
        didSet {
            Preference.soundVolume.save(soundVolume)
            sounds.volume = Float(soundVolume)
        }
    }

    /// What the chat is about: a window or a file, sent with the next message.
    /// Body text size in the Agents window's thread and composer, in points.
    var agentsFontSize: Double = 14 {
        didSet { Preference.agentsFontSize.save(agentsFontSize) }
    }

    /// The running app's icon: the Dock while a window is open, About, alerts.
    var appIcon: AppIconChoice = .default {
        didSet { Preference.appIcon.save(appIcon.rawValue) }
    }

    var promptContext: PromptContext? = nil {
        // The target belongs to a window of its app: a file, no context or
        // another app's window leaves it behind.
        didSet {
            if case let .window(app, _, _, _) = promptContext, promptTarget?.app.name == app { return }
            promptTarget = nil
        }
    }
    /// The window the context names, which "this" reads (`NotchChat.readTarget`).
    /// Set after the context it goes with.
    var promptTarget: PromptTarget? = nil
    /// Why the window's text was not read, said in one quiet line under the
    /// chat's chip: "Luna doesn't read password fields."
    var windowTextNote: String? = nil

    /// Which engine the chat may use (Settings → Assistant).
    var assistantEngine: AssistantPreference = .default {
        didSet { Preference.assistantEngine.save(assistantEngine.rawValue) }
    }
    /// How Claude and Codex are paid for: an API key, or the CLI's subscription.
    var assistantAccounts = AssistantAccounts() {
        didSet { Preference.assistantAccounts.save(json: assistantAccounts) }
    }
    /// Let Apple's Private Cloud take what does not fit on the Mac (macOS 27).
    var usePrivateCloud = true {
        didSet { Preference.privateCloud.save(usePrivateCloud) }
    }
    /// Settings → Writing.
    var writing = WritingSettings() {
        didSet { Preference.writing.save(json: writing) }
    }
    /// Settings → Assistant → Ask Luna.
    var actions = ActionSettings() {
        didSet { Preference.actions.save(json: actions) }
    }

    /// The chat is waiting for a reply.
    var chatWaiting = false
    /// Why the last message got no reply, shown in the chat itself.
    var chatError: String? = nil
    /// Who that message can go to instead, at the user's click ("Ask Claude",
    /// "Ask Codex"); nil when no one else is set up.
    var chatAskOther: AssistantEngine? = nil
    /// Ask or Do: the chat answers, or the words go to Luna Actions.
    var chatMode: NotchChat.Mode = .ask

    /// The chat's engine menu is open: the chat takes the session's height,
    /// so the menu's five lines fit on the island.
    var chatEngineMenu = false {
        didSet { if view == .prompt || view == .conversation { setView(.prompt) } }
    }

    /// The chat's view: a fresh chat reads at 248; a conversation going, or
    /// the engine menu open, grows it to the session's height.
    nonisolated static func chatView(hasHistory: Bool, menuOpen: Bool = false) -> IslandView {
        hasHistory || menuOpen ? .conversation : .prompt
    }

    /// Starts the chat over: no history, no context, no error. Not while a
    /// reply is on its way: it would land in the new chat.
    func newChat() {
        guard !chatWaiting else { return }
        chatHistory = []
        promptContext = nil
        windowTextNote = nil
        chatError = nil
        chatAskOther = nil
        chatWaiting = false
        if stateOverride == .thinking { stateOverride = nil }
        assistant.resetConversations()
    }

    /// The file just dropped on the notch.
    var droppedFile: DroppedFile? = nil
    /// The line `NoteView` shows.
    var noteMessage: String? = nil
    /// A short line in the focus bubble after the timer, "3 held"; nil shows
    /// the timer alone (`FocusBubbleView`).
    var focusBubbleNote: String? = nil

    /// Seconds an open island waits, untouched, before it closes; 0 is never.
    var autoCloseInterval: TimeInterval = 15 {
        didSet { Preference.autoCloseInterval.save(autoCloseInterval) }
    }

    /// Pomodoro shape. Owned here like every other setting so the Settings
    /// window binds to `state`; IslandWindowController pushes it into
    /// PomodoroEngine, which is the thing that actually runs a timer.
    var pomodoroConfig = PomodoroConfig() {
        didSet { Preference.pomodoroConfig.save(json: pomodoroConfig) }
    }

    /// Quiet focus and what gets through it: Settings → Focus's one list (`FocusRules`).
    var focusRules = FocusRules() {
        didSet { Preference.focusRules.save(json: focusRules) }
    }

    /// How long nobody is there before the island hides ("Hide the buddy after").
    var absenceInterval: TimeInterval = 3 * 60 {
        didSet { Preference.absenceInterval.save(absenceInterval) }
    }
    /// How long the island must have been hidden for the buddy to greet again.
    var greetThresholdSeconds: TimeInterval = 120 {
        didSet { Preference.greetThreshold.save(greetThresholdSeconds) }
    }

    /// Sync Luna's store through the user's iCloud, when the build can. The
    /// store reopens in its new mode at once, and the focus history with it.
    var iCloudSync = true {
        didSet {
            Preference.iCloudSync.save(iCloudSync)
            if LunaStore.reopen(mode: CloudSync.mode(enabled: iCloudSync)) {
                pomodoro.history?.rebind(to: lunaStore.mainContext)
                coach?.rebind(to: lunaStore.mainContext)
                snap.desks?.reload()
            }
        }
    }

    /// The shortcut that opens the island, ⌘⇧N until the user records another.
    var hotkeyEnabled = false {
        didSet { Preference.hotkeyEnabled.save(hotkeyEnabled) }
    }
    var hotkeyFlags = NSEvent.ModifierFlags([.command, .shift]).rawValue {
        didSet { Preference.hotkeyFlags.save(Int(hotkeyFlags)) }
    }
    var hotkeyCode: UInt16 = 45 {
        didSet { Preference.hotkeyCode.save(Int(hotkeyCode)) }
    }

    /// The Vercel projects followed; empty is all of them.
    var vercelProjectFilter: Set<String> = [] {
        didSet { Preference.vercelProjectFilter.save(json: Array(vercelProjectFilter)) }
    }
    /// The integrations Luna follows: each brings Home's Up next its news.
    var activeIntegrations: Set<String> = ["integration_vercel", "integration_github"] {
        didSet { Preference.activeIntegrations.save(json: Array(activeIntegrations)) }
    }


    // MARK: - What the integrations last brought (their pollers write it)

    var vercelDeployments: [VercelDeployment] = []
    var vercelLoaded = false
    var vercelError: String? = nil

    /// The integration whose card the island shows (`.integration`).
    var openedIntegration: Integration? = nil

    /// A Settings pane the island asked for; Settings opens on it and clears it.
    var requestedSettingsPane: SettingsPane? = nil

    // GitHub (populated by the Luna machine's domain through GitHubActivity)
    var githubSnapshot: GitHubSnapshot? = nil
    var githubError: String? = nil
    /// Every open PR in the repos you reach, as the Luna machine reads it (Git's All repos); nil without the machine.
    var githubAllSnapshot: GitHubSnapshot? = nil
    /// The Luna machine reads GitHub but can't be reached or refused Luna: why, in its words; nil when it's fine or off.
    var machineProblem: String? = nil
    /// What the buddy last said about GitHub, shown atop the GitHub tab
    /// until it has been seen there.
    var githubAnnouncement: String? = nil
    /// The board's block under way, set by `PlanClock` at each boundary.
    var planNow: PlanNow? = nil
    /// What the buddy says about the plan, shown on the Today tab until answered (`PlanSay`).
    var planNudge: PlanNudge? = nil
    /// When the last GitHub poll landed.
    var githubUpdatedAt: Date? = nil
    /// Which GitHub changes the buddy speaks up about, and how often it sums up.
    /// True while the buddy is out of the notch in a scene: the island's
    /// own copy hides, so it is really gone from there.
    var buddyIsOut = false

    /// Which buddy lives in the island and how it shows state (Settings → Buddy).
    /// Tests run inside Luna.app, so they never write it back.
    var buddySettings = BuddySettings() {
        didSet { if !HookServer.isTestHost { buddySettings.save(to: .standard) } }
    }

    /// The chosen buddy's theme: Settings, the Usage charts and the island's
    /// accents read it. Derived, so it changes with the buddy and its colours.
    var theme: BuddyTheme { buddySettings.theme }

    var githubAlerts = GitHubAlertSettings() {
        didSet { Preference.githubAlerts.save(json: githubAlerts) }
    }

    /// A question Claude Code is asking right now, surfaced in the notch.
    /// `answerable` when it arrived on a held PermissionRequest — the answer
    /// goes straight back to the session. Otherwise display-only, cleared by
    /// the session's next event.
    /// The Inbox shows it with the rest of what waits (`InboxQueue`).
    var pendingQuestion: PendingQuestion? = nil

    /// Live conversation per Claude Code session, read from its transcript.
    var conversations: [String: [ConversationMessage]] = [:]
    /// Each terminal session's names from its transcript (`ai-title`,
    /// `custom-title`), by session id: the name its row and the notch show.
    var sessionNames: [String: SessionName.Names] = [:]

    // Claude Code usage (populated by UsageTracker)
    var usageDays: [UsageDay] = []
    var usageLoaded: Bool = false

    // System calendar (populated by CalendarService)
    var calendarEvents: [CalendarEventItem] = []
    var calendarAccess: CalendarAccessState = .notDetermined
    var calendarLoaded: Bool = false
    var calendarError: String? = nil

    /// The chat with the buddy, as shown. Its first message grows the chat
    /// to the session's height; a new chat takes it back.
    var chatHistory: [ChatMessage] = [] {
        didSet {
            guard oldValue.isEmpty != chatHistory.isEmpty, view == .prompt || view == .conversation else { return }
            setView(.prompt)
        }
    }

    /// The permission request on screen, the oldest still waiting.
    var pendingApproval: ApprovalInfo? = nil
    /// Permission requests waiting, the one on screen included.
    var pendingApprovalCount: Int = 0
    /// A file dropped on the notch to go with the next message to a session.
    var sessionAttachment: URL? = nil
    /// The account's rate-limit windows, from the newest `luna` mod measure,
    /// kept across launches (`PlanLimits`) with the time they were read.
    var rateLimits: [RateLimitWindow] = []
    var rateLimitsMeasuredAt: Date? = nil

    /// A measure from the mod: the windows and their percentages, now.
    func measuredLimits(_ limits: [RateLimitWindow], at date: Date = Date()) {
        rateLimits = limits
        rateLimitsMeasuredAt = date
        keepLimits()
        sample(limits, agent: "claude", at: date)
    }

    /// Codex's own windows, as a Luna-run Codex session's app-server reports
    /// them (`account/rateLimits/updated`); in memory only.
    var codexRateLimits: [RateLimitWindow] = []

    func measuredCodexLimits(_ limits: [RateLimitWindow], at date: Date = Date()) {
        // Every Codex turn says them again: a reader redraws only for news.
        if codexRateLimits != limits { codexRateLimits = limits }
        sample(limits, agent: "codex", at: date)
    }

    /// Each window's measures over the last two hours, by "claude.five_hour":
    /// what the Sessions tab's forecast draws its line through (`LimitForecast`).
    private(set) var limitSamples: [String: [LimitForecast.Sample]] = [:]

    private func sample(_ limits: [RateLimitWindow], agent: String, at date: Date) {
        for w in limits {
            let key = "\(agent).\(w.kind)"
            let kept = LimitForecast.keep(limitSamples[key] ?? [], adding: .init(at: date, percent: w.percentUsed))
            if limitSamples[key] != kept { limitSamples[key] = kept }
        }
    }

    // MARK: - The notch's sessions

    /// The session the notch's session view shows (`NotchSession.id`, or
    /// its task's), chosen in the Sessions tab or by ‹ ›; nil follows the
    /// focused one. Choosing another session (`setFocus`) clears it.
    var openSessionId: String? = nil
    /// A finished session put away with Dismiss, until its next turn: by
    /// `NotchSession.id`, the turn it was dismissed on (`NotchSession.turn`).
    var dismissedDone: [String: String] = [:]

    /// Opens one session in the notch: its view, or what it did when its turn is done.
    func openSession(_ s: NotchSession) {
        if let task = s.taskId { setFocus(task) }
        openSessionId = s.id
        setView(s.done ? .sessionDone : .session)
    }

    /// A Luna-run session's `rate_limit_event`: a window's reset, or a refusal
    /// that fills it. The percentages keep the time they were measured.
    func limitEvent(kind: String?, rejected: Bool, resetsAt: Date?) {
        let next = PlanLimits(rateLimits, measuredAt: rateLimitsMeasuredAt ?? .distantPast)
            .applying(kind: kind, rejected: rejected, resetsAt: resetsAt)
        rateLimits = next.current()
        keepLimits()
    }

    private func keepLimits() {
        // The user's own defaults: never from the test host.
        guard !HookServer.isTestHost else { return }
        PlanLimits(rateLimits, measuredAt: rateLimitsMeasuredAt ?? .distantPast).save(to: .standard)
    }

    // MARK: - Launch

    /// Reads the saved settings over the defaults above.
    private init() {
        let ud = UserDefaults.standard
        if !HookServer.isTestHost, let kept = PlanLimits.load(from: ud) {
            rateLimits = kept.current()
            rateLimitsMeasuredAt = kept.measuredAt.flatMap { $0 == .distantPast ? nil : $0 }
        }
        soundEnabled = Preference.soundEnabled.read(Bool.self) ?? soundEnabled
        soundVolume = Preference.soundVolume.read(Double.self) ?? soundVolume
        muteWhenTerminalFocused = Preference.muteWhenTerminalFocused.read(Bool.self) ?? muteWhenTerminalFocused
        if let saved = Preference.autoCloseInterval.read(Double.self) {
            autoCloseInterval = Self.migratedAutoClose(saved, offExists: ud.bool(forKey: "autoCloseOffExists"))
        }
        // Not from the test host: these are the user's own defaults.
        if !HookServer.isTestHost { ud.set(true, forKey: "autoCloseOffExists") }
        absenceInterval = Preference.absenceInterval.read(Double.self) ?? absenceInterval
        greetThresholdSeconds = Preference.greetThreshold.read(Double.self) ?? greetThresholdSeconds
        agentsFontSize = Preference.agentsFontSize.read(Double.self) ?? agentsFontSize
        appIcon = AppIconChoice.load(from: ud)
        assistantEngine = AssistantPreference.load(from: ud)
        assistantAccounts = AssistantAccounts.load(from: ud)
        usePrivateCloud = Preference.privateCloud.read(Bool.self) ?? usePrivateCloud
        restItem = Preference.islandRestItem.read(String.self).flatMap(IslandRestItem.init) ?? restItem
        pomodoroConfig = Preference.pomodoroConfig.read(json: PomodoroConfig.self) ?? pomodoroConfig
        focusRules = Preference.focusRules.read(json: FocusRules.self) ?? focusRules
        hotkeyEnabled = Preference.hotkeyEnabled.read(Bool.self) ?? hotkeyEnabled
        iCloudSync = CloudSync.enabled()
        hotkeyFlags = Preference.hotkeyFlags.read(Int.self).map(UInt.init) ?? hotkeyFlags
        hotkeyCode = Preference.hotkeyCode.read(Int.self).map(UInt16.init) ?? hotkeyCode
        buddySettings = BuddySettings.load(from: ud)
        writing = WritingSettings.load(from: ud)
        actions = ActionSettings.load(from: ud)
        githubAlerts = Preference.githubAlerts.read(json: GitHubAlertSettings.self) ?? githubAlerts
        vercelProjectFilter = Preference.vercelProjectFilter.read(json: [String].self).map(Set.init) ?? vercelProjectFilter
        if let followed = Preference.activeIntegrations.read(json: [String].self) {
            // Only ids that still exist: a removed integration's pill would be blank.
            activeIntegrations = Set(followed).intersection(AgentTask.toggleableIntegrationIds)
        }
        // The engine was made before the saved volume was read.
        sounds.volume = Float(soundVolume)

        // The buddy lives in the notch whether or not a session runs. Set
        // here because no state machine exists yet; its launch() comes next.
        setMode(.compact)
    }

    // MARK: - Derived

    /// The session in focus, else the first there is.
    var focusTask: AgentTask? {
        focusId.flatMap { id in tasks.first { $0.id == id } } ?? tasks.first
    }

    /// The state the buddy shows: the override, else the focused session's.
    ///
    /// Stored, and reassigned only when it differs. Computed from `tasks`, it
    /// made every reader a reader of `tasks`, and the buddy's canvas rebuilt on
    /// each hook event. Its inputs keep it current from their `didSet`.
    private(set) var effectiveState: BotState = .idle

    private func syncEffectiveState() {
        let derived = stateOverride ?? focusTask?.state ?? .idle
        if effectiveState != derived { effectiveState = derived }
    }

    // MARK: - Sessions

    /// A new session row; the first one takes the focus. Someone is there.
    func addTask(_ task: AgentTask) {
        guard tasks.allSatisfy({ $0.id != task.id }) else { return }
        tasks.append(task)
        focusId = focusId ?? task.id
        sessionsChanged()
    }

    /// A session is gone; the focus moves to the first one left.
    func removeTask(id: String) {
        tasks.removeAll { $0.id == id }
        if focusId == id { focusId = tasks.first?.id }
        sessionsChanged()
    }

    private func sessionsChanged() {
        syncMode()
        syncView()
    }

    func updateTask(id: String, state: BotState) {
        // An in-place write notifies every reader of `tasks` even when the
        // value is the same, and most hook events repeat the state.
        guard let index = tasks.firstIndex(where: { $0.id == id }), tasks[index].state != state else { return }
        tasks[index].state = state
    }

    /// When the user last chose a session themselves. A deliberate choice
    /// outranks "whichever terminal spoke most recently" for a while, or focus
    /// ping-pongs between busy terminals and nothing stays readable.
    var focusPinnedAt: Date? = nil

    /// How long a manual selection resists being pulled away.
    static let focusPinDuration: TimeInterval = 90

    var focusIsPinned: Bool {
        guard let at = focusPinnedAt else { return false }
        return Date().timeIntervalSince(at) < Self.focusPinDuration
    }

    /// The user chose this session: it keeps the focus for `focusPinDuration`.
    func setFocus(_ id: String) {
        guard tasks.contains(where: { $0.id == id }) else { return }
        // A session opened earlier no longer outranks the one chosen now.
        if openSessionId != nil, openSessionId != id { openSessionId = nil }
        focusId = id
        focusPinnedAt = Date()
    }

    /// Live Claude Code sessions, busiest first.
    ///
    /// Sessions doing something outrank idle ones; within each group the most
    /// recently active comes first. Matches what you would look for when three
    /// terminals are running.
    var claudeSessions: [AgentTask] {
        tasks
            .filter { AgentTask.isClaudeSession($0.id) }
            .sorted { lhs, rhs in
                let lBusy = lhs.state.isProcessing, rBusy = rhs.state.isProcessing
                if lBusy != rBusy { return lBusy }
                return lhs.lastActivity > rhs.lastActivity
            }
    }

    /// Where a file dropped on the notch can go: the focused session, else the
    /// busiest one.
    var dropTargetSession: AgentTask? {
        if let focus = focusTask, AgentTask.isClaudeSession(focus.id) { return focus }
        return claudeSessions.first
    }

    /// The island shows in the notch whenever someone is there, sessions or
    /// not: the buddy lives there.
    /// A stored auto-close from before Off existed: the old 60-second
    /// default becomes 15, and 0 or less, which used to mean "after a
    /// second", becomes 15 rather than silently meaning Off.
    nonisolated static func migratedAutoClose(_ stored: Double, offExists: Bool) -> Double {
        if stored == 60 { return 15 }
        if stored <= 0 && !offExists { return 15 }
        return stored
    }

    /// Someone is there — a session spoke, came or went: a hidden island comes
    /// back, and a closed one stays a while longer. Asked of the state machine
    /// (`IslandStateMachine.reveal`, through IslandWindowController), never
    /// written here. This used to set `.compact` itself: the machine stayed
    /// `hidden` under a compact island and armed no timer, so "Hide the buddy
    /// after" held only until the first hook event.
    func syncMode() {
        if isPresent, mode != .expanded { NotificationCenter.default.post(name: .hookReveal, object: nil) }
    }

    /// An open Home shows its empty face exactly while there is no session.
    func syncView() {
        guard mode == .expanded, [.overview, .empty].contains(view) else { return }
        let wanted: IslandView = tasks.isEmpty ? .empty : .overview
        if view != wanted { setView(wanted) }
    }

    /// Follows an integration, or stops: what Home's Up next hears from.
    func toggleIntegration(_ id: String) {
        guard AgentTask.toggleableIntegrationIds.contains(id) else { return }
        if activeIntegrations.contains(id) { activeIntegrations.remove(id) } else { activeIntegrations.insert(id) }
    }

}

// MARK: - The values it holds

/// What a chat is about, sent with the next message.
enum PromptContext: Equatable {
    /// The window that was in front: its app, its title, a browser's address,
    /// and its text when the user asked Luna to read it (never stored).
    case window(appName: String, title: String, url: String?, text: WindowText? = nil)
    case file(name: String, fileURL: URL?)
}

/// A file dropped on the island, already copied into Luna's inbox.
struct DroppedFile {
    var url: URL
    var name: String
}

// MARK: - Vercel

/// A finished deployment. `state` is Vercel's: READY, ERROR or CANCELED.
struct VercelDeployment: Identifiable, Equatable {
    let id, projectName, url, state: String
    let createdAt: Date
    let commitMessage, branch: String?

    var isSuccess: Bool { state == "READY" }
    var statusLabel: String {
        switch state {
        case "READY": "Ready"
        case "CANCELED": "Canceled"
        default: "Error"
        }
    }
    var timeAgo: String { createdAt.shortAgo() }
}

// MARK: - GitHub

/// Which GitHub changes the buddy announces, and how often it gives a digest.
struct GitHubAlertSettings: Codable, Equatable {
    var reviewRequests = true
    var checksFailed = true
    var checksFixed = true
    var readyToMerge = true
    var changesRequested = true
    /// Seconds between digests; 0 turns them off.
    var digestEvery: TimeInterval = 2 * 3600
}

// MARK: - Chat

/// One message of the chat with the buddy, as shown.
struct ChatMessage: Identifiable {
    let id = UUID()
    let role: ChatRole
    var content: String
    /// Who answered: every reply names its engine.
    var engine: AssistantEngine? = nil
    /// A line under the reply, when it came another way than expected.
    var notice: String? = nil
    /// The reply is still coming in.
    var isStreaming = false
    /// What of Luna's own state the reply told (`lunaStatus`): the Inbox's
    /// rows show under it, not a paragraph.
    var about: LunaStatus.Topic? = nil
    /// How long the reply took, from the question to its last word.
    var seconds: Double? = nil
    /// What the engine saw of the window or the file, for the footer.
    var saw: NotchChat.Saw? = nil
    /// A message Luna Actions read as something to do: its DO line, handed
    /// to them only on Show me.
    var offer: NotchChat.Offer? = nil
}

enum ChatRole {
    case user, assistant
}

/// An `AskUserQuestion` tool call surfaced in the island.
///
/// `answerable` is true only when it arrived over a *blocked* hook — Claude
/// Code is holding the tool call open waiting for us. Questions seen through
/// `PreToolUse` are display-only, because that hook does not wait.
struct PendingQuestion: Equatable, Identifiable {
    /// One question of an AskUserQuestion call.
    struct Item: Equatable {
        let header: String
        let question: String
        let options: [String]
        var multiSelect: Bool = false
        /// Each option's detail line, as the agent wrote it (Claude's `description`); "" for none.
        var descriptions: [String] = []
        /// Each option's preview (Claude Code's `preview`: a mockup or a snippet); "" for none.
        var previews: [String] = []
        /// The option the agent named as its own pick, by index, when it named one.
        var recommended: Int? = nil
        /// Each option marked as the default (Codex's), in the options' order.
        var defaults: [Bool] = []
    }

    let sessionId: String
    /// Every question in the call; the notch asks them one at a time.
    var items: [Item]
    /// The question on screen.
    var index: Int = 0
    /// Question text → answer, the shape Claude Code reads back.
    var answers: [String: String] = [:]
    var answerable: Bool = false
    /// Set when the question allows a typed reply as well as the listed options.
    var allowsFreeText: Bool = true
    /// When it was asked: the Inbox takes what waits oldest first.
    var since = Date()

    init(sessionId: String, items: [Item]) {
        self.sessionId = sessionId
        self.items = items
    }

    /// A single question.
    init(sessionId: String, header: String, question: String, options: [String]) {
        self.init(sessionId: sessionId,
                  items: [Item(header: header, question: question, options: options)])
    }

    var id: String { sessionId + (items.first?.question ?? "") }

    private var current: Item { items[min(index, items.count - 1)] }
    var header: String { current.header }
    var question: String { current.question }
    var options: [String] { current.options }
    /// The question on screen takes several options at once.
    var multiSelect: Bool { current.multiSelect }
    /// The question on screen, as distinct from the call's other questions:
    /// what is ticked belongs to one step.
    var stepId: String { "\(id)#\(index)" }

    /// A multi-select answer: the picks in the options' order, then anything
    /// typed, joined as Claude Code reads one answer; nil when it says nothing.
    func answer(picking picks: Set<String>, other: String = "") -> String? {
        let typed = other.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = options.filter(picks.contains) + (typed.isEmpty ? [] : [typed])
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    /// "2 of 3" when the call asks more than one thing.
    var progress: String? { items.count > 1 ? "\(min(index + 1, items.count)) of \(items.count)" : nil }
    var isComplete: Bool { index >= items.count }

    mutating func record(_ answer: String) {
        guard !isComplete else { return }
        answers[current.question] = answer
        index += 1
    }
}
