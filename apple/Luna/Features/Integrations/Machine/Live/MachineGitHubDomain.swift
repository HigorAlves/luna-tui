#if !APPSTORE
import Foundation
import LunaMachine
import Observation

// MARK: - MachineGitHubDomain
// GitHub from the Luna machine: the first domain on the one connection, and the
// only GitHub Luna has. Once the stream is ready it reads the inbox, the
// all-list and the tasks; the machine sends the lists only when they change, so
// a ping reads them again once they are two minutes old: "read … ago" stays
// true and held lines get their turn. What it hears goes to `GitHubActivity`,
// which the buddy, Home, the Inbox, scenes and mentions read.

@MainActor
@Observable
final class MachineGitHubDomain: MachineDomain {
    /// What a manual Refresh came to.
    enum Refreshed: Equatable, Sendable {
        case off, read
        /// It was down: the connection is tried again now.
        case reconnecting
        /// The machine's refusal, or GitHub's, in its words.
        case refused(String)
    }

    /// What answering a gate came to.
    enum Decided: Equatable, Sendable {
        case done
        /// The gate shown is no longer the open one: the task was read again.
        case stale
        case failed(String)
    }

    /// The connection as GitHub sees it: live once its lists are read, down with the
    /// machine's words while they can't be.
    private(set) var status: MachineConnection.Status = .off {
        didSet { host.problem(status) }
    }
    /// The inbox as the machine last sent it.
    private(set) var inbox: PrSnapshot?
    /// Every open PR in the repos you reach.
    private(set) var all: PrSnapshot?
    /// The machine's GitHub accounts and which each owner and repository uses; nil until read, and from
    /// a machine older than them.
    private(set) var accounts: GitHubAccountList?
    /// The area, with its rev; nil before it was read, and from a machine older than its settings.
    private(set) var kept: MachineSettingsArea?
    /// Whether the machine's own loops for GitHub run; nil when it doesn't say.
    var served: Bool? { kept?.enabled }
    /// The machine's reads are being switched.
    private(set) var isSwitching = false
    /// The same, each as its last poll left it.
    private(set) var readers: [MachineReader] = []
    /// The PR tasks the machine runs, by task id.
    private(set) var tasks: [String: MachineTask] = [:]

    @ObservationIgnored private let link: MachineLink
    @ObservationIgnored private let host: MachineHost
    /// The tasks with the order they came in; `tasks` is what it holds, set only when that changes.
    @ObservationIgnored private var book = TaskBook() {
        didSet { if tasks != book.tasks { tasks = book.tasks } }
    }
    /// Bumped when it forgets: an answer asked before it is dropped.
    @ObservationIgnored private var forgotten = 0
    /// When the inbox was last heard, for the ping's read.
    @ObservationIgnored private var heardAt = Date.distantPast
    /// Tasks being read, and the ones the machine said it hasn't (until the next connect).
    @ObservationIgnored private var fetching: Set<String> = []
    @ObservationIgnored private var absent: Set<String> = []
    @ObservationIgnored private var rereading = false
    /// The book when the tasks were last about to be listed before a stream.
    @ObservationIgnored private var openedAt = 0

    init(link: MachineLink, host: MachineHost) {
        self.link = link
        self.host = host
    }

    // MARK: The domain

    /// Switches the machine's own reading of GitHub (its settings area), for every client of it; nil when it went
    /// through, else why not.
    func change(enabled: Bool) async -> String? {
        guard let area = kept, !isSwitching else { return "The Harness's GitHub settings weren't read yet." }
        isSwitching = true
        defer { isSwitching = false }
        let asked = asking
        do {
            let now = try await link.client.patch(.github, MachineSettingsPatch(enabled: enabled), rev: area.rev)
            if still(asked) { take(now) }
            return nil
        } catch {
            if case .staleRev? = (error as? MachineError)?.refusal {
                try? await readArea()
                return "The Harness's GitHub settings changed meanwhile. Look at them and try again."
            }
            return Self.words(error)
        }
    }

    private func readArea() async throws {
        let asked = asking
        do {
            let area = try await link.client.settings(.github)
            if still(asked) { take(area) }
        } catch MachineError.api(status: 404, _, _, _) {
            // Older than its settings: nothing to switch.
            if still(asked), kept != nil { kept = nil }
        }
    }

    private func take(_ area: MachineSettingsArea) {
        // One asked before a change landed says nothing of it.
        if let kept, area.rev < kept.rev { return }
        if kept != area { kept = area }
    }

    func statusChanged(_ now: MachineConnection.Status) {
        if status != now { status = now }
    }

    /// Off is as if never set up: the machine's lists, tasks and snapshot gone, so no reader keeps drawing them.
    func forget() {
        forgotten += 1
        hold(accounts: nil)
        if kept != nil { kept = nil }
        dropLists()
        host.forgotAccounts()
    }

    /// The machine's lists, tasks and snapshot leave.
    private func dropLists() {
        forgotten += 1
        inbox = nil
        all = nil
        book.forget()
        absent = []
        heardAt = .distantPast
        refreshReaders()
        host.all(nil)
        host.forget()
    }

    /// What is asked now; an answer counts only while it hasn't moved.
    private var asking: Int { link.epoch + forgotten }
    /// Whether an answer asked at `asked` still counts: nothing stopped or forgot since.
    private func still(_ asked: Int) -> Bool { asked == asking }

    func streamOpening() { openedAt = book.mark }

    /// What is read each time the stream is ready: its settings and the accounts, then the lists and the tasks.
    /// Messages that arrive meanwhile wait and are heard after.
    func readAfterReady(_ listed: MachineClient.TaskList?) async throws {
        try await readArea()
        try Task.checkCancellation()
        await readAccounts()
        try Task.checkCancellation()
        try await readLists(listed)
    }

    private func readLists(_ listed: MachineClient.TaskList?) async throws {
        let asked = asking
        absent = []
        let inbox = try await link.client.prs()
        try Task.checkCancellation()
        guard still(asked) else { return }
        // The first word on this stream counts whatever the machine's clock says of it.
        heard(inbox: inbox, always: true)
        // A read of every repo that fails keeps the one held.
        let every = try? await link.client.allPRs()
        try Task.checkCancellation()
        guard still(asked) else { return }
        if let every { heard(all: every, always: true) }
        // What the machine no longer has must not stay: held from this read, or not at all.
        var before = openedAt, list = listed
        if list == nil {
            before = book.mark
            list = try? await link.client.tasks()
            try Task.checkCancellation()
            guard still(asked) else { return }
        }
        if let list { book.adopt(list.tasks, askedAt: before) } else { book.forget() }
        absent.subtract(tasks.keys)
        for id in list?.unreadable ?? [] { host.log("Harness: couldn't read task \(id)") }
        readNamedTasks()
    }

    /// A ping reads the lists again once they are `rereadAfter` old.
    func pinged() async {
        guard host.now().timeIntervalSince(heardAt) >= Self.rereadAfter else { return }
        heardAt = host.now()
        let asked = asking
        let inbox = try? await link.client.prs()
        guard !Task.isCancelled, still(asked) else { return }
        if let inbox { heard(inbox: inbox) }
        let every = try? await link.client.allPRs()
        guard !Task.isCancelled, still(asked) else { return }
        if let every { heard(all: every) }
    }

    /// How far apart the machine's clock and this Mac's may be.
    nonisolated static let clockSkew: TimeInterval = 120
    /// The lists are read again once this old: Luna's own poll's interval.
    nonisolated static let rereadAfter: TimeInterval = 120

    // MARK: Accounts

    /// Several accounts read GitHub: which one is said only then.
    var isMixed: Bool { accounts?.isMixed ?? false }

    /// Who a write on it goes as, as things stand now.
    func writer(_ pr: GitHubPullRequest) -> MachineWriter { MachineGitHub.writer(pr, in: accounts) }

    /// The account a repository, or every one of an owner's, is read and acted on as; nil takes the choice
    /// away. Why it didn't take, in the machine's words.
    func pick(_ account: String?, repo: String) async -> String? { await pick { try await $0.pickAccount(account, repo: repo) } }
    func pick(_ account: String?, owner: String) async -> String? { await pick { try await $0.pickAccount(account, owner: owner) } }

    private func pick(_ send: (MachineClient) async throws -> GitHubAccountList) async -> String? {
        let asked = asking
        do {
            let list = try await send(link.client)
            if still(asked) { hold(accounts: list) }
            return nil
        } catch { return Self.words(error) }
    }

    /// Reads the accounts: on every connect, when a credential changes and when a list names one not
    /// held. Never polled. A read that fails keeps what is held; an older machine has none.
    func readAccounts() async {
        let asked = asking
        do {
            let list = try await link.client.githubAccounts()
            if still(asked) { hold(accounts: list) }
        } catch MachineError.api(status: 404, _, _, _) {
            if still(asked) { hold(accounts: nil) }
        } catch {}
    }

    private func hold(accounts list: GitHubAccountList?) {
        if accounts != list { accounts = list }
        refreshReaders()
    }

    private func refreshReaders() {
        let now = MachineGitHub.readers(accounts, inbox: inbox)
        if readers != now { readers = now }
    }

    static func words(_ error: any Error) -> String { (error as? MachineError)?.message ?? error.localizedDescription }

    // MARK: Refresh

    /// Reads now, as Refresh asks: the machine polls the inbox and the stream brings the rest.
    /// While it is down, the connection is tried again instead.
    @discardableResult
    func refresh() async -> Refreshed {
        await manual { client, asked in
            let fresh = try await client.refreshPRs()
            guard self.still(asked) else { return .off }
            self.heard(inbox: fresh, always: true)
            return fresh.error.map(Refreshed.refused) ?? .read
        }
    }

    /// Asks the machine to poll every repo; the list comes back on the stream.
    @discardableResult
    func refreshAll() async -> Refreshed {
        await manual { client, asked in
            let now = try await client.refreshAllPRs()
            guard self.still(asked) else { return .off }
            self.heard(all: now, always: true)
            return .read
        }
    }

    private func manual(_ read: (MachineClient, Int) async throws -> Refreshed) async -> Refreshed {
        guard status != .off, !link.isTestHost else { return .off }
        if case .down = status, link.retry(self) { return .reconnecting }
        let asked = asking
        do { return try await read(link.client, asked) }
        catch let error as MachineError { return still(asked) ? .refused(error.message) : .off }
        catch { return still(asked) ? .refused(error.localizedDescription) : .off }
    }

    // MARK: Tasks

    /// Answers what `task` waits on, naming the gate that was shown.
    func decide(_ task: MachineTask, _ decision: TaskDecision, comment: String? = nil) async -> Decided {
        // Approving posts all the gate carries: never what couldn't be read and so wasn't shown.
        if decision == .approved, let review = task.gate?.review, !review.unreadable.isEmpty {
            return .failed(GitMachineCard.unreadableLine(review))
        }
        return await answer(task) { try await $0.decide(task: task.id, decision, comment: comment, gate: task.gate?.id) }
    }

    /// Runs a stuck task again: an escalation is approved, a pause resumed. One that stopped while
    /// posting would post its review, so it takes the review the user was shown and confirmed, read whole.
    func retry(_ task: MachineTask, confirmed review: ReviewDraft? = nil) async -> Decided {
        guard !task.headMoved else { return .failed("The pull request moved since that review was read: review it again.") }
        if task.retryPostsReview {
            guard let review else { return .failed("Retrying posts the review: it is shown and confirmed first.") }
            guard review.unreadable.isEmpty else { return .failed(GitMachineCard.unreadableLine(review)) }
        }
        if task.state == "paused_rate_limit" { return await answer(task) { try await $0.resume(task: task.id) } }
        return await decide(task, .approved)
    }

    /// Ends a stuck task: a pause is aborted (it then waits for you); an escalated one can only be archived.
    func stop(_ task: MachineTask) async -> Decided {
        if task.state == "paused_rate_limit" { return await answer(task) { try await $0.abort(task: task.id) } }
        return await answer(task) { try await $0.archive(task: task.id, reason: "rejected") }
    }

    /// Sends a review whose post failed back to be written again; nothing is posted.
    func reviewAgain(_ task: MachineTask) async -> Decided { await decide(task, .sentBack) }

    /// The review a failed post would send again; nil when it can't be read.
    func approvedReview(_ task: MachineTask) async -> ReviewDraft? {
        (try? await link.client.approvedReview(task: task.id)) ?? nil
    }

    private func answer(_ task: MachineTask, _ call: (MachineClient) async throws -> MachineTask) async -> Decided {
        let asked = asking
        do {
            let answered = try await call(link.client)
            if still(asked) { hold(answered) }
            return .done
        } catch let error as MachineError {
            guard error.code == "stale_gate" else { return .failed(error.message) }
            await read(task: task.id)
            return .stale
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// Starts a PR task on the machine, and holds it until the stream says more.
    func startTask(repo: String, number: Int, route: PrTaskRoute) async throws {
        let asked = asking
        let task = try await link.client.startTask(repo: repo, number: number, route: route)
        if still(asked) { hold(task) }
    }

    /// A PR task held while it lives; an ended or an older one isn't.
    private func hold(_ task: MachineTask) {
        book.keep(task)
        if tasks[task.id] != nil { absent.remove(task.id) }
    }

    private func read(task id: String, asked: Int? = nil) async {
        let asked = asked ?? asking
        // The Mac went to sleep, or the flag off, before it began: nothing is sent.
        guard still(asked), fetching.insert(id).inserted else { return }
        defer { fetching.remove(id) }
        do {
            let task = try await link.client.task(id)
            if still(asked) { hold(task) }
        } catch let error as MachineError {
            guard still(asked) else { return }
            if case .api(404, _, _, _) = error { absent.insert(id); book.drop(id, seq: nil) }
            else if case .undecodable = error { absent.insert(id); book.drop(id, seq: nil); host.log("Harness: couldn't read task \(id)") }
        } catch {}
    }

    /// Reads the tasks the rows name that aren't held.
    private func readNamedTasks() {
        let asked = asking
        let named = [inbox, all].compactMap { $0 }.flatMap(\.prs).compactMap(\.task?.id)
        for id in Set(named) where tasks[id] == nil && !absent.contains(id) && !fetching.contains(id) {
            Task { [weak self] in await self?.read(task: id, asked: asked) }
        }
    }

    // MARK: What it hears

    func heard(_ message: StreamMessage) {
        switch message {
        case .githubPRs(let snapshot): heard(inbox: snapshot)
        case .githubAllPRs(let snapshot): heard(all: snapshot)
        case .githubActivity(let activity): host.activity(activity)
        case .taskUpdated(let task): hold(task)
        case .taskDeleted(let id, let seq): book.drop(id, seq: seq)
        case .changed(let change) where change.area == .credentials:
            host.credentialsChanged()
            let asked = asking
            Task { [weak self] in if self?.still(asked) == true { await self?.readAccounts() } }
        case .changed(let change) where change.area == .settings && change.settingsArea == "github":
            let asked = asking
            Task { [weak self] in if self?.still(asked) == true { try? await self?.readArea() } }
        case .unreadable(let event, let id, let seq):
            // A task this build can't read is not the one held any more.
            if event.hasPrefix("task."), let id { book.drop(id, seq: seq) }
            host.log("Harness: couldn't read \(event)" + (id.map { " " + $0 } ?? ""))
        default: break
        }
    }

    /// Whether a list is as new as the one held, by the machine's poll: a push and a ping's read come in
    /// any order. One held from well in the future (two clocks are never quite one) is a clock that
    /// went back since, and keeps nothing out.
    private func isCurrent(_ new: PrSnapshot, after held: PrSnapshot?) -> Bool {
        guard let was = held?.polledAt.flatMap(MachineGitHub.date), let now = new.polledAt.flatMap(MachineGitHub.date) else { return true }
        return now >= was || was.timeIntervalSince(host.now()) > Self.clockSkew
    }

    private func heard(inbox snapshot: PrSnapshot, always: Bool = false) {
        // Never polled (a machine just started): its empty list replaces nothing.
        guard let polledAt = snapshot.polledAt else {
            if let error = snapshot.error { host.error(error) }
            return
        }
        guard always || isCurrent(snapshot, after: inbox) else { return }
        inbox = snapshot
        refreshReaders()
        if let held = accounts, let named = snapshot.accounts, Set(named.map(\.id)) != Set(held.accounts.map(\.id)) {
            let asked = asking
            Task { [weak self] in if self?.still(asked) == true { await self?.readAccounts() } }
        }
        heardAt = host.now()
        host.inbox(MachineGitHub.snapshot(snapshot), MachineGitHub.date(polledAt), snapshot.error)
        if let error = snapshot.error { host.log("Harness: GitHub poll said: \(error.prefix(120))") }
        readNamedTasks()
    }

    private func heard(all snapshot: PrSnapshot, always: Bool = false) {
        guard snapshot.polledAt != nil, always || isCurrent(snapshot, after: all) else { return }
        all = snapshot
        host.all(MachineGitHub.allSnapshot(snapshot))
        readNamedTasks()
    }
}

/// Where what GitHub's domain hears goes: the app's state in Luna, a record in the tests.
@MainActor
struct MachineHost {
    var problem: (MachineConnection.Status) -> Void
    /// The inbox, when the machine polled it, and its poll's error.
    var inbox: (GitHubSnapshot, Date?, String?) -> Void
    var error: (String) -> Void
    var activity: ([PrActivity]) -> Void
    var all: (GitHubSnapshot?) -> Void
    /// The machine's snapshot leaves the app.
    var forget: () -> Void
    var log: (String) -> Void
    var now: () -> Date
    /// The machine's credentials changed: a pane that shows them reads them again.
    var credentialsChanged: () -> Void = {}
    /// What Settings shows of the machine's accounts leaves.
    var forgotAccounts: () -> Void = {}

    static var live: MachineHost { live() }

    /// What the app hands the machine's hearing: its state, its activity, the pull details it forgets.
    static func live(island: IslandState = .shared, activity github: GitHubActivity = .shared, details: @autoclosure @escaping @MainActor () -> GitPullDetails = .shared) -> MachineHost {
        // `details` is read when the machine is forgotten, not here: the details' desk reaches this connection.
        MachineHost(
            problem: { status in
                // What Git's offline card and the sidebar's foot read, in every build's terms.
                switch status {
                case .down(let why): island.machineProblem = why
                case .live, .off: island.machineProblem = nil
                case .connecting: break
                }
            },
            inbox: { snapshot, readAt, error in
                if island.githubError != error { island.githubError = error }
                github.receive(snapshot, announce: false, readAt: readAt)
                // The machine sends what changed apart (`github.activity`); each read still gives the digest and a held line their turn.
                github.announce([])
            },
            error: { island.githubError = $0 },
            activity: { activity in
                guard let snapshot = island.githubSnapshot else { return }
                github.announce(MachineGitHub.events(activity, in: snapshot))
            },
            all: { island.githubAllSnapshot = $0 },
            forget: {
                details().forget()
                island.githubSnapshot = nil
                island.githubError = nil
            },
            log: { HookServer.writeLog($0) },
            now: { Date() },
            credentialsChanged: {
                let desk = MachineCredentials.github
                if desk.isRead { Task { await desk.load() } }
            },
            forgotAccounts: { MachineCredentials.github.forget() })
    }
}
#endif
