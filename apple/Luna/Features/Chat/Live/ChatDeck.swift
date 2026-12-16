import AppKit
import LunaDesign
import Observation
import BuddyEngine

/// The notch's Chat at work: its keys while it shows (1–3, ⌘N, ⏎ on a DO
/// line), the engine menu, and an answer made into work — tickets shown
/// first and kept in Intake only on Keep, a session's composer opened with
/// the text. It decides nothing of its own (`NotchChat` does) and every
/// path is one Luna has: `AssistantService` for a turn, `AskController` for
/// an action, `BoardStore.addTask` for a ticket, the window's composer for a
/// session, which only the user sends.
///
/// Keys come through `IslandWindowController.takeKeys`, only while the chat
/// shows; the field keeps every key the chat does not take.
@MainActor
@Observable
final class ChatDeck {
    static let shared = ChatDeck()

    /// What the deck asks of the island (`IslandWindowController`).
    struct Island {
        var takeKeys: @MainActor (_ handle: @escaping @MainActor (UInt16, NSEvent.ModifierFlags, _ isRepeat: Bool) -> Bool,
                                  _ lost: @escaping @MainActor () -> Void) -> Int
        var releaseKeys: @MainActor (Int) -> Void

        static let none = Island(takeKeys: { _, _ in 0 }, releaseKeys: { _ in })
    }

    /// Tickets from an answer, shown before any is made.
    struct Tickets: Equatable {
        let reply: UUID
        var titles: [String]
        let brief: String
        let project: UUID?
    }

    /// The engine menu is open over the composer (`IslandState.chatEngineMenu`, which sizes the chat).
    var engineMenuOpen: Bool {
        get { state.chatEngineMenu }
        set { state.chatEngineMenu = newValue }
    }
    /// Tickets shown first, waiting for Keep.
    var tickets: Tickets?

    /// The fresh chat's suggestions, as drawn and as 1–3 pick them.
    let suggestionsKept = TrackedValue<[NotchChat.Suggestion]>()
    @ObservationIgnored private var island = Island.none
    @ObservationIgnored private var keys: Int?
    @ObservationIgnored private(set) var showing = false
    @ObservationIgnored private let state: IslandState
    /// Drops a take of Chat's still listening (`AskController.dropTake`).
    @ObservationIgnored private let dropTake: @MainActor () -> Void
    @ObservationIgnored private let assistant: AssistantService
    @ObservationIgnored private let drafts: IslandDrafts
    @ObservationIgnored private let board: BoardStore
    @ObservationIgnored private let folders: ProjectFolders
    @ObservationIgnored private let navigator: BoardNavigator
    @ObservationIgnored private let pomodoro: PomodoroEngine

    init(state: IslandState = .shared, assistant: AssistantService = .shared, ask: AskController = .shared,
         drafts: IslandDrafts = .shared, board: BoardStore = .shared, folders: ProjectFolders = .shared,
         navigator: BoardNavigator = .shared, pomodoro: PomodoroEngine = .shared,
         dropTake: (@MainActor () -> Void)? = nil) {
        self.state = state
        self.assistant = assistant
        self.drafts = drafts
        self.board = board
        self.folders = folders
        self.navigator = navigator
        self.pomodoro = pomodoro
        self.dropTake = dropTake ?? { ask.dropTake() }
    }

    // MARK: - The assistant, for the view

    /// Where the next message would go.
    var nextRoute: AssistantRoute { assistant.nextRoute }
    /// The Chat tab came into view: the on-device model gets ready.
    func prewarm() { assistant.prewarm() }
    /// Sends a typed message; returns when the reply is in.
    func send(_ question: String) async { await assistant.send(question) }
    func askOther() async { await assistant.askOther() }
    func retry(_ id: ChatMessage.ID) async { await assistant.retry(id) }
    /// Who "Ask … ↻" would ask.
    func other(than engine: AssistantEngine) -> AssistantEngine? { assistant.other(than: engine) }
    /// The engine menu's lines.
    func engines(privateCloudSupported: Bool) -> [NotchChat.Engine] { assistant.engines(privateCloudSupported: privateCloudSupported) }
    /// Whether the board offers tickets from an answer (Suggestions on).
    var ticketsOffered: Bool { board.board.settings.aiSuggestions }

    /// Called once, by the island controller.
    func attach(island: Island) { self.island = island }

    /// What the island shows now: the chat takes the keys while it shows.
    /// Leaving it (another tab, the island closed) drops a take still
    /// listening for its field or from its mic: the microphone off, the
    /// words nowhere.
    func islandShows(_ view: IslandView, open: Bool) {
        let shows = open && IslandTab.of(view) == .chat
        if shows, !showing {
            showing = true
            keys = island.takeKeys({ [weak self] code, modifiers, _ in self?.key(code, modifiers) ?? false },
                                   { [weak self] in self?.keysLost() })
            suggestionsKept.armed = true
            contextOnShow()
        } else if !shows, showing {
            showing = false
            engineMenuOpen = false
            if let keys { island.releaseKeys(keys) }
            keys = nil
            suggestionsKept.armed = false
            dropTake()
            contextOnLeave()
        }
    }

    /// Another owner took the keyboard: ours goes back for good, so a key
    /// typed elsewhere is never the chat's.
    private func keysLost() {
        if let keys { island.releaseKeys(keys) }
        keys = nil
    }

    /// The chat came into view: the window it is about is the one in front
    /// now, unless the chat holds what was read, a file, or a window the
    /// buddy was just dropped on (`IslandState.attachContext`). Never in the
    /// test host, which asks no other app.
    private func contextOnShow() {
        #if !APPSTORE
        guard !HookServer.isTestHost else { return }
        state.attachContext(WindowContextCapture.Target(state.lastExternalApp)) { await WindowContextCapture.captureNamed($0) }
        #endif
    }

    /// The chat left the island: a window named only is forgotten
    /// (`NotchChat.keptOnLeave`), so the next opening does not read an app
    /// that is no longer the one in front.
    private func contextOnLeave() {
        guard !HookServer.isTestHost else { return }
        let kept = NotchChat.keptOnLeave(state.promptContext)
        guard kept != state.promptContext else { return }
        state.promptContext = kept
        state.windowTextNote = nil
    }

    /// A key while the chat shows: whether it is taken (`NotchChat.key`).
    /// None once the chat has gone or another owner took the keyboard.
    func key(_ code: UInt16, _ modifiers: NSEvent.ModifierFlags) -> Bool {
        guard showing, keys != nil else { return false }
        let mods = modifiers.intersection([.command, .option, .control, .shift])
        let route = assistant.nextRoute
        let suggestions = suggestions(route: route)
        guard let key = NotchChat.key(code: code, command: mods == .command, otherModifiers: !mods.subtracting(.command).isEmpty,
                                      draftEmpty: drafts.chat.trimmingCharacters(in: .whitespaces).isEmpty,
                                      suggestions: suggestions.count, hasHistory: !state.chatHistory.isEmpty,
                                      offer: lastOffer != nil, canAnswer: route.engine != nil)
        else { return false }
        switch key {
        case .pick(let i): pick(suggestions[i])
        case .newChat: state.newChat()
        case .showMe: if let offer = lastOffer { show(offer) }
        }
        return true
    }

    // MARK: - Asking

    /// A suggestion, picked: sent as typed, a question for the chat
    /// (Luna Actions need not read it), tagged with what of Luna it asks.
    func pick(_ s: NotchChat.Suggestion) {
        guard !state.chatWaiting, assistant.nextRoute.engine != nil else { return }
        Task { await assistant.send(s.text, routeActions: false, about: s.topic) }
    }

    /// The DO line still waiting under the conversation: the last message.
    var lastOffer: NotchChat.Offer? {
        guard let last = state.chatHistory.last, last.role == .assistant else { return nil }
        return last.offer
    }

    /// Show me: the words to Luna Actions, which show before they move anything.
    func show(_ offer: NotchChat.Offer) {
        Task { await assistant.show(offer) }
    }

    /// The engine picked in the menu, onto the router's preference.
    func pickEngine(_ id: String) {
        engineMenuOpen = false
        guard let pick = NotchChat.pick(id, privateCloudOn: state.usePrivateCloud) else { return }
        state.assistantEngine = pick.preference
        state.usePrivateCloud = pick.privateCloudOn
    }

    // MARK: - Into work

    /// The projects the conversation may be about, with their folders here.
    func projects() -> [NotchChat.Project] {
        board.board.projects.map {
            NotchChat.Project(id: $0.id, name: $0.name, folderName: folders.folder(of: $0.id)?.lastPathComponent)
        }
    }

    /// The project a reply is about: named in the question, the reply or the
    /// window's chip, else the folder a session of yours works in.
    func project(question: String, reply: String) -> NotchChat.Project? {
        let chip = NotchChat.chip(context: state.promptContext, frontApp: state.lastExternalApp?.localizedName)?.label ?? ""
        let all = projects()
        return NotchChat.project(in: all, hints: [question, reply, chip])
            ?? NotchChat.project(in: all, hints: state.tasks.compactMap { $0.sessionCwd.map { URL(fileURLWithPath: $0).lastPathComponent } })
    }

    /// + Make N tickets: shown first, nothing made yet.
    func proposeTickets(reply: ChatMessage, question: String) {
        let titles = NotchChat.tickets(from: reply.content)
        guard !titles.isEmpty else { return }
        tickets = Tickets(reply: reply.id, titles: titles, brief: NotchChat.ticketBrief(question: question, reply: reply.content),
                          project: project(question: question, reply: reply.content)?.id)
    }

    /// Keep: each ticket in Intake, through the board's one add path.
    func keepTickets(store: BoardStore = .shared) {
        guard let t = tickets else { return }
        for title in t.titles { store.addTask(title: title, brief: t.brief, project: t.project, source: .board) }
        tickets = nil
    }

    func dropTickets() { tickets = nil }

    /// Ask a session in the project: the window's composer for a new session
    /// in its folder, holding the text. Nothing starts until the user sends it.
    func askSession(in project: NotchChat.Project, question: String, reply: String) {
        guard let folder = folders.folder(of: project.id) else { return }
        navigator.compose(NotchChat.sessionText(question: question, reply: reply), in: folder)
    }

    /// The reply's words on the pasteboard.
    func copy(_ text: String) {
        guard !HookServer.isTestHost else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    // MARK: - What the suggestions are drawn from

    /// The fresh chat's three, worked out once and kept until something they
    /// are drawn from changes, or the next event comes within two hours:
    /// the chat's body runs on every key typed, and each run built the
    /// Inbox's queue again. `route` is where the next message would go.
    func suggestions(route: AssistantRoute, now: Date = Date()) -> [NotchChat.Suggestion] {
        suggestionsKept.value(now: now) {
            let f = facts(now: now, route: route)
            return (NotchChat.suggestions(f), Self.suggestionsChange(after: now, nextEventMinutes: f.nextEventMinutes))
        }
    }

    /// When the clock alone changes the suggestions: the next event coming
    /// within two hours, or starting.
    nonisolated static func suggestionsChange(after now: Date, nextEventMinutes m: Double?) -> Date? {
        guard let m else { return nil }
        return now.addingTimeInterval((m > 120 ? m - 120 : m) * 60)
    }

    /// Luna's own state, as the island shows it, and what "this" would read.
    func facts(now: Date = Date(), route: AssistantRoute? = nil) -> NotchChat.Facts {
        var f = NotchChat.Facts()
        f.needsYou = state.needsYou().count
        f.working = state.tasks.first { [.working, .thinking, .searching].contains($0.state) }?.name
        f.nextEventMinutes = CalendarService.comingUp(state.calendarEvents, now: now).first
            .map { max(0, $0.startDate.timeIntervalSince(now) / 60) }
        f.pullRequests = state.githubSnapshot?.myPullRequests.count ?? 0
        f.focusRunning = pomodoro.isRunning && pomodoro.phase.isFocus
        f.thing = thing()
        if let next = route?.engine {
            f.statusAnswers = next.isApple
            let fallsBack = NotchChat.fallsBack(next, preference: state.assistantEngine)
            #if APPSTORE
            let canRead = false
            #else
            let canRead = true
            #endif
            if case .file = state.promptContext {} else { f.thisReads = canRead && !fallsBack }
        }
        return f
    }

    /// What is in front for "this": the context's window or file, else the app in front.
    func thing() -> NotchChat.Thing? {
        switch state.promptContext {
        case let .window(_, title, url, _): return NotchChat.thing(isBrowser: url != nil, title: title)
        case .file: return .file
        case nil:
            guard let app = state.lastExternalApp else { return nil }
            return NotchChat.thing(isBrowser: app.bundleIdentifier.map(WindowContextCapture.browserIDs.contains) ?? false, title: "")
        }
    }
}

/// A value worked out once and kept until something it read changes —
/// Observation tells — or the clock passes the moment it gave (`until`).
/// Reading it is observed, so a view drawing it draws again when it is
/// worked out anew, and only then. While `armed`, that moment wakes it once
/// (a one-shot, never a poll).
@MainActor
@Observable
final class TrackedValue<Value> {
    @ObservationIgnored private var kept: (value: Value, until: Date?)?
    /// Bumped when the value is to be worked out anew: what a view observes.
    private var generation = 0
    /// How many times it was worked out, for the tests.
    @ObservationIgnored private(set) var computed = 0
    @ObservationIgnored private var wake: Task<Void, Never>?
    /// While the view drawing it shows: its `until` wakes it.
    @ObservationIgnored var armed = false {
        didSet {
            guard armed != oldValue else { return }
            if armed { arm() } else { wake?.cancel(); wake = nil }
        }
    }

    init() {}

    func value(now: Date = Date(), _ make: () -> (Value, until: Date?)) -> Value {
        _ = generation
        if let kept, kept.until.map({ now < $0 }) ?? true { return kept.value }
        let made = withObservationTracking(make) { [weak self] in
            // Told as the source is about to change, on its own actor.
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.invalidate() }
            } else {
                Task { @MainActor in self?.invalidate() }
            }
        }
        computed += 1
        kept = (value: made.0, until: made.1)
        arm()
        return made.0
    }

    /// Worked out anew at its next reading.
    func invalidate() {
        guard kept != nil else { return }
        kept = nil
        wake?.cancel()
        wake = nil
        generation &+= 1
    }

    private func arm() {
        wake?.cancel()
        wake = nil
        guard armed, let until = kept?.until else { return }
        wake = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(max(0, until.timeIntervalSinceNow)))
            guard !Task.isCancelled else { return }
            self?.invalidate()
        }
    }
}
