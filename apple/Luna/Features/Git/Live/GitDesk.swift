import Foundation
import Observation
#if !APPSTORE
import LunaMachine
#endif

// MARK: - GitDesk
/// Git's keys and writes, which the Luna machine does: the one desk the list, its menu and the
/// inspector ask from, so a key and a click open the same question, and what is on its way or was
/// refused, by pull request. Nothing here runs by itself.
@MainActor
@Observable
final class GitDesk {
    static let shared = GitDesk()

    /// The list's keys (`PullKeys`), live while it shows.
    let keys = KeyDesk()

    /// One thing done to one pull request: its merge, a thread's reply.
    struct Slot: Hashable, Sendable {
        let pull: String
        let part: String
        init(_ pull: String, _ part: String) { self.pull = pull; self.part = part }
    }

    private(set) var working: Set<Slot> = []
    /// Why the last try was refused, in the machine's or GitHub's words.
    private(set) var failures: [Slot: String] = [:]

    /// The machine's accounts; a test or a snapshot hands in its own.
    struct Accounts {
        var readers: @MainActor () -> [MachineReader] = { [] }
        var writer: @MainActor (GitHubPullRequest) -> MachineWriter = { _ in .unsaid }
        /// The account a repository ("owner/name") goes to.
        var account: @MainActor (String) -> String? = { _ in nil }
        /// Why nothing new may be read, above the list.
        var notice: @MainActor () -> String? = { nil }
        /// The account a repository goes to from now on; why not, in the machine's words.
        var pick: @MainActor (_ account: String?, _ repo: String) async -> String? = { _, _ in nil }

        #if !APPSTORE
        static func live(_ machine: MachineConnection) -> Accounts {
            Accounts(readers: { machine.github.readers },
                     writer: { machine.github.writer($0) },
                     account: { machine.github.accounts?.route($0).account },
                     notice: { GitDesk.notice(served: machine.github.served) },
                     pick: { await machine.github.pick($0, repo: $1) })
        }
        #endif
    }

    @ObservationIgnored private let store: GitStore
    @ObservationIgnored private let app: IslandState
    @ObservationIgnored private let actions: GitActions
    @ObservationIgnored var accounts: Accounts

    #if APPSTORE
    // The App Store build has no Luna machine: no accounts.
    init(store: GitStore = .shared, accounts: Accounts = Accounts(), app: IslandState = .shared, actions: GitActions = .shared) {
        self.store = store
        self.accounts = accounts
        self.app = app
        self.actions = actions
    }
    #else
    init(store: GitStore = .shared, accounts: Accounts, app: IslandState = .shared, actions: GitActions = .shared) {
        self.store = store
        self.accounts = accounts
        self.app = app
        self.actions = actions
    }

    /// The machine's own accounts.
    convenience init(store: GitStore = .shared, connection: MachineConnection = .shared, app: IslandState = .shared, actions: GitActions = .shared) {
        self.init(store: store, accounts: .live(connection), app: app, actions: actions)
    }
    #endif

    // MARK: Who

    var notice: String? { accounts.notice() }

    nonisolated static func notice(served: Bool?) -> String? { served == false ? GitAccountProblems.offLine : nil }

    var readers: [MachineReader] { accounts.readers() }
    /// Several accounts read GitHub: whose a row is, is said only then.
    var isMixed: Bool { readers.count > 1 }
    func account(of repo: String) -> String? { accounts.account(repo) }
    func pick(_ account: String?, repo: String) async -> String? { await accounts.pick(account, repo) }

    /// The name of the account a pull request is read as, where accounts mix.
    func tag(_ pull: GitPull) -> String? {
        guard case .id(let id) = pull.pr.machine?.account else { return nil }
        let all = readers
        return all.count > 1 ? all.first { $0.id == id }?.name : nil
    }

    func writer(_ pull: GitPull) -> MachineWriter { accounts.writer(pull.pr) }

    /// Why a comment, a reply, a resolve or a re-run can't be sent.
    func off(_ pull: GitPull) -> String? { offline ?? writer(pull).refusal }

    /// Nothing is queued: while the machine can't be reached, nothing that needs it is sent.
    var offline: String? { app.machineProblem == nil ? nil : "the Harness can't be reached" }

    /// Whether what a prompt was opened on still holds: the same account and, for an action of the
    /// machine's, the same head with the action still allowed. Words don't mind a push.
    func holds(_ target: GitPrompts.Target, _ id: String, action: GitAction? = nil) -> Bool {
        guard let now = store.pull(id) else { return false }
        let writer = writer(now)
        guard off(now) == nil, writer.name == target.writer else { return false }
        guard let action else { return true }
        return GitPrompts.target(now, as: writer) == target && GitInbox.blocker(now, action) == nil
    }

    // MARK: Asking

    /// The question an action opens; nil for one that asks nothing, or can't be sent now.
    func prompt(_ action: GitAction, _ pull: GitPull) -> KeyPrompt? {
        let writer = writer(pull)
        let actions = actions
        guard off(pull) == nil, GitInbox.blocker(pull, action) == nil else { return nil }
        switch action {
        case .merge:
            return GitPrompts.merge(pull, policy: .machine(fromFork: pull.pr.fromFork), as: writer, stillValid: { [weak self] in self?.holds($0, pull.id, action: .merge) ?? false }) { [weak self] in
                self?.send(Slot(pull.id, "merge")) { try await actions.merge(pull) }
            }
        case .close:
            return GitPrompts.close(pull, as: writer, stillValid: { [weak self] in self?.holds($0, pull.id, action: .close) ?? false }) { [weak self] in
                self?.send(Slot(pull.id, "close")) { try await actions.close(pull) }
            }
        case .fixCI, .answerThreads, .review, .openOnGitHub:
            return nil
        }
    }

    /// The question C opens.
    func clonePrompt(_ pull: GitPull) -> KeyPrompt? {
        let writer = writer(pull)
        let actions = actions
        guard off(pull) == nil, Self.cloneOff(pull, writer: writer) == nil else { return nil }
        return GitPrompts.clone(pull, as: writer, stillValid: { [weak self] in self?.holds($0, pull.id) ?? false }) { [weak self] in
            self?.send(Slot(pull.id, "clone")) {
                #if !APPSTORE
                try await actions.cloneOnMachine(pull.pr)
                #endif
            }
        }
    }

    /// The inspector's Clone: the same question C opens. False, and why is kept, when it can't be asked.
    @discardableResult
    func askClone(_ pull: GitPull) -> Bool {
        let slot = Slot(pull.id, "clone")
        guard let prompt = clonePrompt(pull) else {
            if let why = offline ?? Self.cloneOff(pull, writer: writer(pull)) { refuse(slot, why.sentence + ".") }
            return false
        }
        failures[slot] = nil
        return keys.ask(prompt)
    }

    /// Why Clone is off now, or nil.
    func cloneOff(_ pull: GitPull) -> String? { offline ?? Self.cloneOff(pull, writer: writer(pull)) }

    nonisolated static func cloneOff(_ pull: GitPull, writer: MachineWriter) -> String? {
        if pull.pr.machine?.cloning == true { return "the Harness is cloning it now" }
        if pull.checkout != nil { return "already checked out" }
        return writer.refusal
    }

    /// Opens Merge's or Close's question; false, and why is kept, when it can't be asked.
    @discardableResult
    func ask(_ action: GitAction, _ pull: GitPull) -> Bool {
        let slot = Slot(pull.id, action == .merge ? "merge" : "close")
        guard let prompt = prompt(action, pull) else {
            // A button drawn a moment ago: why it can't is said where its answer would be.
            if let why = off(pull) ?? GitInbox.blocker(pull, action) { refuse(slot, why.sentence + ".") }
            return false
        }
        failures[slot] = nil
        return keys.ask(prompt)
    }

    // MARK: The table

    func facts(_ pick: GitPull?, filtered: Bool, refreshing: Bool, hasAll: Bool, hasRows: Bool) -> PullKeys.Facts {
        var facts = PullKeys.Facts(off: nil, filtered: filtered, refreshing: refreshing, hasAll: hasAll, hasRows: hasRows)
        guard let pick else { return facts }
        var off: [GitAction: String] = [:]
        for action in GitAction.menu {
            off[action] = action == .openOnGitHub ? nil : offline ?? GitInbox.blocker(pick, action, directBuild: GitStore.directBuild)
        }
        facts.off = off
        facts.cloneOff = offline ?? Self.cloneOff(pick, writer: writer(pick))
        return facts
    }

    // MARK: Sending

    func isWorking(_ slot: Slot) -> Bool { working.contains(slot) }
    func failure(_ slot: Slot) -> String? { failures[slot] }

    /// One at a time for a slot: a second press while the first is out sends nothing.
    func send(_ slot: Slot, then done: @escaping @MainActor () -> Void = {}, failed: @escaping @MainActor (any Error) -> Void = { _ in },
              _ call: @escaping @MainActor () async throws -> Void) {
        guard working.insert(slot).inserted else { return }
        failures[slot] = nil
        Task {
            do {
                try await call()
                done()
            } catch is CancellationError {
            } catch {
                failures[slot] = Self.words(error)
                failed(error)
            }
            working.remove(slot)
        }
    }

    /// Refused before it was sent.
    func refuse(_ slot: Slot, _ why: String) { failures[slot] = why }

    nonisolated static func words(_ error: any Error) -> String {
        #if !APPSTORE
        if let machine = error as? MachineError { return machine.message }
        #endif
        return error.localizedDescription
    }
}
