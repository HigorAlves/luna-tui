import Foundation
import LunaMachine

/// What a change of the machine's board asks of the machine: each op one
/// request of its, or why it can't be one. Pure.
enum MachineBoardChange: Equatable {
    case create(BoardTask)
    case edit(UUID, TicketEdit.Changes)
    case comment(UUID, BoardComment)
    case addSubtask(UUID, BoardCheck, order: Double)
    case editSubtask(UUID, UUID, [String: WireValue])
    case deleteSubtask(UUID, UUID)
    case linkJira(UUID, JiraTyped), unlinkJira(UUID)
    /// Minutes that were focused: they already happened.
    case focus(UUID, seconds: Int, day: String)
    case make(StreamEntity.Kind, id: String, [String: WireValue])
    case change(StreamEntity.Kind, id: String, [String: WireValue])
    case remove(StreamEntity.Kind, id: String)
    case settings([String: WireValue])
    case budget(project: UUID, Double?)
    /// The machine doesn't hold it, or not from here.
    case refused(String)
}

enum MachineBoardChanges {
    /// The planner's ids the board doesn't carry: a label's, by its name.
    struct Ids {
        /// A label's id by its name, before and after the change.
        var labels: [String: String]
        /// The machine keeps the focus blocks: they go there, else they stay this Mac's.
        var focusBlocks = false
        /// The machine keeps the columns' manual order: it goes there.
        var boardOrder = false
        /// A new one's.
        var new: () -> String = { UUID().uuidString.lowercased() }
    }

    /// `ids.labels` takes the new labels' ids, so a ticket changed later wears them.
    static func between(_ before: Board, _ after: Board, ids: inout Ids) -> [MachineBoardChange] {
        var out: [MachineBoardChange] = []
        let was = ids.labels
        out += labels(before.labels, after.labels, ids: &ids)
        out += projects(before.projects, after.projects, ids)
        out += templates(before, after, was: was, ids)
        out += views(before.savedViews, after.savedViews)
        out += recipes(before.harnesses, after.harnesses)
        out += settings(before.settings, after.settings)
        out += client(before, after)
        if ids.focusBlocks { out += focusBlocks(before.focusBlocks, after.focusBlocks) }
        if ids.boardOrder { out += columnOrders(before.columnOrder, after.columnOrder) }
        let had = Dictionary(before.tasks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for task in after.tasks {
            guard let old = had[task.id] else { out.append(.create(task)); continue }
            guard old != task else { continue }
            out += ticket(old, task, was: was, ids)
        }
        return out
    }

    /// The issue a link names, with the site its address is on.
    static func typed(_ link: JiraLink) -> JiraTyped? {
        let host = URL(string: link.url)?.host()
        return JiraTyped(host.map { "\($0)/\(link.key)" } ?? link.key)
    }

    // MARK: - A ticket

    private static func ticket(_ a: BoardTask, _ b: BoardTask, was: [String: String], _ ids: Ids) -> [MachineBoardChange] {
        let before = fields(a, labels: was), now = fields(b, labels: ids.labels)
        let changes = now.filter { before[$0.key] != $0.value }
        var out: [MachineBoardChange] = changes.isEmpty ? [] : [.edit(b.id, changes)]
        if a.acceptance.map(\.text) == b.acceptance.map(\.text), a.acceptance.map(\.done) != b.acceptance.map(\.done) {
            out.append(.refused("The Harness checks the criteria itself."))
        }
        for c in b.comments where !a.comments.contains(where: { $0.id == c.id }) && c.author != .luna { out.append(.comment(b.id, c)) }
        out += subtasks(a, b)
        if a.jira?.key != b.jira?.key {
            if let typed = b.jira.flatMap(typed) { out.append(.linkJira(b.id, typed)) } else { out.append(.unlinkJira(b.id)) }
        }
        let focused = b.actualSeconds - a.actualSeconds
        if focused > 0 {
            let days = b.focusLog.filter { $0.value > a.focusLog[$0.key] ?? 0 }
            if days.isEmpty { out.append(.refused("The Harness counts time from focus.")) }
            else { out += days.sorted { $0.key < $1.key }.map { .focus(b.id, seconds: $0.value - (a.focusLog[$0.key] ?? 0), day: $0.key) } }
        } else if focused < 0 {
            out.append(.refused("The Harness counts time from focus."))
        }
        if a.budgetUSD != b.budgetUSD { out.append(.refused("Raise the ticket's budget on its page.")) }
        return out
    }

    /// What a person writes of a ticket, as the machine takes it.
    static func fields(_ t: BoardTask, labels: [String: String]) -> [String: WireValue] {
        func text(_ s: String?) -> WireValue { s.map(WireValue.string) ?? .null }
        func number(_ n: Int?) -> WireValue { n.map(WireValue.int) ?? .null }
        func real(_ n: Double?) -> WireValue { n.map(WireValue.double) ?? .null }
        return [
            "title": .string(t.title), "description": .string(t.brief), "criteria": .array(t.acceptance.map { .string($0.text) }),
            "projectId": text(t.projectId.map(MachineBoardMap.wire)), "labels": .array(t.labels.compactMap { labels[$0] }.map(WireValue.string)),
            "dueAt": text(t.dueAt.map(MachineBoardMap.iso)), "manualPriority": .string(t.priority.rawValue), "estimateMinutes": number(t.estimateMinutes),
            "day": text(t.day), "dayOrder": real(t.dayOrder), "startMinute": number(t.startMinute),
            "recurrenceId": text(t.recurrenceId.map(MachineBoardMap.wire)), "eventRef": text(t.eventRef),
        ]
    }

    /// A new ticket's request.
    static func draft(_ t: BoardTask, repo: String?, labels: [String: String], start: Bool = false) -> TicketDraft {
        var draft = TicketDraft(id: MachineBoardMap.wire(t.id), title: t.title, description: t.brief.isEmpty ? nil : t.brief,
                                criteria: t.acceptance.isEmpty ? nil : t.acceptance.map(\.text), repo: repo, standsFor: t.externalRef, projectId: t.projectId.map(MachineBoardMap.wire), start: start ? true : nil)
        let ids = t.labels.compactMap { labels[$0] }
        draft.labels = ids.isEmpty ? nil : ids
        draft.dueAt = t.dueAt.map(MachineBoardMap.iso)
        draft.manualPriority = t.priority == .none ? nil : t.priority.rawValue
        draft.estimateMinutes = t.estimateMinutes
        draft.day = t.day
        draft.dayOrder = t.dayOrder
        draft.startMinute = t.startMinute
        draft.recurrenceId = t.recurrenceId.map(MachineBoardMap.wire)
        draft.eventRef = t.eventRef
        return draft
    }

    private static func subtasks(_ a: BoardTask, _ b: BoardTask) -> [MachineBoardChange] {
        guard a.checklist != b.checklist else { return [] }
        var out: [MachineBoardChange] = []
        let had = Dictionary(a.checklist.map { ($0.id, $0) }, uniquingKeysWith: { x, _ in x })
        for (i, c) in b.checklist.enumerated() {
            guard let old = had[c.id] else {
                // Between its neighbours, so none of theirs is written.
                let place = Double(i)
                out.append(.addSubtask(b.id, c, order: place + (i < b.checklist.count - 1 ? -0.5 : 0)))
                continue
            }
            var changes: [String: WireValue] = [:]
            if old.text != c.text { changes["text"] = .string(c.text) }
            if old.done != c.done { changes["done"] = .bool(c.done) }
            if !changes.isEmpty { out.append(.editSubtask(b.id, c.id, changes)) }
        }
        let kept = Set(b.checklist.map(\.id))
        out += a.checklist.filter { !kept.contains($0.id) }.map { .deleteSubtask(b.id, $0.id) }
        return out
    }

    // MARK: - The planner

    private static func labels(_ a: [BoardLabel], _ b: [BoardLabel], ids: inout Ids) -> [MachineBoardChange] {
        guard a != b else { return [] }
        var out: [MachineBoardChange] = []
        let gone = a.filter { old in !b.contains { $0.name == old.name } }
        var new = b.filter { now in !a.contains { $0.name == now.name } }
        // One gone and one new in the same place is a rename.
        if a.count == b.count, gone.count == 1, new.count == 1, a.firstIndex(of: gone[0]) == b.firstIndex(of: new[0]), let id = ids.labels[gone[0].name] {
            ids.labels[gone[0].name] = nil
            ids.labels[new[0].name] = id
            out.append(.change(.label, id: id, ["name": .string(new[0].name)]))
            new = []
        } else {
            for label in gone {
                guard let id = ids.labels.removeValue(forKey: label.name) else { continue }
                out.append(.remove(.label, id: id))
            }
        }
        for label in new {
            let id = ids.new()
            ids.labels[label.name] = id
            out.append(.make(.label, id: id, ["name": .string(label.name), "hue": .int(label.hue), "excludedFromCapacity": .bool(label.excludedFromCapacity)]))
        }
        for label in b {
            guard let old = a.first(where: { $0.name == label.name }), old != label, let id = ids.labels[label.name] else { continue }
            var changes: [String: WireValue] = [:]
            if old.hue != label.hue { changes["hue"] = .int(label.hue) }
            if old.excludedFromCapacity != label.excludedFromCapacity { changes["excludedFromCapacity"] = .bool(label.excludedFromCapacity) }
            if !changes.isEmpty { out.append(.change(.label, id: id, changes)) }
        }
        return out
    }

    /// What of a project the machine keeps; the rest is this Mac's.
    private static func fields(_ p: BoardProject) -> [String: WireValue] {
        ["name": .string(p.name), "prefix": .string(p.prefix), "hue": .int(p.hue), "archived": .bool(p.archived),
         // A built-in or a plugin's recipe is this Mac's: only one the machine keeps is named.
         "recipeId": UUID(uuidString: recipeId(p.harnessId)) == nil ? .null : .string(recipeId(p.harnessId)),
         // What a session Luna starts runs with, and any other recipe: Luna's, kept there whole.
         "client": MachineBoardClient.project(p)]
    }

    private static func projects(_ a: [BoardProject], _ b: [BoardProject], _ ids: Ids) -> [MachineBoardChange] {
        guard a != b else { return [] }
        var out = entities(.project, a.map { (MachineBoardMap.wire($0.id), fields($0)) }, b.map { (MachineBoardMap.wire($0.id), fields($0)) })
        for p in b {
            if let old = a.first(where: { $0.id == p.id }), old.monthBudgetUSD != p.monthBudgetUSD { out.append(.budget(project: p.id, p.monthBudgetUSD)) }
        }
        return out
    }

    private static func fields(_ t: BoardTemplate, _ labels: [String: String]) -> [String: WireValue] {
        ["title": .string(t.title), "brief": .string(t.brief), "estimateMinutes": t.estimateMinutes.map(WireValue.int) ?? .null,
         "manualPriority": .string(t.priority.rawValue), "labels": .array(t.labels.compactMap { labels[$0] }.map(WireValue.string)),
         "subtasks": .array(t.subtasks.map(WireValue.string)), "projectId": t.projectId.map { .string(MachineBoardMap.wire($0)) } ?? .null]
    }

    private static func rule(_ rule: RecurrenceRule) -> WireValue {
        switch rule {
        case .daily: ["kind": "daily"]
        case .weekdays: ["kind": "weekdays"]
        case .weekly(let days): ["kind": "weekly", "days": .array(days.map(WireValue.int))]
        case .everyNDays(let n): ["kind": "everyNDays", "n": .int(n)]
        case .monthly(let day): ["kind": "monthly", "day": .int(day)]
        }
    }

    private static func fields(_ r: BoardRecurrence) -> [String: WireValue] {
        ["rule": rule(r.rule), "startDay": .string(r.startDay), "atMinute": r.atMinute.map(WireValue.int) ?? .null,
         "templateId": .string(MachineBoardMap.wire(r.template.id)), "stoppedAfter": r.stoppedAfter.map(WireValue.string) ?? .null]
    }

    /// Templates first: a recurrence names its own.
    private static func templates(_ a: Board, _ b: Board, was: [String: String], _ ids: Ids) -> [MachineBoardChange] {
        guard a.templates != b.templates || a.recurrences != b.recurrences else { return [] }
        let had = (a.templates + a.recurrences.map(\.template)).map { (MachineBoardMap.wire($0.id), fields($0, was)) }
        let now = (b.templates + b.recurrences.map(\.template)).map { (MachineBoardMap.wire($0.id), fields($0, ids.labels)) }
        let changes = entities(.template, had, now)
        let removed = changes.filter { if case .remove = $0 { true } else { false } }
        return changes.filter { !removed.contains($0) }
            + entities(.recurrence, a.recurrences.map { (MachineBoardMap.wire($0.id), fields($0)) }, b.recurrences.map { (MachineBoardMap.wire($0.id), fields($0)) }) + removed
    }

    private static func views(_ a: [BoardSavedView], _ b: [BoardSavedView]) -> [MachineBoardChange] {
        guard a != b else { return [] }
        let fields = { (v: BoardSavedView) -> [String: WireValue] in ["name": .string(v.name), "filter": (try? WireValue(encoding: v.filter)) ?? [:]] }
        return entities(.view, a.map { (MachineBoardMap.wire($0.id), fields($0)) }, b.map { (MachineBoardMap.wire($0.id), fields($0)) })
    }

    private static func recipes(_ a: [HarnessRecipe], _ b: [HarnessRecipe]) -> [MachineBoardChange] {
        guard a != b else { return [] }
        func fields(_ r: HarnessRecipe) -> [String: WireValue] {
            ["name": .string(r.name), "agent": .string(r.agent.rawValue), "needsPlugin": r.needsPlugin.map(WireValue.string) ?? .null, "start": .string(r.start),
             "reply": .string(r.reply), "phases": .array(r.phases.map(WireValue.string)), "doneWhen": .string(r.doneWhen.rawValue),
             "model": r.model.map(WireValue.string) ?? .null, "mode": r.mode.map(WireValue.string) ?? .null]
        }
        return entities(.recipe, a.map { (recipeId($0.id), fields($0)) }, b.map { (recipeId($0.id), fields($0)) })
    }

    /// A recipe made here is `user.<uuid>`; the machine's id is the uuid.
    static func recipeId(_ id: String) -> String { (id.hasPrefix("user.") ? String(id.dropFirst("user.".count)) : id).lowercased() }

    private static func settings(_ a: BoardSettings, _ b: BoardSettings) -> [MachineBoardChange] {
        guard a != b else { return [] }
        var out: [MachineBoardChange] = []
        let changed = PlannerSetting.allCases.filter { $0.value(a) != $0.value(b) }
        if !changed.isEmpty { out.append(.settings(Dictionary(uniqueKeysWithValues: changed.map { ($0.rawValue, $0.value(b)) }))) }
        for (field, day, old) in [("plannedAt", b.plannedOn, a.plannedOn), ("shutDownAt", b.shutDownOn, a.shutDownOn)] {
            if let day, day != old { out.append(.change(.day, id: day, [field: "now"])) }
        }
        return out
    }

    private static func focusBlocks(_ a: [BoardFocusBlock], _ b: [BoardFocusBlock]) -> [MachineBoardChange] {
        func fields(_ f: BoardFocusBlock) -> [String: WireValue] {
            ["day": .string(f.day), "startMinute": .int(f.startMinute), "minutes": .int(f.minutes), "taskId": f.taskId.map { .string(MachineBoardMap.wire($0)) } ?? .null]
        }
        return entities(.focusBlock, a.map { (MachineBoardMap.wire($0.id), fields($0)) }, b.map { (MachineBoardMap.wire($0.id), fields($0)) })
    }

    /// A stage's manual order is one `board_order` row for all projects, the same id on every Mac.
    private static func columnOrders(_ a: [String: [UUID]], _ b: [String: [UUID]]) -> [MachineBoardChange] {
        func rows(_ order: [String: [UUID]]) -> [(String, [String: WireValue])] {
            BoardStage.allCases.compactMap { stage in
                guard let ids = order[stage.rawValue] else { return nil }
                let id = MachineBoardMap.wire(MachineBoardMap.named("board_order", "all", stage.rawValue))
                return (id, ["projectId": .null, "column": .string(MachineBoardMap.column(stage).rawValue),
                             "ids": .array(ids.suffix(PlannerBoardOrder.limit).map { .string(MachineBoardMap.wire($0)) })])
            }
        }
        return entities(.boardOrder, rows(a), rows(b))
    }

    /// Luna's own part of the planner's settings: sent whole when any of it moved.
    private static func client(_ a: Board, _ b: Board) -> [MachineBoardChange] {
        let now = MachineBoardClient.planner(b)
        return MachineBoardClient.planner(a) == now ? [] : [.settings(["client": now])]
    }

    /// One kind's: the new are made, the changed changed by field, the gone removed.
    private static func entities(_ kind: StreamEntity.Kind, _ a: [(String, [String: WireValue])], _ b: [(String, [String: WireValue])]) -> [MachineBoardChange] {
        let had = Dictionary(a, uniquingKeysWith: { x, _ in x }), kept = Set(b.map(\.0))
        var out: [MachineBoardChange] = []
        var seen = Set<String>()
        for (id, fields) in b where seen.insert(id).inserted {
            guard let old = had[id] else { out.append(.make(kind, id: id, fields)); continue }
            let changes = fields.filter { old[$0.key] != $0.value }
            if !changes.isEmpty { out.append(.change(kind, id: id, changes)) }
        }
        return out + a.filter { !kept.contains($0.0) }.map { .remove(kind, id: $0.0) }
    }
}
