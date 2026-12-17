import AppKit
import Observation

/// What another part of Luna asks of the board's window: open a ticket, a
/// ritual, Today. The island, the menu bar and nudges set it; the window
/// reads it and clears it. Nothing here moves a task.
@MainActor
@Observable
final class BoardNavigator {
    static let shared = BoardNavigator()

    @ObservationIgnored private let jira: JiraWindow
    @ObservationIgnored private let git: GitStore
    @ObservationIgnored private let board: BoardStore
    @ObservationIgnored private let calendar: CalendarService
    @ObservationIgnored private let plan: PlanSay

    init(jira: JiraWindow = .shared, git: GitStore = .shared, board: BoardStore = .shared, calendar: CalendarService = .shared,
         plan: PlanSay = .shared) {
        self.plan = plan
        self.jira = jira
        self.git = git
        self.board = board
        self.calendar = calendar
    }

    /// The buddy's line about the plan, held like every other (`PlanSay`).
    func say(_ nudge: PlanNudge) { plan.say(nudge) }

    /// A day's calendar events outside the window the calendar holds, read once when shown.
    func events(on date: Date) async -> [CalendarEventItem] { await calendar.events(on: date) }

    /// Whether a Luna machine is connected: a pull request opens on GitHub with none. Tests hand in their own.
    @ObservationIgnored var hasMachine: @MainActor () -> Bool = { GitStore.hasMachine }
    /// Where a pull request goes when there is no machine; tests catch it.
    @ObservationIgnored var openOnGitHub: @MainActor (URL) -> Void = { url in
        if !HookServer.isTestHost { NSWorkspace.shared.open(url) }
    }

    enum Ritual: String, Identifiable, Sendable {
        case planning, shutdown
        var id: String { rawValue }
    }

    /// A ticket to show in the inspector.
    var openTask: UUID? = nil
    /// A ticket shown as its full page, in place of the board.
    var pageTask: UUID? = nil
    /// The ritual shown in place of the board's band and columns, as a mode of Today.
    var ritual: Ritual? = nil
    /// The day the ritual is about, stamped as it opens (`open`): one finished
    /// after midnight still marks that day, and its steps read that day.
    private(set) var ritualDay: String? = nil
    /// Each ritual's step, kept when you leave: opening it again comes back to it
    /// the same day. Cleared when it is finished, or when it opens on another day.
    var ritualStep: [Ritual: Int] = [:]
    /// The day the kept steps belong to.
    private var stepsDay: String? = nil
    /// The board's two bands: every task by stage, the days.
    enum Band: String, Sendable { case board, today }
    /// Board or Today.
    var band: Band = .board
    /// Today shown (the band's F, the notch's Today); off goes back to the board.
    var today: Bool {
        get { band == .today }
        set { band = newValue ? .today : .board }
    }
    /// The Inbox's chip: a source (`InboxMachine.Source`), Slack's or Teams', or All.
    var inboxTab: String = Inbox.allTab
    /// What a drag picked up: a card or a template. Set by every drag that can
    /// reach Today's timeline (so a cancelled one is overwritten by the next),
    /// cleared by a drop; the timeline's preview takes its title and length.
    enum Drag: Equatable { case task(UUID), template(UUID) }
    var dragging: Drag? = nil
    /// Bumped each time something asks for the window.
    private(set) var asks = 0
    /// Bumped by `/`: the sidebar's search takes the cursor.
    private(set) var searchAsks = 0

    /// Bumped each time something asks for the Inbox: the window up switches to its mode.
    private(set) var inboxAsks = 0
    /// The Inbox asked for and not yet shown, as `gitPending` is for Git.
    private(set) var inboxPending = false

    /// Whether the Inbox was asked for since the window last looked; cleared as it is read.
    func takeInbox() -> Bool {
        defer { inboxPending = false }
        return inboxPending
    }

    /// Bumped each time something asks for Git: the window up switches to it.
    private(set) var gitAsks = 0
    /// Git asked for and not yet shown: the window reads it as it appears
    /// (a closed window is built afresh, on the board) as well as on
    /// `gitAsks`, and takes it (`takeGit`). Anything asking for the board
    /// after clears it, as `openTask` decides the board.
    private(set) var gitPending = false

    /// Whether Git was asked for since the window last looked; cleared as it is read.
    func takeGit() -> Bool {
        defer { gitPending = false }
        return gitPending
    }

    /// Bumped each time something asks for Jira: the window up switches to it.
    private(set) var jiraAsks = 0
    /// Jira asked for and not yet shown, as `gitPending` is for Git: read as
    /// the window appears and on `jiraAsks`, taken once (`takeJira`).
    private(set) var jiraPending = false

    /// Whether Jira was asked for since the window last looked; cleared as it is read.
    func takeJira() -> Bool {
        defer { jiraPending = false }
        return jiraPending
    }

    /// Jira's mode, from the board, the notch or a link: the issue, when one
    /// is named, picked in a view that holds it (or looked up in Jira).
    func showJira(issue key: String? = nil) {
        if let key { jira.show(key: key) }
        pageTask = nil
        gitPending = false
        machinePending = false
        inboxPending = false
        jiraPending = true
        jiraAsks += 1
        WindowOpener.openBoard()
    }

    /// Bumped each time something asks for Machine mode: the window up switches to it.
    private(set) var machineAsks = 0
    /// Machine mode asked for and not yet shown, as `gitPending` is for Git.
    private(set) var machinePending = false
    /// The view it was asked for on, taken once by the mode (`takeMachineView`).
    private(set) var machineView: MachineView? = nil

    /// Whether Machine mode was asked for since the window last looked; cleared as it is read.
    func takeMachine() -> Bool {
        defer { machinePending = false }
        return machinePending
    }

    func takeMachineView() -> MachineView? {
        defer { machineView = nil }
        return machineView
    }

    /// The window, on Machine mode, on a view when one is named: from a key, a command or the notch.
    func showMachine(_ view: MachineView? = nil) {
        pageTask = nil
        gitPending = false
        jiraPending = false
        machineView = view
        inboxPending = false
        machinePending = true
        machineAsks += 1
        WindowOpener.openBoard()
    }

    func focusSearch() { searchAsks += 1 }

    /// A pull request in Git, picked, from the board, a card or the notch.
    /// False when the GitHub poll has not read it (the caller opens it on GitHub).
    @discardableResult
    func show(pullRequest url: URL) -> Bool {
        guard hasMachine(), git.show(url: url) else { return false }
        pageTask = nil
        askGit()
        WindowOpener.openBoard()
        return true
    }

    /// Git's inbox, from the notch's Up next: a view, and a pull request in it picked.
    func showGit(_ view: GitView = .needsYou, pick url: URL? = nil) {
        // No machine: the pull request on GitHub, or nothing.
        guard hasMachine() else {
            if let url { openOnGitHub(url) }
            return
        }
        git.view = view
        if let url { git.show(url: url) }
        pageTask = nil
        askGit()
    }

    /// A pull request's link from the board (a ticket's band, its page, its
    /// cell): in Git, where its checks, review and actions are; on GitHub
    /// only when the poll has not read it.
    func open(pullRequest url: URL) {
        if !show(pullRequest: url) { openOnGitHub(url) }
    }

    private func askGit() {
        jiraPending = false
        machinePending = false
        inboxPending = false
        gitPending = true
        gitAsks += 1
        WindowOpener.openBoard()
    }

    func show(task: UUID) {
        openTask = task
        gitPending = false
        jiraPending = false
        machinePending = false
        inboxPending = false
        asks += 1
        WindowOpener.openBoard()
    }

    /// Shows a ritual for `today`, in the window already up: the day is
    /// stamped, and a step kept from another day starts over.
    func open(_ ritual: Ritual, today: String) {
        if stepsDay != today { ritualStep = [:]; stepsDay = today }
        ritualDay = today
        pageTask = nil
        self.ritual = ritual
    }

    /// The day a ritual shown is about: the day it opened on, else `today`.
    func day(of ritual: Ritual?, today: String) -> String { ritual != nil ? ritualDay ?? today : today }

    /// From the notch, the menu bar or ⌘⇧P: the ritual, on the board, in front
    /// of whatever the window showed (a task's page, Sessions).
    func start(_ ritual: Ritual, today: String? = nil) {
        open(ritual, today: today ?? board.today)
        gitPending = false
        jiraPending = false
        machinePending = false
        inboxPending = false
        asks += 1
        WindowOpener.openBoard()
    }

    /// The Inbox mode, in front of a task's page, a ritual or Sessions: from the notch's Up next, the sidebar's old view, or a tab.
    func showInbox(tab: String? = nil, sendingBack: UUID? = nil) {
        pageTask = nil
        ritual = nil
        if let tab { inboxTab = tab }
        inboxSendBack = sendingBack
        gitPending = false
        jiraPending = false
        machinePending = false
        inboxPending = true
        inboxAsks += 1
        WindowOpener.openBoard()
    }

    /// The window's Inbox on the machine's digest.
    func showDigest() {
        showInbox(tab: Inbox.allTab)
        inboxDigest = true
    }

    /// The Inbox shows the digest in place of its list.
    var inboxDigest = false

    /// The notch's Send back…: the plan whose Send back… the window's Inbox
    /// puts up, asking why before anything goes. Taken once by the Inbox.
    var inboxSendBack: UUID? = nil

    /// A session asked for from the notch (its window id, or a terminal's
    /// `claude_<id>`), taken once by the window's Sessions.
    private(set) var sessionPick: String? = nil
    private(set) var sessionAsks = 0

    /// The window, on Sessions, on that session: the notch's Open session.
    func show(session: String) {
        sessionPick = session
        sessionAsks += 1
        WindowOpener.openBoard()
    }

    /// The session asked for, once.
    func takeSession() -> String? {
        defer { sessionPick = nil }
        return sessionPick
    }

    /// A new session asked for from the notch's chat: its folder and the
    /// words for the composer, taken once by the window's Sessions. Only put
    /// in the composer: nothing starts until the user sends it.
    private(set) var composePick: (text: String, folder: URL)? = nil
    private(set) var composeAsks = 0

    /// The window, on a new session in `folder`, its composer holding `text`.
    func compose(_ text: String, in folder: URL) {
        composePick = (text, folder)
        composeAsks += 1
        WindowOpener.openBoard()
    }

    /// The new session asked for, once.
    func takeCompose() -> (text: String, folder: URL)? {
        defer { composePick = nil }
        return composePick
    }

    /// Today, on the board, in front of a task's page or Sessions; a ritual
    /// open stays (it is a mode of Today).
    func showToday() {
        pageTask = nil
        today = true
        gitPending = false
        jiraPending = false
        machinePending = false
        inboxPending = false
        asks += 1
        WindowOpener.openBoard()
    }
}

/// Opens Luna's window on the board, the way ⌘⇧B opens it.
@MainActor
enum WindowOpener {
    /// Set by `AppDelegate`: how Luna's window is put up.
    static var open: (() -> Void)? = nil

    /// Never in the test host: a test asks the navigator, no window opens.
    static func openBoard() {
        guard !HookServer.isTestHost else { return }
        open?()
    }
}
