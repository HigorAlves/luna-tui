import Foundation

/// One line of a coordinator's Work list (Labs: Session tools, GxCoordinator
/// pin 39): what it keeps through `work_update`, W1, W2… Kept with the
/// session (`SavedSession.work`); the coordinator's words, never Luna's.
struct WorkItem: Codable, Equatable, Sendable, Identifiable {
    enum Status: String, Codable, CaseIterable, Sendable {
        case needsYou, blocked, moving, done

        var label: String {
            switch self {
            case .needsYou: "Needs you"
            case .blocked: "Blocked"
            case .moving: "Moving"
            case .done: "Done"
            }
        }
    }

    var id: String
    var title: String
    var status: Status
    /// The thread it is in, by name.
    var thread: String? = nil
    /// "PR #33 opened", "waits on W2".
    var note: String? = nil
}

/// The Work list's rules, pure.
enum WorkItems {
    /// Items a list holds at most.
    nonisolated static let limit = 40
    nonisolated static let titleLimit = 120
    nonisolated static let noteLimit = 200

    struct Refusal: Error, Equatable {
        let words: String
        init(_ words: String) { self.words = words }
    }

    /// `work_update {items}`: an item with a known id changes what it names;
    /// one without an id is added as the next W. Nil fields keep theirs.
    nonisolated static func update(_ items: [WorkItem], with json: String) -> Result<[WorkItem], Refusal> {
        guard let args = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any],
              let given = args["items"] as? [[String: Any]], !given.isEmpty else {
            return .failure(Refusal("work_update needs items: [{id?, title, status, thread?, note?}]."))
        }
        var list = items
        for raw in given {
            let status: WorkItem.Status?
            if let s = raw["status"] as? String {
                guard let known = WorkItem.Status(rawValue: s) else {
                    return .failure(Refusal("No status \(s): use needsYou, blocked, moving or done."))
                }
                status = known
            } else {
                status = nil
            }
            let title = (raw["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).prefix(titleLimit).description
            let thread = (raw["thread"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let note = (raw["note"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).prefix(noteLimit).description
            if let id = raw["id"] as? String, let i = list.firstIndex(where: { $0.id.caseInsensitiveCompare(id) == .orderedSame }) {
                if let title, !title.isEmpty { list[i].title = title }
                if let status { list[i].status = status }
                if let thread { list[i].thread = thread.isEmpty ? nil : thread }
                if let note { list[i].note = note.isEmpty ? nil : note }
            } else {
                guard let title, !title.isEmpty else { return .failure(Refusal("A new item needs a title.")) }
                guard list.count < limit else { return .failure(Refusal("The Work list holds \(limit) items at most.")) }
                list.append(WorkItem(id: "W\(nextNumber(list))", title: title, status: status ?? .moving,
                                     thread: thread.flatMap { $0.isEmpty ? nil : $0 }, note: note.flatMap { $0.isEmpty ? nil : $0 }))
            }
        }
        return .success(list)
    }

    /// One status's items, as the panel draws them.
    struct Group: Equatable, Sendable {
        let status: WorkItem.Status
        let items: [WorkItem]
    }

    /// The list as the canvas groups it: Needs you, Blocked, Moving, Done,
    /// each by its W number; an empty group isn't drawn. An item not done
    /// whose thread waits on you (`waiting`: those threads' names) is Needs you.
    nonisolated static func groups(_ items: [WorkItem], waiting: Set<String>) -> [Group] {
        func shown(_ i: WorkItem) -> WorkItem.Status {
            if i.status != .done, let t = i.thread, waiting.contains(t) { return .needsYou }
            return i.status
        }
        return WorkItem.Status.allCases.compactMap { status in
            let these = items.filter { shown($0) == status }
                .sorted { (Int($0.id.dropFirst()) ?? .max, $0.id) < (Int($1.id.dropFirst()) ?? .max, $1.id) }
            return these.isEmpty ? nil : Group(status: status, items: these)
        }
    }

    /// "Moving · 2".
    nonisolated static func header(_ group: Group) -> String { "\(group.status.label) · \(group.items.count)" }

    /// "W1 · Mod side · PR #33 opened".
    nonisolated static func subline(_ item: WorkItem) -> String {
        ([item.id] + [item.thread, item.note].compactMap { $0 }).joined(separator: " · ")
    }

    /// "5 items".
    nonisolated static func count(_ items: [WorkItem]) -> String { "\(items.count) item\(items.count == 1 ? "" : "s")" }

    /// The next W's number: one past the highest.
    nonisolated static func nextNumber(_ items: [WorkItem]) -> Int {
        (items.compactMap { Int($0.id.dropFirst()) }.max() ?? 0) + 1
    }
}
