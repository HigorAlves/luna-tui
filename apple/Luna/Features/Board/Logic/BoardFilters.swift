import Foundation

/// The filter menu's categories, as the Luna UI Study's Filters page draws
/// them: each names what it filters, its options with live counts (what is
/// left with the rest applied), its value for the rail and the token bar.
enum BoardFilterCategory: String, CaseIterable, Identifiable, Sendable {
    case project, stage, type, priority, label, agent, runs, due

    var id: String { rawValue }

    var title: String {
        switch self {
        case .project: "Project"
        case .stage: "Stage"
        case .type: "Type"
        case .priority: "Priority"
        case .label: "Label"
        case .agent: "Agent"
        case .runs: "Runs"
        case .due: "Due"
        }
    }

    /// An SF Symbol.
    var symbol: String {
        switch self {
        case .project: "folder"
        case .stage: "rectangle.split.3x1"
        case .type: "square.on.square"
        case .priority: "cellularbars"
        case .label: "tag"
        case .agent: "person.crop.circle"
        case .runs: "play.circle"
        case .due: "flag"
        }
    }

    struct Option: Identifiable, Equatable, Sendable {
        let id: String
        let title: String
        var symbol: String? = nil
        /// A project's or label's palette index.
        var hue: Int? = nil
    }

    /// The options, and any picked one that is no longer offered (an
    /// archived project, a label no card carries) so it can be seen and
    /// unticked.
    nonisolated func options(_ board: Board, keeping picked: Set<String> = []) -> [Option] {
        switch self {
        case .project:
            board.projects.filter { !$0.archived || picked.contains($0.id.uuidString) }
                .map { Option(id: $0.id.uuidString, title: $0.archived ? "\($0.name) (archived)" : $0.paused ? "\($0.name) (paused)" : $0.name, hue: $0.hue) }
                + picked.filter { id in !board.projects.contains { $0.id.uuidString == id } }.sorted()
                    .map { Option(id: $0, title: "A deleted project") }
        case .stage: BoardStage.allCases.map { Option(id: $0.rawValue, title: $0.name, symbol: $0.symbol) }
        case .type: BoardTaskKind.allCases.map { Option(id: $0.rawValue, title: $0.label, symbol: $0.symbol) }
        case .priority: BoardPriority.menuOrder.map { Option(id: $0.rawValue, title: $0.label, symbol: $0.symbol.name) }
        case .label:
            Array(Set(board.tasks.flatMap(\.labels)).union(picked)).sorted().map { l in
                Option(id: l, title: l, hue: board.labels.first { $0.name.caseInsensitiveCompare(l) == .orderedSame }?.hue)
            }
        case .agent: AgentKind.allCases.map { Option(id: $0.rawValue, title: $0.displayName) }
        case .runs: BoardLogic.Filter.Run.allCases.map { Option(id: $0.rawValue, title: Self.runTitle($0)) }
        case .due: BoardLogic.Filter.Due.allCases.map { Option(id: $0.rawValue, title: Self.dueTitle($0)) }
        }
    }

    nonisolated static func runTitle(_ r: BoardLogic.Filter.Run) -> String {
        switch r {
        case .running: "Running now"
        case .waiting: "Waiting on you"
        case .hasRun: "Has a run"
        case .never: "Never run"
        }
    }

    nonisolated static func dueTitle(_ d: BoardLogic.Filter.Due) -> String {
        switch d {
        case .overdue: "Overdue"
        case .soon: "Due soon"
        case .none: "No due date"
        }
    }

    /// The ids picked in this category.
    nonisolated func selected(_ f: BoardLogic.Filter) -> Set<String> {
        switch self {
        case .project: Set(f.projects.map(\.uuidString))
        case .stage: f.stages
        case .type: Set(f.kinds.map(\.rawValue))
        case .priority: Set(f.priorities.map(\.rawValue))
        case .label: f.labels
        case .agent: Set(f.agents.map(\.rawValue))
        case .runs: Set(f.runs.map(\.rawValue))
        case .due: Set(f.dues.map(\.rawValue))
        }
    }

    /// The filter with this category set to `ids`; a view it came from is left.
    nonisolated func setting(_ f: BoardLogic.Filter, to ids: Set<String>) -> BoardLogic.Filter {
        var out = f
        out.view = nil
        switch self {
        case .project: out.projects = Set(ids.compactMap(UUID.init(uuidString:)))
        case .stage: out.stages = ids
        case .type: out.kinds = Set(ids.compactMap(BoardTaskKind.init(rawValue:)))
        case .priority: out.priorities = Set(ids.compactMap(BoardPriority.init(rawValue:)))
        case .label: out.labels = ids
        case .agent: out.agents = Set(ids.compactMap(AgentKind.init(rawValue:)))
        case .runs: out.runs = Set(ids.compactMap(BoardLogic.Filter.Run.init(rawValue:)))
        case .due: out.dues = Set(ids.compactMap(BoardLogic.Filter.Due.init(rawValue:)))
        }
        return out
    }

    /// Ticks or unticks one option.
    nonisolated func toggling(_ f: BoardLogic.Filter, _ id: String) -> BoardLogic.Filter {
        var ids = selected(f)
        if ids.contains(id) { ids.remove(id) } else { ids.insert(id) }
        return setting(f, to: ids)
    }

    /// The token's value: "Any", one name, "Build, Verify", or a count past
    /// two; on the rail (`short`) a count past one, as the study draws it.
    nonisolated func value(_ f: BoardLogic.Filter, board: Board, short: Bool = false) -> String {
        let ids = selected(f)
        guard !ids.isEmpty else { return "Any" }
        let names = options(board, keeping: ids).filter { ids.contains($0.id) }.map(\.title)
        return names.count <= (short ? 1 : 2) ? names.joined(separator: ", ") : "\(names.count)"
    }

    /// How many cards an option would leave, with the rest of the filter applied.
    nonisolated func count(_ id: String, filter f: BoardLogic.Filter, tasks: [BoardTask], board: Board,
                           waiting: Set<UUID> = [], running: Set<UUID> = [], now: Date = Date()) -> Int {
        BoardLogic.filtered(tasks, board: board, filter: setting(f, to: [id]), waiting: waiting, running: running, now: now).count
    }

    /// What the counts count: the cards the board shows, open ones and Done
    /// inside its window, so a count is what ticking it shows.
    nonisolated static func countable(_ board: Board, now: Date = Date()) -> [BoardTask] {
        board.tasks.filter { !$0.isDone || BoardLogic.showsInDone($0, window: board.view.doneWindow, now: now) }
    }

    /// Every option's count, keyed "category:option": worked out once when
    /// the filter or the board changes, never as the pointer moves.
    nonisolated static func counts(filter f: BoardLogic.Filter, board: Board, waiting: Set<UUID> = [], running: Set<UUID> = [],
                                   now: Date = Date()) -> [String: Int] {
        let tasks = countable(board, now: now)
        var out: [String: Int] = [:]
        for c in allCases {
            for o in c.options(board, keeping: c.selected(f)) {
                out["\(c.rawValue):\(o.id)"] = c.count(o.id, filter: f, tasks: tasks, board: board, waiting: waiting, running: running, now: now)
            }
        }
        return out
    }

    /// The categories set in a filter, in the rail's order: the token bar.
    nonisolated static func active(_ f: BoardLogic.Filter) -> [BoardFilterCategory] {
        allCases.filter { !$0.selected(f).isEmpty }
    }
}
