import AppKit
import LunaDesign
import CoreGraphics
import BuddyEngine

/// What holds scenes back right now.
struct SceneGuards: Equatable {
    var focus = false
    var approval = false
    var sharing = false
    var fullScreen = false
    var typing = false
    /// The lid is closed with nothing plugged in: nowhere to play.
    var noScreen = false
    /// The desktop these were read from, when it was looked at: a scene
    /// starting on this answer plays on it instead of reading it again.
    var world: SceneWorld?

    /// Why nothing may come out at all, if anything: these hold a scene back.
    var held: String? {
        focus ? "a focus session" : approval ? "a pending approval" : sharing ? "screen sharing" : noScreen ? "no screen" : nil
    }
    /// Why a desktop scene has to play inside the island instead, if anything.
    var inside: String? { fullScreen ? "a full-screen app" : typing ? "typing" : nil }
}

extension SceneTriggers.Stage {
    /// What the director is doing, and how to tell it.
    init(director: SceneDirector) {
        self.init(
            playing: { director.isPlaying ? director.stage?.kind : nil },
            play: { director.play($0, on: $1, world: $2) },
            playIdle: { s in
                let idle = IslandGeometry.idleStage()
                director.play(s, stage: idle.stage, home: idle.home)
            },
            sendHome: { director.sendHome() },
            stopNow: { director.stopNow() })
    }
}

/// Decides when a scene plays and where: now and then while idle, when
/// something worth saying happens, and on demand. Nothing comes out during a
/// focus session, over an approval or a question, or while the screen is
/// shared; over a full-screen app or while typing, scenes play inside the
/// island instead. Ported from `Director` in scenes.js.
@MainActor
final class SceneTriggers {
    static let shared = SceneTriggers(enabled: !HookServer.isTestHost)

    /// What the director is doing, and how to tell it.
    @MainActor
    struct Stage {
        var playing: () -> SceneStageKind?
        var play: (SceneDefinition, SceneStageKind, SceneWorld?) -> Void
        var playIdle: (SceneDefinition) -> Void
        var sendHome: () -> Void
        var stopNow: () -> Void
    }

    private let enabled: Bool
    /// Off in tests, which call `randomDue`, `idleDue` and `check` by hand.
    private let timers: Bool
    private let state: IslandState
    private let director: SceneDirector
    private let pomodoro: PomodoroEngine
    private let hook: HookServer
    var stage: Stage
    var guards: () -> SceneGuards
    var settings: () -> BuddySettings
    var now: () -> Date = { Date() }
    var calendar: () -> Calendar = { .current }
    var buddy: () -> BuddyID
    /// When the morning hello was last said: kept across launches.
    var lastMorning: () -> Date? = { UserDefaults.standard.object(forKey: "sceneMorningHello") as? Date }
    var setLastMorning: (Date) -> Void = { UserDefaults.standard.set($0, forKey: "sceneMorningHello") }

    /// Events waiting for whatever holds scenes back to let go.
    private(set) var queue: [(event: SceneEvent, answered: @MainActor (String) -> Void)] = []
    private(set) var nextRandomAt: Date?
    /// What is playing: an event is never cut short by another scene.
    private(set) var playingKind: Kind?
    /// The event playing, until it is answered: sent home before that, it waits its turn again.
    private var current: (event: SceneEvent, answered: @MainActor (String) -> Void)?
    private var turns: [String: (started: Date, prompt: String?)] = [:]

    enum Kind { case random, event, onDemand, idle }

    private var randomTimer: Timer?
    private var pollTimer: Timer?
    private var idleTimer: Timer?

    init(enabled: Bool, timers: Bool = true, state: IslandState = .shared, director: SceneDirector = .shared,
         pomodoro: PomodoroEngine = .shared, hook: HookServer = .shared) {
        self.enabled = enabled
        self.timers = timers
        self.state = state
        self.director = director
        self.pomodoro = pomodoro
        self.hook = hook
        stage = Stage(director: director)
        guards = { SceneTriggers.liveGuards(state: state, pomodoro: pomodoro, director: director) }
        settings = { state.buddySettings }
        buddy = { state.buddySettings.buddy }
    }

    /// Starts the random schedule and listens for the director finishing.
    func start() {
        guard enabled else { return }
        director.onFinish = { [weak self] _ in self?.finished() }
        schedule()
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.morning() }
            }
        }
        DistributedNotificationCenter.default().addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.morning() }
        }
        morning()
        #if DEBUG
        // `-LunaPlayScene peek` (or `event.github`, `island.read`) plays a scene
        // shortly after launch, to look at one without clicking through Settings.
        if let id = UserDefaults.standard.string(forKey: "LunaPlayScene") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { MainActor.assumeIsolated { self.playForDebugging(id) } }
        }
        #endif
    }

    #if DEBUG
    func playForDebugging(_ id: String) {
        let c = buddy()
        if id.hasPrefix("event."), let kind = SceneEventKind(rawValue: String(id.dropFirst(6))) {
            tryScene(SceneLibrary.event(kind.sample))
        } else if id.hasPrefix("island."), let s = SceneLibrary.island(for: c).first(where: { $0.id == id.dropFirst(7) }) {
            tryScene(SceneLibrary.visit(s), inIsland: true)
        } else if let s = SceneLibrary.desktop(for: c).first(where: { $0.id == id }) {
            tryScene(s)
        }
    }
    #endif

    // MARK: Random

    /// The next random scene, somewhere in the frequency's interval; none when off.
    func schedule() {
        randomTimer?.invalidate(); randomTimer = nil
        guard let r = settings().sceneFrequency.interval else { nextRandomAt = nil; return }
        let wait = TimeInterval.random(in: r)
        nextRandomAt = now().addingTimeInterval(wait)
        guard enabled, timers else { return }
        let t = Timer(timeInterval: wait, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.randomDue() } }
        t.tolerance = Self.tolerance(for: wait)
        RunLoop.main.add(t, forMode: .common)
        randomTimer = t
    }

    /// How late a one-shot timer may fire, so the system can wake the Mac
    /// once for several: a tenth of its wait, a minute at most. A random
    /// scene minutes away is no worse a minute later, and idle life after
    /// three seconds or three and a third reads the same.
    nonisolated static func tolerance(for wait: TimeInterval) -> TimeInterval { min(60, wait * 0.1) }

    /// Time for a random scene: skipped while something holds scenes back.
    func randomDue() {
        defer { schedule() }
        guard settings().sceneFrequency != .off, stage.playing() == nil, queue.isEmpty else { return }
        let g = guards()
        guard g.held == nil, let s = SceneLibrary.desktop(for: buddy()).randomElement() else { return }
        playingKind = .random
        note("random: \(s.label)\(g.inside.map { " — in the island (\($0))" } ?? "")")
        stage.play(s, g.inside == nil ? .desktop : .island, g.world)
        watch()
    }

    // MARK: On demand

    /// Settings → Buddy → Try: plays now, unless something holds scenes
    /// back. Returns why not, if it cannot.
    @discardableResult
    func tryScene(_ s: SceneDefinition, inIsland: Bool = false) -> String? {
        let g = guards()
        if let held = g.held { return "Not now — \(held)." }
        if playingKind == .event { return "Busy bringing a message." }
        if stage.playing() != nil { stage.stopNow() }
        playingKind = .onDemand
        note("try \(s.label)\(g.inside.map { " — in the island (\($0))" } ?? "")")
        stage.play(s, inIsland || g.inside != nil ? .island : .desktop, g.world)
        watch()
        return nil
    }

    // MARK: Events

    /// Plays an event scene now, or holds it until nothing holds scenes back.
    /// False when event scenes are off: the caller says it its usual way.
    @discardableResult
    func event(_ ev: SceneEvent, answered: @escaping @MainActor (String) -> Void = { _ in }) -> Bool {
        guard enabled, settings().eventScenes else { return false }
        let g = guards()
        if g.held != nil || playingKind == .event {
            queue.removeAll { $0.event.id == ev.id }
            queue.append((ev, answered))
            watch()
            return true
        }
        if stage.playing() != nil { stage.stopNow() }
        playEvent(ev, answered, g)
        return true
    }

    private func playEvent(_ ev: SceneEvent, _ answered: @escaping @MainActor (String) -> Void, _ g: SceneGuards) {
        playingKind = .event
        current = (ev, answered)
        note("\(ev.label) — \(g.inside.map { "in the island (\($0))" } ?? "on the desktop")")
        stage.play(SceneLibrary.event(ev, answered: { [weak self] choice in self?.current = nil; self?.note("\(ev.label): \(choice)"); answered(choice) }),
                   g.inside == nil ? .desktop : .island, g.world)
        watch()
    }

    /// The first time the Mac is used in a morning, once a day.
    func morning() {
        let t = now(), cal = calendar(), hour = cal.component(.hour, from: t)
        guard (5..<12).contains(hour), !(lastMorning().map { cal.isDate($0, inSameDayAs: t) } ?? false) else { return }
        guard event(Self.morningEvent(state.githubSnapshot), answered: { choice in
            if choice == "Show me" { NotificationCenter.default.post(name: .hookExpand, object: IslandView.overview) }
        }) else { return }
        setLastMorning(t)
    }

    static func morningEvent(_ github: GitHubSnapshot?) -> SceneEvent {
        // Git's Review requested: your own PR asked of your team isn't yours to review.
        let r = github.map { GitInbox.reviewRequested($0).count } ?? 0
        guard let g = github, r + g.failing.count > 0 else {
            return SceneEventKind.morning.event(text: "Good morning! Nothing is waiting on you yet.", actions: ["Hi!", "Later"])
        }
        let f = g.failing.count
        var parts: [String] = []
        if r > 0 { parts.append(r == 1 ? "1 review" : "\(r) reviews") }
        if f > 0 { parts.append(f == 1 ? "1 failing check" : "\(f) failing checks") }
        let verb = r + f == 1 ? "is" : "are"
        return SceneEventKind.morning.event(text: "Morning! \(parts.joined(separator: " and ")) \(verb) waiting.")
    }

    /// A Claude Code turn began.
    func turnStarted(session: String, prompt: String?) {
        let line = prompt?.split(whereSeparator: \.isNewline).first.map { String($0.prefix(60)) }
        turns[session] = (now(), line?.isEmpty == false ? line : nil)
    }

    /// A Claude Code turn ended: a long one is worth coming out to say so.
    /// True when a scene took it, so the island stays quiet.
    @discardableResult
    func turnFinished(session: String, terminal: String?) -> Bool {
        guard let turn = turns.removeValue(forKey: session) else { return false }
        let minutes = Int(now().timeIntervalSince(turn.started) / 60)
        guard minutes >= Self.longTurnMinutes else { return false }
        let what = turn.prompt.map { "“\($0)”" } ?? "the task"
        return event(SceneEventKind.taskDone.event(text: "Finished \(what) in \(minutes) min.")) { choice in
            guard choice == "Open session", let id = terminal,
                  let app = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == id }) else { return }
            app.activate()
        }
    }

    /// How long a turn has to run to be worth a scene.
    static let longTurnMinutes = 5

    /// A focus session ended. True when a scene took it.
    @discardableResult
    func focusEnded(minutes: Int, breakMinutes: Int, breakRunning: Bool) -> Bool {
        let text = "\(minutes) minutes of focus, done. Stretch for \(breakMinutes)?"
        let ev = SceneEventKind.focusBreak.event(text: text, actions: breakRunning ? ["Stretch", "Skip break"] : ["Start break", "Skip"])
        return event(ev) { [pomodoro] choice in
            if choice == "Start break" { pomodoro.start() } else if choice == "Skip break" { pomodoro.stop() }
        }
    }

    /// GitHub has something to say. True when a scene took it.
    @discardableResult
    func github(_ message: String, count: Int?) -> Bool {
        event(SceneEventKind.github.event(text: message, count: count)) { choice in
            if choice == "Review" { NotificationCenter.default.post(name: .hookExpand, object: IslandView.inbox) }
        }
    }

    // MARK: Island idle life

    /// The island opened or changed what it shows: after a few quiet seconds
    /// with nothing to show, the buddy gets on with something small.
    func islandChanged(mode: IslandMode, view: IslandView) {
        idleTimer?.invalidate(); idleTimer = nil
        let idle = mode == .expanded && view == .empty
        if !idle, playingKind == .idle { stage.stopNow(); playingKind = nil }
        guard idle, enabled, timers, settings().sceneFrequency != .off, stage.playing() == nil else { return }
        let t = Timer(timeInterval: 3, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.idleDue() } }
        t.tolerance = Self.tolerance(for: 3)
        RunLoop.main.add(t, forMode: .common)
        idleTimer = t
    }

    func idleDue() {
        guard stage.playing() == nil, guards().held == nil else { return }
        playingKind = .idle
        stage.playIdle(SceneLibrary.idleLife)
        watch()
    }

    // MARK: Watching

    /// While a scene plays or an event waits, checks the guards: at the pace
    /// `pollInterval` gives, set again whenever a scene starts or ends.
    private func watch() {
        guard enabled, timers else { return }
        let every = Self.pollInterval(playing: stage.playing() != nil)
        if let t = pollTimer, t.timeInterval == every { return }
        pollTimer?.invalidate()
        let t = Timer(timeInterval: every, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.check() } }
        t.tolerance = every * 0.2
        RunLoop.main.add(t, forMode: .common)
        pollTimer = t
    }

    /// How often the guards are checked. A scene that is out has to leave
    /// promptly, so twice a second; an event that only waits its turn can
    /// wait two seconds more, and its wait may last a whole focus session.
    nonisolated static func pollInterval(playing: Bool) -> TimeInterval { playing ? 0.5 : 2 }

    /// Screen sharing: gone at once. Focus or an approval: home. A full-screen
    /// app or typing: a desktop scene goes home. Then a held event, if free.
    func check() {
        let g = guards()
        if let kind = stage.playing() {
            let why = g.sharing ? "screen sharing" : g.held ?? (kind == .desktop ? g.inside : nil)
            if let why {
                note("back home: \(why)")
                // An unanswered message waits its turn again: later, or in the island.
                if let c = current { queue.insert(c, at: 0); current = nil }
                if g.sharing { stage.stopNow() } else { stage.sendHome() }
            }
        } else if !queue.isEmpty, g.held == nil {
            let next = queue.removeFirst()
            playEvent(next.event, next.answered, g)
        }
        if stage.playing() == nil && queue.isEmpty { pollTimer?.invalidate(); pollTimer = nil } else { watch() }
    }

    /// The director finished a scene, however it ended.
    func finished() {
        let was = playingKind
        playingKind = nil
        current = nil
        if was == .random { schedule() }
        if !queue.isEmpty { check() }
    }

    private func note(_ s: String) { if enabled && timers { hook.log("Scenes: \(s)") } }

    // MARK: The live guards

    static func liveGuards(state: IslandState = .shared, pomodoro: PomodoroEngine = .shared,
                           director: SceneDirector = .shared) -> SceneGuards {
        return guards(focus: pomodoro.isRunning && pomodoro.phase.isFocus,
                      approval: state.pendingApproval != nil || state.pendingQuestion != nil,
                      playing: director.isPlaying)
    }

    /// The guards, from what the app knows and one look at the desktop.
    /// Focus or an approval holds everything back whatever the desktop looks
    /// like, so the look is skipped — unless a scene is out, which a share
    /// takes away at once where focus only sends it home.
    static func guards(focus: Bool, approval: Bool, playing: Bool, hasScreen: Bool = !NSScreen.screens.isEmpty,
                       windows readWindows: () -> [[String: Any]] = { SceneWorldReader.windowInfo() }) -> SceneGuards {
        var g = SceneGuards()
        g.focus = focus
        g.approval = approval
        // Everything below measures against a screen.
        guard hasScreen else { g.noScreen = true; return g }
        if g.held != nil, !playing { return g }
        g.typing = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown) < 2.5
        let windows = readWindows(), world = SceneWorldReader.world(from: windows)
        g.sharing = isSharing(windows)
        g.fullScreen = isFullScreen(world, screen: IslandGeometry.screenRect())
        g.world = world
        return g
    }

    /// Best effort — macOS does not say when the screen is being shared. A
    /// meeting app's floating window (Zoom's share toolbar, Teams' sharing
    /// bar) means a share is on. Owner names and layers only, never titles.
    nonisolated static func isSharing(_ windows: [[String: Any]]) -> Bool {
        windows.contains { w in
            guard let owner = w[kCGWindowOwnerName as String] as? String, sharingApps.contains(owner) else { return false }
            return (w[kCGWindowLayer as String] as? Int ?? 0) > 0
        }
    }

    nonisolated static let sharingApps: Set<String> = ["zoom.us", "Microsoft Teams", "Webex", "Cisco Webex Meetings", "Tuple", "Around", "Pop"]

    /// The frontmost window on the island's screen fills it: a full-screen app.
    nonisolated static func isFullScreen(_ world: SceneWorld, screen: CGRect) -> Bool {
        guard let front = world.windows.first(where: { $0.frame.intersects(screen) }) else { return false }
        return front.frame.insetBy(dx: -1, dy: -1).contains(screen)
    }
}
