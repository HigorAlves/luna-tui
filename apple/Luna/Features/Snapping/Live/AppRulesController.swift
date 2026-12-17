import AppKit
import CoreGraphics

/// App rules, live: a ruled app's new window goes where its rule says, once.
///
/// Only apps with a rule are followed — one observer each for its windows
/// being created, while it runs, and the workspace for apps launching and
/// quitting while there is any rule. No rule, no observer: nothing runs.
/// `update()` follows the rules as they are, when they change. An observer
/// macOS refuses — an app still launching — is asked for again a few
/// times, a little longer apart each (`retries`), then left until the next
/// `update()` or launch.
///
/// Only ordinary windows (`AXStandardWindow`) are placed, never a sheet, a
/// panel or a dialog. A new window is left to open first: it is placed once
/// its frame has read the same for two checks 150 ms apart with no mouse
/// button down, or after 1.5 s all the same — unless a button is still down
/// then, when it is the user's to put down and never moved. It goes
/// through `SnapController.apply(frame:to:display:)` — not the coordinator,
/// so a rule's move offers no Fill the rest — and is remembered, by its
/// window number and its element, so it is never moved again: the user can
/// put it somewhere else. A window a desk put back is remembered too
/// (`placedElsewhere`): the desk's place stands, the rule does not move it.
///
/// Apps are known by bundle ID and windows by number and frame; no title is
/// read. Every input is injected, so a test runs it on `FakeWindowWatch`.
@MainActor
final class AppRulesController {

    typealias Apply = @MainActor (GridFrame, DraggedWindow, Int?) -> SnapController.Outcome

    /// Checks of a new window's frame, this far apart...
    static let checkEvery: Duration = .milliseconds(150)
    /// ...until it reads the same this many times in a row...
    static let settledChecks = 2
    /// ...or this many checks have been made: 1.5 s.
    static let maxChecks = 10

    /// A running app with a rule, while it is followed.
    private final class Followed {
        let pid: pid_t
        let bundleId: String
        /// Its observer; nil while macOS refuses one.
        var token: (any WatchToken)?
        /// Its first window since launch has come: an app running before
        /// it was followed had it long ago.
        var sawFirstWindow: Bool
        /// Launched while followed: a window open by the time its observer
        /// takes is as new as the app.
        let launchedNow: Bool
        /// Asking macOS again for a refused observer, while it does.
        var retry: Task<Void, Never>?

        init(pid: pid_t, bundleId: String, token: (any WatchToken)?, sawFirstWindow: Bool, launchedNow: Bool) {
            self.pid = pid
            self.bundleId = bundleId
            self.token = token
            self.sawFirstWindow = sawFirstWindow
            self.launchedNow = launchedNow
        }
    }

    /// An app just launched often refuses an observer — its Accessibility is
    /// not up yet — so it is asked again after each of these, then not until
    /// the rules are next followed (`update()`) or it launches again.
    static let retries: [Duration] = [.milliseconds(250), .milliseconds(500), .seconds(1), .seconds(2)]

    /// A window a rule has placed, or is waiting to: never placed again.
    /// Holds its Accessibility element, so a `final class` kept in an array
    /// (CLAUDE.md, Snapping).
    private final class Placed {
        let pid: pid_t
        let element: AnyObject
        /// Its window number, once its frame has settled and it is found.
        var number: CGWindowID?
        /// A desk put it back where it goes: not for the rule to move.
        var byDesk = false

        init(pid: pid_t, element: AnyObject) {
            self.pid = pid
            self.element = element
        }
    }

    private let rules: @MainActor () -> [AppRule]
    private let active: @MainActor () -> Bool
    private let watch: any WindowWatch
    private let displayNames: @MainActor () -> [String]
    private let apply: Apply
    private let sleep: @MainActor (Duration) async -> Void
    /// Whether a mouse button is down: a window is never moved from under it.
    private let mouseDown: @MainActor () -> Bool

    private var followed: [Followed] = []
    private var placed: [Placed] = []
    private var apps: (any WatchToken)?
    /// The windows waiting for their frame to settle, by a running count.
    private var waiting: [Int: Task<Void, Never>] = [:]
    private var count = 0

    init(rules: @escaping @MainActor () -> [AppRule],
         active: @escaping @MainActor () -> Bool,
         watch: any WindowWatch,
         displayNames: @escaping @MainActor () -> [String],
         apply: @escaping Apply,
         sleep: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) },
         mouseDown: @escaping @MainActor () -> Bool = { NSEvent.pressedMouseButtons != 0 }) {
        self.rules = rules
        self.active = active
        self.watch = watch
        self.displayNames = displayNames
        self.apply = apply
        self.sleep = sleep
        self.mouseDown = mouseDown
    }

    // MARK: - What is followed

    /// Follows exactly the running apps the rules name, and the workspace
    /// while there is any rule; nothing at all while snapping is off or not
    /// permitted. Called at start and whenever the rules change.
    func update() {
        let ruled = active() ? Set(rules().map(\.bundleId)) : []
        for app in followed where !ruled.contains(app.bundleId) { unfollow(app.pid) }
        guard !ruled.isEmpty else {
            apps?.invalidate()
            apps = nil
            return
        }
        if apps == nil {
            apps = watch.observeApps(launched: { [weak self] app in self?.launched(app) },
                                     terminated: { [weak self] pid in self?.unfollow(pid) })
        }
        for app in watch.runningApps() {
            guard let bundle = app.bundleId, ruled.contains(bundle),
                  !followed.contains(where: { $0.pid == app.pid }) else { continue }
            follow(app.pid, bundle, launchedNow: false)
        }
        // One refused before, and no longer being asked again: once more.
        for app in followed where app.token == nil && app.retry == nil {
            app.token = observe(app.pid)
            if app.token == nil { retry(app) }
        }
    }

    /// Stops following anything.
    func stop() {
        for app in followed { unfollow(app.pid) }
        apps?.invalidate()
        apps = nil
    }

    private func launched(_ app: RunningApp) {
        guard active(), let bundle = app.bundleId, rules().contains(where: { $0.bundleId == bundle }),
              !followed.contains(where: { $0.pid == app.pid }) else { return }
        follow(app.pid, bundle, launchedNow: true)
        // A window already open by the time the launch is heard came before
        // the observer could hear it: it is as new as the app.
        for window in watch.windows(ofPID: app.pid) { created(window, pid: app.pid) }
    }

    private func follow(_ pid: pid_t, _ bundle: String, launchedNow: Bool) {
        let app = Followed(pid: pid, bundleId: bundle, token: observe(pid), sawFirstWindow: !launchedNow,
                           launchedNow: launchedNow)
        followed.append(app)
        if app.token == nil { retry(app) }
    }

    private func observe(_ pid: pid_t) -> (any WatchToken)? {
        watch.observe(pid: pid, notifications: [kAXWindowCreatedNotification]) { [weak self] element, _ in
            self?.created(element, pid: pid)
        }
    }

    /// Asks again for the observer macOS refused, `retries` apart, until it
    /// takes or they run out. Bounded: nothing keeps asking.
    private func retry(_ app: Followed) {
        guard app.retry == nil else { return }
        app.retry = Task { [weak self, weak app] in
            defer { app?.retry = nil }
            for delay in Self.retries {
                await self?.sleep(delay)
                guard !Task.isCancelled, let self, let app, self.followed.contains(where: { $0 === app }) else { return }
                guard let token = self.observe(app.pid) else { continue }
                app.token = token
                if app.launchedNow {
                    for window in self.watch.windows(ofPID: app.pid) { self.created(window, pid: app.pid) }
                }
                return
            }
        }
    }

    /// An app quit, or lost its rule: its observer goes, and what was
    /// remembered of its windows with it.
    private func unfollow(_ pid: pid_t) {
        for app in followed where app.pid == pid {
            app.token?.invalidate()
            app.retry?.cancel()
        }
        followed.removeAll { $0.pid == pid }
        placed.removeAll { $0.pid == pid }
    }

    // MARK: - Placing

    private func created(_ element: AnyObject, pid: pid_t) {
        guard let app = followed.first(where: { $0.pid == pid }) else { return }
        if placed.contains(where: { $0.pid == pid && watch.isSame($0.element, element) }) {
            // Known: a second notice while it opens, or one a desk put back
            // before this was heard — then the first since launch.
            app.sawFirstWindow = true
            return
        }
        // A sheet, a panel, a dialog: not a window a rule places, nor the
        // first window since launch.
        guard watch.isStandardWindow(element) else { return }
        let first = !app.sawFirstWindow
        app.sawFirstWindow = true
        guard let rule = AppRules.match(rules(), bundleId: app.bundleId, firstWindowSinceLaunch: first) else { return }

        // Windows placed before and closed since need no remembering.
        placed.removeAll { $0.pid == pid && watch.frame(of: $0.element) == nil }
        // Remembered now, so a second notice while it opens moves nothing.
        let window = Placed(pid: pid, element: element)
        placed.append(window)
        count += 1
        let id = count
        waiting[id] = Task { [weak self] in
            await self?.place(window, rule)
            self?.waiting[id] = nil
        }
    }

    private func place(_ window: Placed, _ rule: AppRule) async {
        let settled = await settledFrame(of: window.element)
        guard !Task.isCancelled, placed.contains(where: { $0 === window }) else { return }
        let frame: CGRect
        switch settled {
        case .settled(let at):
            // A desk put it back while it settled: left where the desk has it.
            guard !window.byDesk else { return }
            frame = at
        case .held:
            // Still under the user's pointer: theirs to put down. Kept, so
            // it is never moved later either.
            return
        case .gone:
            placed.removeAll { $0 === window }
            return
        }
        let number = watch.number(ofPID: window.pid, at: frame)
        // The same window under another element: it was placed already.
        if let number, placed.contains(where: { $0 !== window && $0.number == number }) {
            placed.removeAll { $0 === window }
            return
        }
        window.number = number
        _ = apply(rule.target.frame, DraggedWindow(id: Int(window.pid), frame: frame, windowID: number),
                  display(rule.display))
    }

    private enum Settled {
        case settled(CGRect)
        /// A mouse button still down after the last check.
        case held
        case gone
    }

    /// The window's frame once it reads the same `settledChecks` times in a
    /// row, `checkEvery` apart, with no mouse button down — a tab torn off
    /// into a window opens under the held pointer — or as it is after
    /// `maxChecks`; `.held` if a button is down even then, `.gone` once the
    /// window is.
    private func settledFrame(of element: AnyObject) async -> Settled {
        guard var last = watch.frame(of: element) else { return .gone }
        var same = 0
        for _ in 0..<Self.maxChecks {
            await sleep(Self.checkEvery)
            guard !Task.isCancelled, let now = watch.frame(of: element) else { return .gone }
            same = now == last && !mouseDown() ? same + 1 : 0
            last = now
            if same >= Self.settledChecks { break }
        }
        return mouseDown() ? .held : .settled(last)
    }

    /// The display a rule names, as an index in `DisplayOrder`; nil for the
    /// window's own, and for a display that is not connected.
    private func display(_ wanted: AppRule.Display) -> Int? {
        guard case .named(let name) = wanted else { return nil }
        return displayNames().firstIndex(of: name)
    }

    /// A desk put `pid`'s window at `frame`: a rule never moves it after.
    /// One still settling is left where the desk put it; one not yet heard
    /// of is known when it is. Only a ruled app's windows are remembered.
    func placedElsewhere(pid: pid_t, bundleId: String?, at frame: CGRect) {
        guard active(), let bundleId, rules().contains(where: { $0.bundleId == bundleId }),
              let element = watch.window(ofPID: pid, at: frame) else { return }
        if let known = placed.first(where: { $0.pid == pid && watch.isSame($0.element, element) }) {
            known.byDesk = true
        } else {
            let window = Placed(pid: pid, element: element)
            window.byDesk = true
            placed.append(window)
        }
    }

    /// How many windows are remembered as placed; for tests.
    var remembered: Int { placed.count }

    /// Waits for every window still settling, and every observer still
    /// being asked for again; for tests.
    func settle() async {
        while true {
            if let next = waiting.values.first {
                await next.value
            } else if let asking = followed.lazy.compactMap(\.retry).first {
                await asking.value
            } else {
                return
            }
        }
    }
}
