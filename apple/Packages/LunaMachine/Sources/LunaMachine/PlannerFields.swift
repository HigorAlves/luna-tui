import Foundation

// MARK: - What a person writes of each

extension PlannerProject: PlannerEntity {
    public static let kind = StreamEntity.Kind.project
    public var fields: PlannerFields {
        PlannerFields(["name": .string(name),
                       "prefix": prefix.map(WireValue.string) ?? .null,
                       "hue": hue.map(WireValue.double) ?? .null,
                       "repo": repo.map(WireValue.string) ?? .null,
                       "recipeId": recipeId.map(WireValue.string) ?? .null,
                       "archived": .bool(archived),
                       "client": client.map(WireValue.object) ?? .null])
    }
    public mutating func set(_ changes: [String: WireValue]) {
        for (field, value) in changes {
            switch field {
            case "name": name = value.string ?? name
            case "prefix": prefix = value.string
            case "hue": hue = value.number
            case "repo": repo = value.string
            case "recipeId": recipeId = value.string
            case "archived": archived = value.bool ?? archived
            case "client": if case .object(let o) = value { client = o } else { client = nil }
            default: break
            }
        }
    }
}

extension PlannerLabel: PlannerEntity {
    public static let kind = StreamEntity.Kind.label
    public var fields: PlannerFields {
        PlannerFields(["name": .string(name),
                       "hue": hue.map(WireValue.double) ?? .null,
                       "excludedFromCapacity": .bool(excludedFromCapacity)])
    }
    public mutating func set(_ changes: [String: WireValue]) {
        for (field, value) in changes {
            switch field {
            case "name": name = value.string ?? name
            case "hue": hue = value.number
            case "excludedFromCapacity": excludedFromCapacity = value.bool ?? excludedFromCapacity
            default: break
            }
        }
    }
}

extension PlannerTemplate: PlannerEntity {
    public static let kind = StreamEntity.Kind.template
    public var fields: PlannerFields {
        PlannerFields(["title": .string(title),
                       "brief": brief.map(WireValue.string) ?? .null,
                       "estimateMinutes": estimateMinutes.map(WireValue.int) ?? .null,
                       "manualPriority": .string((manualPriority ?? .none).rawValue),
                       "labels": .array(labels.map(WireValue.string)),
                       "subtasks": .array(subtasks.map(WireValue.string)),
                       "projectId": projectId.map(WireValue.string) ?? .null])
    }
    public mutating func set(_ changes: [String: WireValue]) {
        for (field, value) in changes {
            switch field {
            case "title": title = value.string ?? title
            case "brief": brief = value.string
            case "estimateMinutes": estimateMinutes = value.int
            case "manualPriority": manualPriority = value.string.flatMap(TicketPlan.Priority.init(rawValue:))
            case "labels": labels = value.strings ?? labels
            case "subtasks": subtasks = value.strings ?? subtasks
            case "projectId": projectId = value.string
            default: break
            }
        }
    }
}

extension PlannerRecurrence: PlannerEntity {
    public static let kind = StreamEntity.Kind.recurrence
    public var fields: PlannerFields {
        PlannerFields(["rule": rule.flatMap { try? WireValue(encoding: $0) } ?? .null,
                       "startDay": startDay.map(WireValue.string) ?? .null,
                       "atMinute": atMinute.map(WireValue.int) ?? .null,
                       "templateId": templateId.map(WireValue.string) ?? .null,
                       "stoppedAfter": stoppedAfter.map(WireValue.string) ?? .null])
    }
    public mutating func set(_ changes: [String: WireValue]) {
        for (field, value) in changes {
            switch field {
            case "rule": rule = try? value.decoded()
            case "startDay": startDay = value.string
            case "atMinute": atMinute = value.int
            case "templateId": templateId = value.string
            case "stoppedAfter": stoppedAfter = value.string
            default: break
            }
        }
    }
}

extension PlannerView: PlannerEntity {
    public static let kind = StreamEntity.Kind.view
    public var fields: PlannerFields {
        PlannerFields(["name": .string(name),
                       "filter": filter ?? .null,
                       "options": options ?? .null])
    }
    public mutating func set(_ changes: [String: WireValue]) {
        for (field, value) in changes {
            switch field {
            case "name": name = value.string ?? name
            case "filter": filter = value == .null ? nil : value
            case "options": options = value == .null ? nil : value
            default: break
            }
        }
    }
}

extension PlannerFocusBlock: PlannerEntity {
    public static let kind = StreamEntity.Kind.focusBlock
    public var fields: PlannerFields {
        PlannerFields(["day": .string(day), "startMinute": .int(startMinute), "minutes": .int(minutes), "taskId": taskId.map(WireValue.string) ?? .null])
    }
    public mutating func set(_ changes: [String: WireValue]) {
        for (field, value) in changes {
            switch field {
            case "day": day = value.string ?? day
            case "startMinute": startMinute = value.int ?? startMinute
            case "minutes": minutes = value.int ?? minutes
            case "taskId": taskId = value.string
            default: break
            }
        }
    }
}

extension PlannerBoardOrder: PlannerEntity {
    public static let kind = StreamEntity.Kind.boardOrder
    public var fields: PlannerFields {
        PlannerFields(["projectId": projectId.map(WireValue.string) ?? .null, "column": .string(column), "ids": .array(ids.map(WireValue.string))])
    }
    public mutating func set(_ changes: [String: WireValue]) {
        for (field, value) in changes {
            switch field {
            case "projectId": projectId = value.string
            case "column": column = value.string ?? column
            case "ids": if case .array(let list) = value { ids = list.compactMap(\.string) }
            default: break
            }
        }
    }
}

extension PlannerDay: PlannerEntity {
    public static let kind = StreamEntity.Kind.day
    public var fields: PlannerFields {
        PlannerFields(["plannedAt": plannedAt.map(WireValue.string) ?? .null,
                       "shutDownAt": shutDownAt.map(WireValue.string) ?? .null])
    }
    public mutating func set(_ changes: [String: WireValue]) {
        for (field, value) in changes {
            switch field {
            case "plannedAt": plannedAt = value.string
            case "shutDownAt": shutDownAt = value.string
            default: break
            }
        }
    }
}

extension PlannerRecipe: PlannerEntity {
    public static let kind = StreamEntity.Kind.recipe
    public var fields: PlannerFields {
        PlannerFields(["name": .string(name),
                       "agent": agent.map(WireValue.string) ?? .null,
                       "needsPlugin": needsPlugin ?? .null,
                       "start": start ?? .null,
                       "reply": reply ?? .null,
                       "phases": phases ?? .null,
                       "doneWhen": doneWhen ?? .null,
                       "model": model.map(WireValue.string) ?? .null,
                       "mode": mode.map(WireValue.string) ?? .null])
    }
    public mutating func set(_ changes: [String: WireValue]) {
        for (field, value) in changes {
            switch field {
            case "name": name = value.string ?? name
            case "agent": agent = value.string
            case "needsPlugin": needsPlugin = value == .null ? nil : value
            case "start": start = value == .null ? nil : value
            case "reply": reply = value == .null ? nil : value
            case "phases": phases = value == .null ? nil : value
            case "doneWhen": doneWhen = value == .null ? nil : value
            case "model": model = value.string
            case "mode": mode = value.string
            default: break
            }
        }
    }
}
