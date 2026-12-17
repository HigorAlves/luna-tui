import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// A board for a test to read: projects and cards put on a store that has no machine behind it, as a machine's
/// board would show them. The machine's own changes are `MachineBoardRig`'s.
extension BoardStore {
    @discardableResult
    func addProject(named name: String, folder: URL? = nil) -> BoardProject {
        var p = BoardProject(name: name, hue: board.projects.count)
        if let folder { p.prefix = BoardLogic.prefix(forFolder: folder.lastPathComponent) }
        update { $0.projects.append(p) }
        if let folder { folders.set(folder, for: p.id) }
        return p
    }

    /// A card in `column` (a stage's raw value), numbered within its project as the machine numbers its tickets.
    @discardableResult
    func addTask(title: String, brief: String = "", column: String, project: UUID? = nil, day: String? = nil, startMinute: Int? = nil,
                 estimate: Int? = nil, due: Date? = nil, kind: BoardTaskKind = .task, priority: BoardPriority = .none, labels: [String] = [],
                 agent: AgentKind? = nil, checklist: [String] = [], source: TaskSource = .you) -> BoardTask {
        let made = addTask(title: title, brief: brief, project: project, day: day, startMinute: startMinute, estimate: estimate, due: due, kind: kind,
                           priority: priority, labels: labels, agent: agent, checklist: checklist, source: source)
        let number = board.tasks.filter { $0.projectId == project && project != nil }.count
        edit(made.id) { $0.columnId = column; $0.number = project == nil ? 0 : number }
        return task(made.id) ?? made
    }

    /// The machine says the ticket's gate may be approved (`approve`), with its waiting clock an hour.
    func letTheMachineApprove(_ id: UUID) {
        update { $0.machine = BoardMachineState() }
        edit(id) { t in
            t.machine = BoardMachineFacts(ticketId: id.uuidString.lowercased(), state: "awaiting_approval", words: "waits", waitingOnYou: true,
                                          actions: [.init(id: "approve", allowed: true)],
                                          clocks: [.init(kind: .gate, since: Date(), limit: 3600, warn: false, overdue: false)])
        }
    }

    /// The machine lets a session of this Mac take the ticket and start it (`take_session`, `start`).
    func letASessionWork(_ id: UUID) {
        update { $0.machine = BoardMachineState() }
        edit(id) { t in
            t.machine = BoardMachineFacts(ticketId: id.uuidString.lowercased(), state: "draft", words: "draft",
                                          actions: [.init(id: "take_session", allowed: true), .init(id: "start", allowed: true)])
        }
    }
}

extension BoardStore {
    /// A project's run choices, as a suite sets them up.
    func editProject(_ id: UUID, _ change: (inout BoardProject) -> Void) {
        update { b in
            guard let i = b.projects.firstIndex(where: { $0.id == id }) else { return }
            change(&b.projects[i])
        }
    }
}
