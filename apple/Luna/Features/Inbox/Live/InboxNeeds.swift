import Foundation
import LunaCore
import LunaMachine
import Observation

/// What needs you, worked out once per change of what it depends on and
/// never per draw: the band's badge, the header's "N need you" and the
/// notch's Up next all read it (`Inbox.needsYouCount`, the one rule), so
/// they always agree. As `GitStore` caches its list: the work is done at the
/// first read after a change and kept until the next.
///
/// What it watches is narrow on purpose: the board (and its clock's tick,
/// for a gate turning or a ticket going stale), the queue, `HookServer`'s
/// held requests, the GitHub poll's pull requests, Slack's and Teams'
/// sections and whether each is set up, and a run's session changing status
/// or closing (`AgentSessionStore.watch`). Never the sessions' list itself:
/// a streamed reply changes it 30 times a second and asks nothing new of you.
@MainActor
@Observable
final class InboxNeeds {
    static let shared = InboxNeeds()

    /// One working-out: what Luna knew, the board's items (unfiltered,
    /// oldest first), and what asks you in each chat tool once it is set up.
    struct Snapshot {
        let board: Board
        let facts: Inbox.Facts
        let items: [Inbox.Item]
        let slack: SlackItems.Sections?
        let teams: TeamsItems.Sections?
        /// What the Luna machine says waits, while it works out the Inbox
        /// (`InboxMachine`); nil otherwise. `items` are then this Mac's own.
        var machine: [MachineInbox.Item]? = nil

        /// The band's badge, the header's count, Up next's.
        var count: Int { Inbox.needsYouCount(board: items.count + (machine?.count ?? 0), slack: slack, teams: teams) }
        var upNext: (count: Int, title: String, detail: String, tab: String)? {
            guard items.isEmpty, let first = machine?.first else {
                return Inbox.upNext(items: items, board: board, slack: slack, teams: teams).map { (count, $0.title, $0.detail, tab(of: $0.tab)) }
            }
            return (count, first.title, first.why, Inbox.allTab)
        }
        private func tab(of kept: String) -> String { machine != nil && ![InboxSlack.tabId, InboxTeams.tabId].contains(kept) ? Inbox.allTab : kept }
    }

    /// Bumped a turn after something it depends on changed, once that change
    /// has landed: what read the snapshot reads it again.
    private(set) var generation = 0

    /// How many times the snapshot was worked out: the tests' window on the cache.
    @ObservationIgnored private(set) var workings = 0

    @ObservationIgnored private var cached: Snapshot?
    @ObservationIgnored private var watching = false
    @ObservationIgnored private var landing = false
    @ObservationIgnored private let store: BoardStore
    @ObservationIgnored private let runs: RunController
    @ObservationIgnored private let held: HookServer.HeldRequests
    @ObservationIgnored private let slack: SlackInbox
    @ObservationIgnored private let teams: TeamsInbox
    @ObservationIgnored private let machine: InboxMachine

    init(store: BoardStore = .shared, runs: RunController = .shared, sessions: AgentSessionStore = .shared,
         held: HookServer.HeldRequests? = nil, hooks: HookServer = .shared, slack: SlackInbox = .shared, teams: TeamsInbox = .shared,
         machine: InboxMachine = .shared) {
        let held = held ?? hooks.held
        self.machine = machine
        self.store = store
        self.runs = runs
        self.held = held
        self.slack = slack
        self.teams = teams
        // A run's session starting, working, asking, ending: its ticket's state. Not its streamed words.
        sessions.watch(status: { [weak self] _, _ in self?.changed() }, closed: { [weak self] _ in self?.changed() })
    }

    /// What needs you now: worked out at the first read after a change.
    var snapshot: Snapshot {
        _ = generation
        if let cached { return cached }
        watch()
        let b = store.board
        let f = Inbox.facts(board: b, runs: runs, held: held)
        // What the machine reads comes from it alone; this Mac's own stays (`InboxMachine.Reads`).
        let theirs = machine.items
        let slackHere = slack.isSetUp && !(theirs != nil && machine.reads.slack)
        let made = Snapshot(board: b, facts: f, items: Inbox.asks(board: b, facts: f),
                            slack: slackHere ? slack.sections : nil, teams: teams.isSetUp ? teams.sections : nil, machine: theirs)
        workings += 1
        cached = made
        return made
    }

    var count: Int { snapshot.count }
    var upNext: (count: Int, title: String, detail: String, tab: String)? { snapshot.upNext }

    /// The inputs, read once so a change of any of them reaches `changed()`.
    /// Only these: the sessions' streamed words are not among them.
    private func watch() {
        guard !watching else { return }
        watching = true
        withObservationTracking {
            _ = store.board
            _ = store.clockTick
            _ = held.approvals
            _ = held.questions
            _ = slack.isSetUp
            _ = slack.sections
            _ = teams.isSetUp
            _ = teams.sections
            _ = machine.items
        } onChange: { [weak self] in
            // Observation calls this as the change begins, on the main actor where every input changes.
            MainActor.assumeIsolated {
                self?.watching = false
                self?.changed()
            }
        }
    }

    /// Something it depends on is changing: forget the snapshot now, and
    /// again a turn later once the change has landed (a read in between
    /// would have seen the old value), then tell the readers.
    private func changed() {
        cached = nil
        guard !landing else { return }
        landing = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.landing = false
            self.cached = nil
            self.generation &+= 1
        }
    }
}

extension IslandState {
    /// What needs you now: the Inbox's queue, counted (`InboxDeck.entries`,
    /// cached per change of its sources). Cheap enough to read in a body.
    func needsYou(_ deck: InboxDeck = .shared) -> NeedsYou {
        NeedsYou(entries: deck.entries())
    }
}
