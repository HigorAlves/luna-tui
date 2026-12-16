import Foundation

/// A person's edit of a ticket, by field: the ones `PATCH /tasks/{id}` takes and the ones
/// `PATCH …/plan-fields` takes. What the machine owns, and what this build doesn't know, is never in
/// one. Pure.
public struct TicketEdit: Equatable, Sendable {
    public typealias Changes = Mirror<MachineTicket>.Changes

    /// The route that takes a field.
    public enum Route: CaseIterable, Sendable { case text, plan }

    public private(set) var text: Changes
    public private(set) var plan: Changes

    public init() { (text, plan) = ([:], [:]) }

    /// Fields by name, well shaped, or none of them.
    public init(_ changes: Changes) throws {
        let planned = changes.filter { TicketPlan.Field(rawValue: $0.key) != nil }
        let patch = try TicketPatch(fields: changes.filter { planned[$0.key] == nil })
        let wrong = planned.filter { !TicketPlan.Field(rawValue: $0.key)!.takes($0.value) }.keys.sorted()
        guard wrong.isEmpty else { throw TicketPatch.Refused(wrongShape: wrong) }
        text = Dictionary(uniqueKeysWithValues: patch.changes.map { ($0.key.rawValue, $0.value) })
        plan = planned
    }

    public var isEmpty: Bool { text.isEmpty && plan.isEmpty }
    /// All of it, as a `Mirror` shows it.
    public var changes: Changes { text.merging(plan) { $1 } }

    public func part(_ route: Route) -> Changes {
        switch route {
        case .text: text
        case .plan: plan
        }
    }

    /// The same, less what already reads so on the ticket.
    public func less(_ ticket: MachineTicket) -> TicketEdit {
        var edit = self
        let same = { (field: String, value: WireValue) in ticket.personValue(field) == value }
        edit.text = text.filter { !same($0.key, $0.value) }
        edit.plan = plan.filter { !same($0.key, $0.value) }
        return edit
    }
}

extension TicketPlan.Field {
    /// Whether a value is one this field takes; null clears any of them.
    func takes(_ value: WireValue) -> Bool {
        switch (self, value) {
        case (_, .null): true
        case (.labels, .array(let list)): list.allSatisfy { if case .string = $0 { true } else { false } }
        case (.estimateMinutes, .int(let n)), (.startMinute, .int(let n)): n >= 0
        case (.order, .int), (.order, .double), (.dayOrder, .int), (.dayOrder, .double): true
        case (.manualPriority, .string(let s)): TicketPlan.Priority(rawValue: s).map { $0 != .unknown } ?? false
        case (.projectId, .string), (.dueAt, .string), (.day, .string), (.recurrenceId, .string), (.eventRef, .string), (.recipeId, .string): true
        default: false
        }
    }
}

extension MachineTicket {
    /// What a person may edit of it, by field, as the machine writes it; nil for a field that isn't one.
    func personValue(_ field: String) -> WireValue? {
        func text(_ s: String?) -> WireValue { s.map(WireValue.string) ?? .null }
        func number(_ n: Int?) -> WireValue { n.map(WireValue.int) ?? .null }
        func real(_ n: Double?) -> WireValue { n.map(WireValue.double) ?? .null }
        if let field = TicketPatch.Field(rawValue: field) {
            switch field {
            case .title: return .string(title)
            case .description: return .string(description ?? "")
            case .criteria: return .array(criteria.map(WireValue.string))
            case .repo: return text(repo)
            case .repoPath: return nil
            }
        }
        switch TicketPlan.Field(rawValue: field) {
        case .projectId: return text(plan.projectId)
        case .labels: return .array(plan.labels.map(WireValue.string))
        case .dueAt: return text(plan.dueAt)
        case .manualPriority: return .string((plan.manualPriority ?? .none).rawValue)
        case .estimateMinutes: return number(plan.estimateMinutes)
        case .day: return text(plan.day)
        case .dayOrder: return real(plan.dayOrder)
        case .startMinute: return number(plan.startMinute)
        case .order: return real(plan.order)
        case .recurrenceId: return text(plan.recurrenceId)
        case .eventRef: return plan.eventRef ?? .null
        case .recipeId: return text(plan.recipeId)
        case nil: return nil
        }
    }

    /// The ticket with a person's fields set, as a `Mirror` shows an edit on its way.
    public mutating func set(_ changes: TicketEdit.Changes) {
        for (field, value) in changes {
            let text = value.string
            switch TicketPatch.Field(rawValue: field) {
            case .title: title = text ?? title
            case .description: description = text
            case .criteria: if let list = value.strings { criteria = list }
            case .repo: repo = text
            case .repoPath: break
            case nil:
                switch TicketPlan.Field(rawValue: field) {
                case .projectId: plan.projectId = text
                case .labels: plan.labels = value.strings ?? []
                case .dueAt: plan.dueAt = text
                case .manualPriority: plan.manualPriority = text.flatMap(TicketPlan.Priority.init(rawValue:)) ?? TicketPlan.Priority.none
                case .estimateMinutes: plan.estimateMinutes = value.int
                case .day: plan.day = text
                case .dayOrder: plan.dayOrder = value.number
                case .startMinute: plan.startMinute = value.int
                case .order: plan.order = value.number
                case .recurrenceId: plan.recurrenceId = text
                case .eventRef: plan.eventRef = value == .null ? nil : value
                case .recipeId: plan.recipeId = text
                case nil: break
                }
            }
        }
    }
}

// MARK: - Reading what the machine says without a shape

extension WireValue {
    public subscript(key: String) -> WireValue? { if case .object(let o) = self { o[key] } else { nil } }
    public subscript(index: Int) -> WireValue? { if case .array(let a) = self, a.indices.contains(index) { a[index] } else { nil } }
    /// A list's elements; none of anything else.
    public var list: [WireValue] { if case .array(let a) = self { a } else { [] } }
    /// A list of text, whole; nil for anything else.
    public var strings: [String]? {
        guard case .array(let a) = self else { return nil }
        let texts = a.compactMap(\.string)
        return texts.count == a.count ? texts : nil
    }
    public var int: Int? { if case .int(let n) = self { n } else if case .double(let d) = self { Int(exactly: d) } else { nil } }
    public var number: Double? { if case .int(let n) = self { Double(n) } else if case .double(let d) = self { d } else { nil } }
    public var bool: Bool? { if case .bool(let b) = self { b } else { nil } }
    /// Text with something in it.
    public var text: String? { string.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 } }
}
