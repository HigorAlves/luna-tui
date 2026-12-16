import Foundation

extension MirrorBook where Value == MachineTicket {
    /// A message about a ticket; false when it is another's.
    @discardableResult
    public mutating func heard(_ message: StreamMessage) -> Bool {
        switch message {
        case .taskUpdated(let task):
            guard let ticket = task.ticket else { return false }
            keep(ticket)
        case .taskDeleted(let id, let seq): gone(id, version: seq ?? self[id].version ?? 0)
        default: return false
        }
        return true
    }

    /// An answer's ticket: a decision's, a move's, one just made.
    public mutating func keep(_ ticket: MachineTicket) {
        heard(ticket.id, ticket, version: ticket.seq ?? self[ticket.id].version ?? 0)
    }

    /// The machine's list, asked for at `askedAt`.
    public mutating func adopt(_ list: [MachineTicket], askedAt: Int) {
        adopt(list.map { ($0.id, $0, $0.seq ?? 0) }, askedAt: askedAt)
    }
}

/// The tickets' comments and subtasks. Pure.
public struct TicketNotes: Sendable {
    /// For `Mirror.send`: `\.notes.comments["id"]`.
    public var comments = MirrorBook<TicketComment>()
    public var subtasks = MirrorBook<TicketSubtask>()

    public init() {}

    /// Oldest first.
    public func comments(of ticket: String) -> [TicketComment] {
        comments.visible.values.filter { $0.taskId == ticket }.sorted(by: Self.older)
    }

    public func subtasks(of ticket: String) -> [TicketSubtask] {
        subtasks.visible.values.filter { $0.taskId == ticket }.sorted(by: Self.earlier)
    }

    /// Every ticket's at once: asking `of` for each of hundreds goes through them all each time.
    public func commentsByTicket() -> [String: [TicketComment]] {
        Dictionary(grouping: comments.visible.values, by: \.taskId).mapValues { $0.sorted(by: Self.older) }
    }

    public func subtasksByTicket() -> [String: [TicketSubtask]] {
        Dictionary(grouping: subtasks.visible.values, by: \.taskId).mapValues { $0.sorted(by: Self.earlier) }
    }

    private static func older(_ a: TicketComment, _ b: TicketComment) -> Bool { (a.at ?? "", a.seq ?? 0, a.id) < (b.at ?? "", b.seq ?? 0, b.id) }
    private static func earlier(_ a: TicketSubtask, _ b: TicketSubtask) -> Bool { (a.order ?? .infinity, a.id) < (b.order ?? .infinity, b.id) }

    /// A message on the stream; false when it is none of theirs.
    @discardableResult
    public mutating func heard(_ message: StreamMessage) -> Bool {
        switch message {
        case .entityUpdated(let entity) where entity.kind == .comment:
            guard let comment: TicketComment = try? entity.decoded() else { return false }
            comments.heard(entity.id, comment, version: entity.seq)
        case .entityUpdated(let entity) where entity.kind == .subtask:
            guard let subtask: TicketSubtask = try? entity.decoded() else { return false }
            subtasks.heard(entity.id, subtask, version: entity.seq)
        case .entityDeleted(.comment, let id, let seq): comments.gone(id, version: seq)
        case .entityDeleted(.subtask, let id, let seq): subtasks.gone(id, version: seq)
        // A ticket that is gone took its own with it.
        case .taskDeleted(let id, _):
            for row in comments(of: id) { comments.gone(row.id, version: comments[row.id].version ?? 0) }
            for row in subtasks(of: id) { subtasks.gone(row.id, version: subtasks[row.id].version ?? 0) }
        default: return false
        }
        return true
    }

    public mutating func adopt(comments list: [TicketComment], askedAt: Int) { comments.adopt(list.map { ($0.id, $0, $0.seq ?? 0) }, askedAt: askedAt) }
    public mutating func adopt(subtasks list: [TicketSubtask], askedAt: Int) { subtasks.adopt(list.map { ($0.id, $0, $0.seq ?? 0) }, askedAt: askedAt) }

    public mutating func forget() {
        comments.forget()
        subtasks.forget()
    }
}

/// A planner entity as Luna holds it: what of it a person may write, by field.
public protocol PlannerEntity: Decodable, Equatable, Sendable, Identifiable where ID == String {
    static var kind: StreamEntity.Kind { get }
    var seq: Int? { get }
    var fields: PlannerFields { get }
    mutating func set(_ changes: [String: WireValue])
}

/// An entity's fields as the machine writes them.
public struct PlannerFields: Equatable, Sendable {
    public let values: [String: WireValue]
    public init(_ values: [String: WireValue]) { self.values = values }
    /// Only what another reading has otherwise.
    public func changes(to other: [String: WireValue]) -> [String: WireValue] { other.filter { (values[$0.key] ?? .null) != $0.value } }
}

/// The planner's entities, each kind its own book. Pure.
public struct PlannerBook: Sendable {
    public var projects = MirrorBook<PlannerProject>()
    public var labels = MirrorBook<PlannerLabel>()
    public var templates = MirrorBook<PlannerTemplate>()
    public var recurrences = MirrorBook<PlannerRecurrence>()
    public var views = MirrorBook<PlannerView>()
    public var days = MirrorBook<PlannerDay>()
    public var recipes = MirrorBook<PlannerRecipe>()
    public var focus = MirrorBook<PlannerFocus>()
    public var focusBlocks = MirrorBook<PlannerFocusBlock>()
    /// The machine listed its focus blocks: it keeps them, so the board's are its.
    public var keepsFocusBlocks = false
    public var boardOrders = MirrorBook<PlannerBoardOrder>()
    /// The machine listed its board orders: it keeps them, so the columns' order is theirs.
    public var keepsBoardOrder = false

    /// The kinds a full read asks for, one list each.
    public static let kinds: [StreamEntity.Kind] = [.project, .label, .template, .recurrence, .view, .day, .recipe, .focus]
    /// Read too, but a machine without them is no failed read: Luna keeps its own copy then.
    public static let optionalKinds: [StreamEntity.Kind] = [.focusBlock, .boardOrder]

    public init() {}

    /// The seconds focused on a ticket, by day.
    public func focusLog(of ticket: String) -> [String: Int] {
        focus.visible.values.filter { $0.taskId == ticket }.reduce(into: [:]) { $0[$1.day, default: 0] += $1.seconds }
    }

    /// `focusLog` of every ticket at once.
    public func focusLogs() -> [String: [String: Int]] {
        focus.visible.values.reduce(into: [:]) { logs, focus in
            guard let ticket = focus.taskId else { return }
            logs[ticket, default: [:]][focus.day, default: 0] += focus.seconds
        }
    }

    /// A message on the stream; false when it is none of the planner's.
    @discardableResult
    public mutating func heard(_ message: StreamMessage) -> Bool {
        switch message {
        case .entityUpdated(let entity):
            func keep<E: Decodable & Sendable>(_ book: inout MirrorBook<E>) -> Bool {
                guard let value: E = try? entity.decoded() else { return false }
                book.heard(entity.id, value, version: entity.seq)
                return true
            }
            switch entity.kind {
            case .project: return keep(&projects)
            case .label: return keep(&labels)
            case .template: return keep(&templates)
            case .recurrence: return keep(&recurrences)
            case .view: return keep(&views)
            case .day: return keep(&days)
            case .recipe: return keep(&recipes)
            case .focus: return keep(&focus)
            case .focusBlock: return keep(&focusBlocks)
            case .boardOrder: return keep(&boardOrders)
            case .comment, .subtask, .unknown: return false
            }
        case .entityDeleted(let kind, let id, let seq):
            switch kind {
            case .project: projects.gone(id, version: seq)
            case .label: labels.gone(id, version: seq)
            case .template: templates.gone(id, version: seq)
            case .recurrence: recurrences.gone(id, version: seq)
            case .view: views.gone(id, version: seq)
            case .day: days.gone(id, version: seq)
            case .recipe: recipes.gone(id, version: seq)
            case .focus: focus.gone(id, version: seq)
            case .focusBlock: focusBlocks.gone(id, version: seq)
            case .boardOrder: boardOrders.gone(id, version: seq)
            case .comment, .subtask, .unknown: return false
            }
            return true
        default: return false
        }
    }

    /// For a kind's list about to be asked.
    public func mark(of kind: StreamEntity.Kind) -> Int {
        switch kind {
        case .project: projects.mark
        case .label: labels.mark
        case .template: templates.mark
        case .recurrence: recurrences.mark
        case .view: views.mark
        case .day: days.mark
        case .recipe: recipes.mark
        case .focus: focus.mark
        case .focusBlock: focusBlocks.mark
        case .boardOrder: boardOrders.mark
        case .comment, .subtask, .unknown: 0
        }
    }

    /// An entity's own version.
    public func version(of kind: StreamEntity.Kind, _ id: String) -> Int? {
        switch kind {
        case .project: projects[id].version
        case .label: labels[id].version
        case .template: templates[id].version
        case .recurrence: recurrences[id].version
        case .view: views[id].version
        case .day: days[id].version
        case .recipe: recipes[id].version
        case .focus: focus[id].version
        case .focusBlock: focusBlocks[id].version
        case .boardOrder: boardOrders[id].version
        case .comment, .subtask, .unknown: nil
        }
    }

    /// A kind's list, asked for at `askedAt`; one that can't be read is left out.
    public mutating func adopt(_ kind: StreamEntity.Kind, items: [WireValue], askedAt: Int) throws {
        func take<E: Decodable & Sendable & Identifiable>(_ book: inout MirrorBook<E>) where E.ID == String {
            let rows = items.compactMap { item -> (id: String, value: E, version: Int)? in
                guard let value: E = try? item.decoded() else { return nil }
                return (value.id, value, item["seq"]?.int ?? 0)
            }
            book.adopt(rows, askedAt: askedAt)
        }
        switch kind {
        case .project: take(&projects)
        case .label: take(&labels)
        case .template: take(&templates)
        case .recurrence: take(&recurrences)
        case .view: take(&views)
        case .day: take(&days)
        case .recipe: take(&recipes)
        case .focus: take(&focus)
        case .focusBlock: take(&focusBlocks); keepsFocusBlocks = true
        case .boardOrder: take(&boardOrders); keepsBoardOrder = true
        case .comment, .subtask, .unknown: break
        }
    }

    public mutating func forget() {
        projects.forget(); labels.forget(); templates.forget(); recurrences.forget()
        views.forget(); days.forget(); recipes.forget(); focus.forget(); boardOrders.forget()
    }
}
