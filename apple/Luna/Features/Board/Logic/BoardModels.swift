import Foundation
import LunaDesign

/// The board's words: a task, the columns it moves through, the projects it
/// belongs to, the view over them. Plain values: `BoardStore` keeps one
/// `Board` for everything and saves it in `LunaStore`, a record per task.
///
/// Every type decodes what it does not find as its default, so a value saved
/// by an older Luna (or another Mac running one) still opens.

enum BoardPriority: String, Codable, CaseIterable, Sendable {
    case none, low, medium, high, urgent

    var label: String {
        switch self {
        case .none:   "No priority"
        case .low:    "Low"
        case .medium: "Medium"
        case .high:   "High"
        case .urgent: "Urgent"
        }
    }
    /// Triage's "P0" to "P3" as a level; nil for anything else.
    nonisolated static func triage(_ p: String?) -> BoardPriority? {
        switch p { case "P0": .urgent; case "P1": .high; case "P2": .medium; case "P3": .low; default: nil }
    }
    /// How many of the four bars are lit.
    var bars: Int { Self.allCases.firstIndex(of: self) ?? 0 }

    /// The menus' order, the study's: Urgent, High, Medium, Low, then none.
    nonisolated static let menuOrder: [BoardPriority] = [.urgent, .high, .medium, .low, .none]

    /// Its SF Symbol and how many of its three bars are lit: bars for low to
    /// high, a red square for urgent, a dash for none.
    var symbol: (name: String, value: Double?) {
        switch self {
        case .none: ("minus", nil)
        case .low: ("cellularbars", 1.0 / 3)
        case .medium: ("cellularbars", 2.0 / 3)
        case .high: ("cellularbars", 1)
        case .urgent: ("exclamationmark.square.fill", nil)
        }
    }
}

/// What kind of work a card is. The symbol says it on the card; the guidance
/// goes to the agent with the brief, so a bug is found before it is fixed and
/// research changes no code.
enum BoardTaskKind: String, Codable, CaseIterable, Sendable {
    case task, bug, feature, chore, research, docs

    var label: String {
        switch self {
        case .task:     "Task"
        case .bug:      "Bug"
        case .feature:  "Feature"
        case .chore:    "Chore"
        case .research: "Research"
        case .docs:     "Docs"
        }
    }
    /// An SF Symbol.
    var symbol: String {
        switch self {
        case .task:     "checkmark.circle"
        case .bug:      "ladybug"
        case .feature:  "sparkles"
        case .chore:    "wrench.and.screwdriver"
        case .research: "flask"
        case .docs:     "doc.text"
        }
    }
    /// What the agent is told about this kind of work, after the title. A plain task adds nothing.
    var guidance: String? {
        switch self {
        case .task:
            nil
        case .bug:
            "Reproduce it first and find the cause before changing any code. Add a test that fails on the bug and passes with the fix, fix it at the source, and say what the cause was."
        case .feature:
            "Write the failing tests first, keep to the patterns the codebase already uses, and update the docs that describe the behaviour."
        case .chore:
            "No change in behaviour. Keep the tests green and the diff small, and say if anything behaves differently afterwards."
        case .research:
            "Investigate and report what you find, with the files and the evidence. Do not change code unless the brief asks for it."
        case .docs:
            "Change documentation only. Read the code it describes so the docs say what the code does."
        }
    }
}

struct BoardCheck: Identifiable, Codable, Equatable, Sendable {
    var id = UUID()
    var text: String
    var done = false
}

/// Where an agent's run stands, as the ticket shows it.
enum RunState: String, Codable, Sendable {
    case working, waitingOnYou, blocked, done, failed, stopped

    var label: String {
        switch self {
        case .working:      "Working"
        case .waitingOnYou: "Waiting on you"
        case .blocked:      "Blocked"
        case .done:         "Done"
        case .failed:       "Failed"
        case .stopped:      "Stopped"
        }
    }
}

/// A session started from the card. `id` is Luna's session id; it is gone
/// after a restart, `agentSessionId` is what resumes it.
struct BoardRun: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    var agentSessionId: String?
    let kind: AgentKind
    let startedAt: Date
    /// The recipe it was started with (`HarnessRecipe.id`).
    var harnessId: String? = nil
    /// What the harness last said, or what Luna saw. Nil on runs from before harnesses.
    var state: RunState? = nil
    /// Why it waits, in the harness's words: "QA gate: pick a height".
    var waitingReason: String? = nil
    /// The harness's phase, by name, and where it sits in the recipe's list.
    var phase: String? = nil
    var phaseIndex: Int? = nil
    var totalPhases: Int? = nil
    var endedAt: Date? = nil
    /// The Mac it runs on: a session lives on one Mac, the ticket on all of them.
    var deviceId: String? = nil
    /// When it began waiting on you: the waiting gate's clock starts here.
    var waitingSince: Date? = nil
    /// What each turn cost, as its CLI reported it at the turn's end.
    var spend: [BoardSpend] = []
    /// The engine choice it ran on (`HarnessChoice`); nil on runs from before
    /// the five choices, which ran on `kind`'s subscription.
    var engine: HarnessChoice? = nil
    /// The worktree it was started in, beside the repository (`RunFolder`);
    /// nil for a run in the project's own folder.
    var worktree: String? = nil
    /// What its session wrote into the ticket, as it was before (`SessionEdits`).
    var edits: SessionEdits? = nil

    var costUSD: Double { spend.reduce(0) { $0 + $1.usd } }

    init(id: UUID, agentSessionId: String?, kind: AgentKind, startedAt: Date, harnessId: String? = nil,
         state: RunState? = nil, deviceId: String? = nil) {
        self.id = id; self.agentSessionId = agentSessionId; self.kind = kind; self.startedAt = startedAt
        self.harnessId = harnessId; self.state = state; self.deviceId = deviceId
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        agentSessionId = try c.decodeIfPresent(String.self, forKey: .agentSessionId)
        kind = c.lenient(AgentKind.self, forKey: .kind) ?? .claudeCode
        startedAt = try c.decode(Date.self, forKey: .startedAt)
        harnessId = try c.decodeIfPresent(String.self, forKey: .harnessId)
        state = c.lenient(RunState.self, forKey: .state)
        waitingReason = try c.decodeIfPresent(String.self, forKey: .waitingReason)
        phase = try c.decodeIfPresent(String.self, forKey: .phase)
        phaseIndex = try c.decodeIfPresent(Int.self, forKey: .phaseIndex)
        totalPhases = try c.decodeIfPresent(Int.self, forKey: .totalPhases)
        endedAt = try c.decodeIfPresent(Date.self, forKey: .endedAt)
        deviceId = try c.decodeIfPresent(String.self, forKey: .deviceId)
        waitingSince = try c.decodeIfPresent(Date.self, forKey: .waitingSince)
        spend = try c.decodeIfPresent([BoardSpend].self, forKey: .spend) ?? []
        engine = c.choice(forKey: .engine)
        worktree = try c.decodeIfPresent(String.self, forKey: .worktree)
        edits = try? c.decodeIfPresent(SessionEdits.self, forKey: .edits)
    }
}

/// One turn's cost: when it ended and what its CLI said it cost.
struct BoardSpend: Codable, Equatable, Sendable {
    var at: Date
    var usd: Double
}

struct BoardPullRequest: Codable, Equatable, Sendable {
    enum State: String, Codable, Sendable { case open, draft, merged, closed }
    enum Checks: String, Codable, Sendable { case passing, failing, running, none }
    var number: Int
    var url: URL
    var state: State
    var checks: Checks
    var additions: Int
    var deletions: Int
    /// How many checks fail, when the machine counted them.
    var failed: Int? = nil

    /// `gh pr list --head <branch> --state all --json number,url,state,isDraft,additions,deletions,statusCheckRollup`:
    /// the newest match, or nil when there is none.
    nonisolated static func parse(listJSON data: Data) -> BoardPullRequest? {
        guard let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]], let row = rows.first,
              let number = row["number"] as? Int, let url = (row["url"] as? String).flatMap(URL.init(string:)) else { return nil }
        let state: State = switch row["state"] as? String {
        case "MERGED": .merged
        case "CLOSED": .closed
        default: (row["isDraft"] as? Bool ?? false) ? .draft : .open
        }
        // The rollup is a list of checks, read by the one parser; one failing fails it, one pending holds it.
        let rollup = (row["statusCheckRollup"] as? [[String: Any]] ?? []).compactMap(GitHubCheck.parse)
        let checks: Checks = switch GitChecks.summarize(rollup).state {
        case .failure: .failing
        case .pending: .running
        case .success: .passing
        case .none: .none
        }
        return BoardPullRequest(number: number, url: url, state: state, checks: checks,
                                additions: row["additions"] as? Int ?? 0, deletions: row["deletions"] as? Int ?? 0)
    }
}

extension BoardPullRequest {
    /// A state or checks a newer Luna wrote reads as open, no checks.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        number = try c.decode(Int.self, forKey: .number)
        url = try c.decode(URL.self, forKey: .url)
        state = c.lenient(State.self, forKey: .state) ?? .open
        checks = c.lenient(Checks.self, forKey: .checks) ?? .none
        additions = try c.decodeIfPresent(Int.self, forKey: .additions) ?? 0
        deletions = try c.decodeIfPresent(Int.self, forKey: .deletions) ?? 0
    }
}

struct BoardActivity: Identifiable, Codable, Equatable, Sendable {
    var id = UUID()
    var at = Date()
    /// "You", "Luna", or the agent's name.
    var who: String
    var what: String
}

/// A comment on a ticket: what an agent did, what you said back.
struct BoardComment: Identifiable, Codable, Equatable, Sendable {
    enum Author: String, Codable, Sendable { case you, agent, luna }
    enum Kind: String, Codable, Sendable {
        /// Where things stand, at the end of a turn.
        case summary
        /// Said on its own.
        case note
        /// The agent asked; the thread keeps it after it is answered.
        case question
        /// Your reply, sent to the agent.
        case answer
        /// A state change: started, moved, waiting.
        case status
    }
    var id = UUID()
    var at = Date()
    var author: Author
    /// The harness's or agent's name for an agent's comment: "orc flow".
    var name: String? = nil
    /// Markdown.
    var body: String
    var kind: Kind = .note
    var runId: UUID? = nil
}

extension BoardComment {
    /// An author or kind a newer Luna wrote reads as Luna's note.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        at = try c.decodeIfPresent(Date.self, forKey: .at) ?? Date()
        author = c.lenient(Author.self, forKey: .author) ?? .luna
        name = try c.decodeIfPresent(String.self, forKey: .name)
        body = try c.decodeIfPresent(String.self, forKey: .body) ?? ""
        kind = c.lenient(Kind.self, forKey: .kind) ?? .note
        runId = try c.decodeIfPresent(UUID.self, forKey: .runId)
    }
}

/// Where a task came from.
enum TaskSource: String, Codable, Sendable {
    case you, capture, github, event, template, recurrence, board
    /// Made from a Jira issue (the machine's Jira intake); an older Luna reads it as `.you`.
    case jira
    /// Made from a Slack thread (Inbox → Slack's Make a ticket); an older Luna reads it as `.you`.
    case slack
    /// Made from a Teams post or chat (Inbox → Teams' Make a ticket); an older Luna reads it as `.you`.
    case teams
}

struct BoardTask: Identifiable, Codable, Equatable, Sendable {
    var id = UUID()
    /// The number within its project (LUNA-14); 0 for a task with no project.
    var number: Int
    var title: String
    /// The notes, and the agent's first prompt after the title.
    var brief = ""
    /// Its status: the board's column it sits in. Apart from its day.
    var columnId: String
    var kind: BoardTaskKind = .task
    var priority: BoardPriority = .none
    var labels: [String] = []
    var agent: AgentKind = .claudeCode
    /// The engine this ticket picked (`HarnessChoice`), over its project's
    /// and its recipe's; nil = it picked none. `agent` stays what last ran it.
    var engine: HarnessChoice? = nil
    var model: String? = nil
    var mode: String? = nil
    var effort: String? = nil
    /// Subtasks: the steps, ticked as they are done.
    var checklist: [BoardCheck] = []
    /// Acceptance criteria: what must be true for the task to be done. An
    /// agent reads them as the brief's Acceptance.
    var acceptance: [BoardCheck] = []
    var runs: [BoardRun] = []
    var branch: String? = nil
    var pullRequest: BoardPullRequest? = nil
    /// Position within its column; a move lands between its neighbours.
    var order: Double
    var createdAt = Date()
    var updatedAt = Date()
    var activity: [BoardActivity] = []

    // The planner's
    var projectId: UUID? = nil
    /// The day it is planned for, `yyyy-MM-dd`; nil = not scheduled. The
    /// Today view shows it on that day; the board by its column.
    var day: String? = nil
    /// Its place among that day's cards in the Today view; its column's order when nil.
    var dayOrder: Double? = nil
    /// Its timebox on that day, in minutes after midnight.
    var startMinute: Int? = nil
    var estimateMinutes: Int? = nil
    /// Time spent, from focus and the timer.
    var actualSeconds: Int = 0
    /// Seconds focused on it by day (`yyyy-MM-dd`), the last 30 days: the
    /// Focus tab's week splits its bars by project from these.
    var focusLog: [String: Int] = [:]
    /// When the result is due: apart from the day it is worked on.
    var dueAt: Date? = nil
    var completedAt: Date? = nil
    /// When it entered its stage: the stage clock starts here. Nil before clocks: its last move, else its creation.
    var stageSince: Date? = nil
    /// A budget for this ticket alone, after you raised it; nil = the board's.
    var budgetUSD: Double? = nil
    /// How many times rollover moved it.
    var rolledCount: Int = 0
    /// The last time rollover moved it: the day it was left open on, and the
    /// day it went to. Yesterday's review reads it, so a card rolled onto
    /// today still counts as what yesterday left undone.
    var lastRoll: BoardRoll? = nil
    var recurrenceId: UUID? = nil
    /// An EventKit event it was made from.
    var eventRef: String? = nil
    /// What outside the board it stands for: "github:owner/repo#12".
    var externalRef: String? = nil
    var source: TaskSource = .you
    var comments: [BoardComment] = []
    /// The Jira issue it carries, at most one (`JiraLink`).
    var jira: JiraLink? = nil
    /// What the Luna machine says of it, on the machine's board; nil on yours.
    var machine: BoardMachineFacts? = nil

    var isDone: Bool { completedAt != nil }

    /// What views, ordering and Start's queue read: the priority you set, else triage's. `priority` stays yours alone,
    /// the only one the machine is ever sent (`MachineBoardChanges`).
    var effectivePriority: BoardPriority { priority != .none ? priority : (BoardPriority.triage(machine?.triagePriority) ?? .none) }
    /// "P2" when the shown priority is triage's (none set by you), else nil.
    var priorityFromTriage: String? { priority == .none && BoardPriority.triage(machine?.triagePriority) != nil ? machine?.triagePriority : nil }
}

/// A roll: from the day a card was left open on, onto the day rollover moved it to.
struct BoardRoll: Codable, Equatable, Sendable {
    var from: String
    var onto: String
}

extension BoardTask {
    init(number: Int, title: String, brief: String = "", columnId: String, kind: BoardTaskKind = .task, priority: BoardPriority = .none,
         labels: [String] = [], agent: AgentKind = .claudeCode, model: String? = nil, mode: String? = nil, effort: String? = nil,
         checklist: [BoardCheck] = [], order: Double) {
        self.number = number; self.title = title; self.brief = brief; self.columnId = columnId; self.kind = kind
        self.priority = priority; self.labels = labels; self.agent = agent; self.model = model; self.mode = mode
        self.effort = effort; self.checklist = checklist; self.order = order
    }

    /// Boards written before kinds have no `kind`: those cards are tasks.
    /// Anything the planner added is read when it is there. A kind, priority,
    /// agent or source a newer Luna wrote takes its default: one value never
    /// loses the whole task.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        number = try c.decodeIfPresent(Int.self, forKey: .number) ?? 0
        title = try c.decode(String.self, forKey: .title)
        brief = try c.decodeIfPresent(String.self, forKey: .brief) ?? ""
        columnId = try c.decodeIfPresent(String.self, forKey: .columnId) ?? BoardStage.intake.rawValue
        kind = c.lenient(BoardTaskKind.self, forKey: .kind) ?? .task
        priority = c.lenient(BoardPriority.self, forKey: .priority) ?? .none
        labels = try c.decodeIfPresent([String].self, forKey: .labels) ?? []
        agent = c.lenient(AgentKind.self, forKey: .agent) ?? .claudeCode
        engine = c.choice(forKey: .engine)
        model = try c.decodeIfPresent(String.self, forKey: .model)
        mode = try c.decodeIfPresent(String.self, forKey: .mode)
        effort = try c.decodeIfPresent(String.self, forKey: .effort)
        checklist = try c.decodeIfPresent([BoardCheck].self, forKey: .checklist) ?? []
        acceptance = try c.decodeIfPresent([BoardCheck].self, forKey: .acceptance) ?? []
        runs = try c.decodeIfPresent([BoardRun].self, forKey: .runs) ?? []
        branch = try c.decodeIfPresent(String.self, forKey: .branch)
        pullRequest = try c.decodeIfPresent(BoardPullRequest.self, forKey: .pullRequest)
        order = try c.decodeIfPresent(Double.self, forKey: .order) ?? 0
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
        activity = try c.decodeIfPresent([BoardActivity].self, forKey: .activity) ?? []
        projectId = try c.decodeIfPresent(UUID.self, forKey: .projectId)
        day = try c.decodeIfPresent(String.self, forKey: .day)
        startMinute = try c.decodeIfPresent(Int.self, forKey: .startMinute)
        dayOrder = try c.decodeIfPresent(Double.self, forKey: .dayOrder)
        estimateMinutes = try c.decodeIfPresent(Int.self, forKey: .estimateMinutes)
        actualSeconds = try c.decodeIfPresent(Int.self, forKey: .actualSeconds) ?? 0
        focusLog = (try? c.decodeIfPresent([String: Int].self, forKey: .focusLog)) ?? [:]
        dueAt = try c.decodeIfPresent(Date.self, forKey: .dueAt)
        completedAt = try c.decodeIfPresent(Date.self, forKey: .completedAt)
        stageSince = try c.decodeIfPresent(Date.self, forKey: .stageSince)
        budgetUSD = try c.decodeIfPresent(Double.self, forKey: .budgetUSD)
        rolledCount = try c.decodeIfPresent(Int.self, forKey: .rolledCount) ?? 0
        lastRoll = try c.decodeIfPresent(BoardRoll.self, forKey: .lastRoll)
        recurrenceId = try c.decodeIfPresent(UUID.self, forKey: .recurrenceId)
        eventRef = try c.decodeIfPresent(String.self, forKey: .eventRef)
        externalRef = try c.decodeIfPresent(String.self, forKey: .externalRef)
        source = c.lenient(TaskSource.self, forKey: .source) ?? .you
        comments = try c.decodeIfPresent([BoardComment].self, forKey: .comments) ?? []
        // A link that can't be read is no link, never a lost task.
        jira = (try? c.decodeIfPresent(JiraLink.self, forKey: .jira)) ?? nil
        machine = (try? c.decodeIfPresent(BoardMachineFacts.self, forKey: .machine)) ?? nil
    }
}

/// A project: a name, a prefix and a colour any task can carry. With a folder
/// on this Mac (`ProjectFolders`) its tickets can be started.
struct BoardProject: Identifiable, Codable, Equatable, Sendable {
    var id = UUID()
    var name: String
    /// The ticket id's prefix: LUNA-14.
    var prefix: String
    /// An index into the fixed label palette (`BoardPalette`).
    var hue = 0
    /// The recipe Start runs (`HarnessRecipe.id`).
    var harnessId: String = HarnessRecipe.claudeCodeId
    /// The engine its tickets run on (`HarnessChoice`), over the recipe's;
    /// nil = the recipe's. A ticket can pick another.
    var engine: HarnessChoice? = nil
    var model: String? = nil
    var mode: String? = nil
    var effort: String? = nil
    /// How many of its tickets may run at once; a further Start waits its turn.
    var maxRuns = 2
    /// Whether a run gets a worktree of its own beside the repository (Labs: Session tools).
    var runWorktree: RunWorktree = .default
    var archived = false
    /// Switched off on the Harness (its `active` false): no new work there; its tickets leave the board and Today until
    /// it is picked in the Filter, and New task doesn't offer it.
    var paused = false
    /// What its runs may spend in a month; nil = no limit.
    var monthBudgetUSD: Double? = nil

    init(id: UUID = UUID(), name: String, prefix: String? = nil, hue: Int = 0) {
        self.id = id
        self.name = name
        self.prefix = prefix ?? BoardLogic.prefix(forFolder: name)
        self.hue = hue
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        prefix = try c.decodeIfPresent(String.self, forKey: .prefix) ?? BoardLogic.prefix(forFolder: name)
        hue = try c.decodeIfPresent(Int.self, forKey: .hue) ?? 0
        harnessId = try c.decodeIfPresent(String.self, forKey: .harnessId) ?? HarnessRecipe.claudeCodeId
        engine = c.choice(forKey: .engine)
        model = try c.decodeIfPresent(String.self, forKey: .model)
        mode = try c.decodeIfPresent(String.self, forKey: .mode)
        effort = try c.decodeIfPresent(String.self, forKey: .effort)
        maxRuns = try c.decodeIfPresent(Int.self, forKey: .maxRuns) ?? 2
        runWorktree = c.lenient(RunWorktree.self, forKey: .runWorktree) ?? .default
        archived = try c.decodeIfPresent(Bool.self, forKey: .archived) ?? false
        paused = try c.decodeIfPresent(Bool.self, forKey: .paused) ?? false
        monthBudgetUSD = try c.decodeIfPresent(Double.self, forKey: .monthBudgetUSD)
    }

}

/// A label: a name and a hue from the fixed palette, the same for every buddy.
struct BoardLabel: Identifiable, Codable, Equatable, Sendable {
    var id: String { name }
    var name: String
    var hue = 0
    /// Left out of a day's capacity: Personal does not fill the workday.
    var excludedFromCapacity = false
}

/// A task's reusable shape, dragged onto a column or a time.
struct BoardTemplate: Identifiable, Codable, Equatable, Sendable {
    var id = UUID()
    var title: String
    var brief = ""
    var estimateMinutes: Int? = nil
    var priority: BoardPriority = .none
    var labels: [String] = []
    var subtasks: [String] = []
    var projectId: UUID? = nil
}

/// How a recurring task repeats.
enum RecurrenceRule: Codable, Equatable, Hashable, Sendable {
    case daily
    case weekdays
    /// On these weekdays: 1 = Sunday … 7 = Saturday.
    case weekly([Int])
    case everyNDays(Int)
    /// On this day of the month; past the month's end, its last day.
    case monthly(Int)

    var label: String {
        switch self {
        case .daily:              "Every day"
        case .weekdays:           "Every weekday"
        case .weekly(let days):
            days.count == 1 ? "Every \(Calendar.current.weekdaySymbols[max(0, min(6, days[0] - 1))])"
                : "Weekly on " + days.sorted().map { Calendar.current.shortWeekdaySymbols[max(0, min(6, $0 - 1))] }.joined(separator: ", ")
        case .everyNDays(let n):  n == 1 ? "Every day" : "Every \(n) days"
        case .monthly(let d):     "Monthly on day \(d)"
        }
    }
}

/// A recurring task: the rule, and the task it makes on each day it falls.
struct BoardRecurrence: Identifiable, Codable, Equatable, Sendable {
    var id = UUID()
    var rule: RecurrenceRule
    /// The first day it falls on or after, `yyyy-MM-dd`.
    var startDay: String
    /// Set: each copy is timeboxed at this minute.
    var atMinute: Int? = nil
    var template: BoardTemplate
    /// No copies after this day.
    var stoppedAfter: String? = nil
}

/// The board's own settings: rollover, the timebox, the rituals, which of the
/// optional features show.
struct BoardSettings: Codable, Equatable, Sendable {
    var rollover = true
    /// A day's capacity: minutes of estimated work the Today view and the
    /// planning ritual check each day against. 0 = none.
    var workdayMinutes = 360
    /// Rolled tasks go to the top of the day instead of the bottom.
    var rollToTop = false
    /// Recurring tasks roll too.
    var rollRecurring = false
    /// Rollover stops for a task this many days late.
    var rollLimitDays = 14
    /// The timebox's grid, in minutes.
    var snapMinutes = 15
    var dayStartsAt = 8 * 60
    var dayEndsAt = 19 * 60
    var rituals = true
    var planningAt = 9 * 60
    var shutdownAt = 18 * 60
    var dueDates = true
    var templates = true
    var aiSuggestions = true
    /// The day the day was planned, or its prompt put off ("Not today"): no planning prompt or line again that day.
    var plannedOn: String? = nil
    /// The day it was shut down, or its prompt put off: no shutdown prompt that day, and the plan's lines stay quiet.
    var shutDownOn: String? = nil

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = BoardSettings()
        rollover = try c.decodeIfPresent(Bool.self, forKey: .rollover) ?? d.rollover
        workdayMinutes = try c.decodeIfPresent(Int.self, forKey: .workdayMinutes) ?? d.workdayMinutes
        rollToTop = try c.decodeIfPresent(Bool.self, forKey: .rollToTop) ?? d.rollToTop
        rollRecurring = try c.decodeIfPresent(Bool.self, forKey: .rollRecurring) ?? d.rollRecurring
        rollLimitDays = try c.decodeIfPresent(Int.self, forKey: .rollLimitDays) ?? d.rollLimitDays
        snapMinutes = try c.decodeIfPresent(Int.self, forKey: .snapMinutes) ?? d.snapMinutes
        dayStartsAt = try c.decodeIfPresent(Int.self, forKey: .dayStartsAt) ?? d.dayStartsAt
        dayEndsAt = try c.decodeIfPresent(Int.self, forKey: .dayEndsAt) ?? d.dayEndsAt
        rituals = try c.decodeIfPresent(Bool.self, forKey: .rituals) ?? d.rituals
        planningAt = try c.decodeIfPresent(Int.self, forKey: .planningAt) ?? d.planningAt
        shutdownAt = try c.decodeIfPresent(Int.self, forKey: .shutdownAt) ?? d.shutdownAt
        dueDates = try c.decodeIfPresent(Bool.self, forKey: .dueDates) ?? d.dueDates
        templates = try c.decodeIfPresent(Bool.self, forKey: .templates) ?? d.templates
        aiSuggestions = try c.decodeIfPresent(Bool.self, forKey: .aiSuggestions) ?? d.aiSuggestions
        plannedOn = try c.decodeIfPresent(String.self, forKey: .plannedOn)
        shutDownOn = try c.decodeIfPresent(String.self, forKey: .shutDownOn)
    }
}

struct BoardViewOptions: Codable, Equatable, Sendable {
    enum Layout: String, Codable, CaseIterable, Sendable { case board, list }
    enum GroupBy: String, Codable, CaseIterable, Sendable {
        case status, project, kind, agent, priority, label
        var label: String {
            switch self {
            case .status: "Stage"
            case .kind:   "Type"
            default:      rawValue.capitalized
            }
        }
    }
    enum Order: String, Codable, CaseIterable, Sendable {
        /// Priority first, then your order inside a level: the study's default.
        case priorityFirst, manual, updated, priority, created
        var label: String { self == .priorityFirst ? "Priority, then yours" : rawValue.capitalized }
        /// A drag can place a card: your order is kept (inside its level when priority leads).
        var takesDrops: Bool { self == .manual || self == .priorityFirst }
    }
    enum DoneWindow: String, Codable, CaseIterable, Sendable {
        case week, all, none
        var label: String {
            switch self {
            case .week: "This week"
            case .all:  "All"
            case .none: "None"
            }
        }
    }
    var layout: Layout = .board
    var groupBy: GroupBy = .status
    var order: Order = .priorityFirst
    var doneWindow: DoneWindow = .week
    /// Which card properties show: id, type, priority, pr, labels, branch, updated, effort, estimate, project.
    var properties: Set<String> = ["id", "type", "priority", "pr", "labels", "estimate", "project"]
    var showRuns = true
    var showCost = true

    /// Display's "On cards", in the study's order; cost is its own switch.
    /// Priority is not one: it always leads a card.
    static let allProperties = ["id", "project", "labels", "estimate", "pr", "type", "branch", "effort", "updated"]

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = BoardViewOptions()
        // A layout, grouping, order or window a newer Luna added takes the default.
        layout = c.lenient(Layout.self, forKey: .layout) ?? d.layout
        groupBy = c.lenient(GroupBy.self, forKey: .groupBy) ?? d.groupBy
        order = c.lenient(Order.self, forKey: .order) ?? d.order
        doneWindow = c.lenient(DoneWindow.self, forKey: .doneWindow) ?? d.doneWindow
        properties = try c.decodeIfPresent(Set<String>.self, forKey: .properties) ?? d.properties
        showRuns = try c.decodeIfPresent(Bool.self, forKey: .showRuns) ?? d.showRuns
        showCost = try c.decodeIfPresent(Bool.self, forKey: .showCost) ?? d.showCost
    }
}

/// A focus block on a day: a time kept for focus, on a ticket or on none
/// (Plan my day places them, Keep keeps them; state JSON, no CloudKit change).
struct BoardFocusBlock: Identifiable, Codable, Equatable, Sendable {
    var id = UUID()
    /// `yyyy-MM-dd`.
    var day: String
    /// Minutes after midnight.
    var startMinute: Int
    var minutes: Int
    /// The ticket it is for; the notch's offer starts focus on it.
    var taskId: UUID? = nil

    var endMinute: Int { startMinute + minutes }
}

/// The one board: every task, the columns they move through, the projects
/// they belong to.
struct Board: Codable, Equatable, Sendable {
    var tasks: [BoardTask] = []
    var projects: [BoardProject] = []
    var labels: [BoardLabel] = []
    var templates: [BoardTemplate] = []
    var recurrences: [BoardRecurrence] = []
    /// Harnesses written in Settings; the built-in and plugin ones are found, not kept.
    var harnesses: [HarnessRecipe] = []
    var view = BoardViewOptions()
    var settings = BoardSettings()
    /// Filters you saved as views: the sidebar lists them under Views.
    var savedViews: [BoardSavedView] = []
    /// Focus blocks kept from Plan my day: the timeline draws them in focus
    /// red, and the notch offers to start focus as each begins.
    var focusBlocks: [BoardFocusBlock] = []
    /// The stages folded to a rail (Done, by default).
    var collapsed: Set<BoardStage> = [.done]
    /// Each stage's cards in the order you put them (`board_order` on the machine), by the stage's raw value.
    var columnOrder: [String: [UUID]] = [:]
    /// Whether it can be reached, and when it was read; nil before the machine said.
    var machine: BoardMachineState? = nil

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tasks = try c.decodeIfPresent([BoardTask].self, forKey: .tasks) ?? []
        projects = try c.decodeIfPresent([BoardProject].self, forKey: .projects) ?? []
        labels = try c.decodeIfPresent([BoardLabel].self, forKey: .labels) ?? []
        templates = try c.decodeIfPresent([BoardTemplate].self, forKey: .templates) ?? []
        recurrences = try c.decodeIfPresent([BoardRecurrence].self, forKey: .recurrences) ?? []
        harnesses = try c.decodeIfPresent([HarnessRecipe].self, forKey: .harnesses) ?? []
        view = try c.decodeIfPresent(BoardViewOptions.self, forKey: .view) ?? BoardViewOptions()
        settings = try c.decodeIfPresent(BoardSettings.self, forKey: .settings) ?? BoardSettings()
        // One at a time: a view that can't be read is left out, never the rest.
        savedViews = ((try? c.decodeIfPresent([Lossy<BoardSavedView>].self, forKey: .savedViews)) ?? []).compactMap(\.value)
        focusBlocks = ((try? c.decodeIfPresent([Lossy<BoardFocusBlock>].self, forKey: .focusBlocks)) ?? []).compactMap(\.value)
        columnOrder = (try? c.decodeIfPresent([String: [UUID]].self, forKey: .columnOrder)) ?? [:]
        collapsed = Set(((try? c.decodeIfPresent([String].self, forKey: .collapsed)) ?? [BoardStage.done.rawValue]).compactMap(BoardStage.init(rawValue:)))
        machine = (try? c.decodeIfPresent(BoardMachineState.self, forKey: .machine)) ?? nil
    }

    /// A machine is set up: with none, the board, Today and the Inbox say "Connect a Harness".
    var hasMachine: Bool { machine?.setUp == true }

    func project(_ id: UUID?) -> BoardProject? {
        guard let id else { return nil }
        return projects.first { $0.id == id }
    }

    /// The ticket id, "LUNA-14", or nil for a task with no project. The machine names its own; a ticket it hasn't answered yet, or an older machine, is named by its project here.
    func displayId(of task: BoardTask) -> String? {
        if let id = task.machine?.identifier { return id }
        guard let p = project(task.projectId), task.number > 0 else { return nil }
        return BoardLogic.displayId(prefix: p.prefix, number: task.number)
    }

}

/// A filter you named: the sidebar's own view.
struct BoardSavedView: Identifiable, Codable, Equatable, Sendable {
    var id = UUID()
    var name: String
    var filter: BoardLogic.Filter

    /// The sidebar's own views' names, and the old "Waiting on you" (the
    /// Inbox now, which a filter naming it opens): a saved view never takes one.
    nonisolated static let reserved = ["Everything", "Agents working", "Due soon", "Waiting on you"]

    nonisolated static func isReserved(_ name: String) -> Bool {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return reserved.contains { $0.caseInsensitiveCompare(n) == .orderedSame }
    }
}

extension KeyedDecodingContainer {
    /// A value saved as its raw string, read leniently: nil when it is
    /// missing, not a string, or one this Luna doesn't know (a newer Luna's).
    func lenient<T: RawRepresentable>(_ type: T.Type, forKey key: Key) -> T? where T.RawValue == String {
        (try? decodeIfPresent(String.self, forKey: key)).flatMap(T.init(rawValue:))
    }
}

/// One element of a list read leniently: nil when it can't be decoded.
struct Lossy<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}

/// The fixed palette labels and projects take their hue from: categorical,
/// the same for every buddy (CLAUDE.md, Theme).
enum BoardPalette {
    static let hexes = ["#7C6CF0", "#E0803A", "#2E9E8F", "#D9558B", "#4C8DF6", "#C9A227", "#8A8F98", "#5FAF4E"]
    static func hex(_ hue: Int) -> String { hexes[((hue % hexes.count) + hexes.count) % hexes.count] }
    /// Each swatch's name, for VoiceOver, in the palette's order.
    static let names = ["Violet", "Orange", "Teal", "Pink", "Blue", "Gold", "Grey", "Green"]
}
