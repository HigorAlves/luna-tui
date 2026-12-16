import Foundation
import Observation
import SwiftData

/// A question before something you did goes out. Answered by y alone where
/// it ends something or sends it outside.
struct BoardAsk: Identifiable {
    let id = UUID()
    let title: String
    let message: String
    /// The button: "Merge", "Send back".
    let verb: String
    /// It needs your words: why.
    var wantsReason = false
    var destructive = false
    /// Your yes, with your words.
    let yes: @MainActor (String?) -> Void
}

/// The one board: the Luna machine's tickets and planner, read and streamed by
/// its backing (`MachineBacking`). Views read `board`; every change goes
/// through here and is sent to the machine. With no machine (`backing` nil: the
/// App Store build, a test) the board is empty and nothing is kept: the screens
/// say "Connect a Harness" (`readOnly`).
/// Runs are `RunController`'s; this keeps what they report.
@MainActor
@Observable
final class BoardStore {
    static let shared = BoardStore()

    private(set) var board = Board()

    /// Today, `yyyy-MM-dd`. Moved by `dayChanged`.
    private(set) var today: String
    /// Bumped when a ticket's clock turns (`PlanClock`): clocks are `Date()`-derived,
    /// invisible to Observation, so a view showing one reads this to redraw then.
    private(set) var clockTick = 0

    func clockTurned() { clockTick &+= 1 }

    @ObservationIgnored private var backing: MachineBacking?
    /// Where the board is kept: the machine. Nil until the connection hands it over (`MachineBoard`).
    @ObservationIgnored let folders: ProjectFolders
    @ObservationIgnored private let catalog: HarnessCatalog
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let calendar: Calendar

    init(backing: MachineBacking? = nil, folders: ProjectFolders = .shared, catalog: HarnessCatalog = .shared, now: @escaping () -> Date = Date.init, calendar: Calendar = .current) {
        self.folders = folders
        self.catalog = catalog
        self.now = now
        self.calendar = calendar
        today = BoardLogic.dayKey(now(), calendar: calendar)
        if let backing { use(backing) }
    }

    // MARK: - Reading and writing

    /// The board as the machine's backing has it now, shown as it is: never written back.
    func adopt(_ board: Board) { self.board = board }

    /// Keeps the board on the machine from here on: its backing reads it and is told every change.
    func use(_ backing: MachineBacking) {
        self.backing = backing
        backing.attach(to: self)
    }

    /// Why nothing can be changed now, in a line; nil when it can.
    var readOnly: String? { backing.map(\.readOnly) ?? "Connect a Harness to use the board." }
    /// The machine's tickets behind the board; nil with no machine.
    var tickets: (any MachineTicketsSource)? { backing?.tickets }
    /// A ticket of yours the machine didn't answer for (`BoardMachineFacts.unmade`).
    func tryAgain(_ id: UUID) { backing?.tryAgain(id) }
    func letGo(_ id: UUID) { backing?.letGo(id) }

    /// The last thing you did that was refused, and why: said for a moment.
    private(set) var refusal: (id: Int, why: String)? = nil
    /// A question before something you did goes out.
    private(set) var asking: BoardAsk? = nil

    func refuse(_ why: String) { refusal = ((refusal?.id ?? 0) + 1, why) }
    func ask(_ question: BoardAsk) { asking = question }
    /// The refusal was said long enough, or the question was answered or put away.
    func clearRefusal() { refusal = nil }
    func clearAsking() { asking = nil }

    /// Keeps every pending change now: the app is quitting, or a test wants it.
    func flush() { backing?.flush() }

    /// Changes the board, and has the backing send it. The store's verbs and the
    /// tests' own: elsewhere a change has a name (`BoardVerbsTests` scans for it).
    func update(_ change: (inout Board) -> Void) {
        let before = backing != nil ? board : nil
        change(&board)
        // It can't be sent now: refused, never shown as made.
        if let before, let why = backing?.refusal(from: before, to: board) {
            board = before
            refuse(why)
            return
        }
        backing?.changed(from: before)
    }

    // MARK: - The day

    /// The day turned, or Luna opened: today moves on. The machine's planner rolls the day's cards over.
    func dayChanged() { today = BoardLogic.dayKey(now(), calendar: calendar) }

    // MARK: - Tasks

    func task(_ id: UUID?) -> BoardTask? {
        guard let id else { return nil }
        return board.tasks.first { $0.id == id }
    }

    /// The stage a card shows in now.
    func stage(of task: BoardTask) -> BoardStage { BoardStage(rawValue: task.columnId) ?? .intake }

    func tasks(in stage: BoardStage) -> [BoardTask] { BoardLogic.tasks(in: stage, of: board) }

    func tasks(onDay day: String) -> [BoardTask] { BoardLogic.tasks(onDay: day, of: board, today: today) }

    /// A ticket of yours, made on the machine: shown as it is meanwhile (`MachineBacking`). It lands in Intake.
    @discardableResult
    func addTask(title: String, brief: String = "", project: UUID? = nil, day: String? = nil,
                 startMinute: Int? = nil, estimate: Int? = nil, due: Date? = nil, kind: BoardTaskKind = .task,
                 priority: BoardPriority = .none, labels: [String] = [], agent: AgentKind? = nil,
                 model: String? = nil, mode: String? = nil, effort: String? = nil, checklist: [String] = [],
                 source: TaskSource = .you, externalRef: String? = nil) -> BoardTask {
        var made: BoardTask!
        update { b in
            let projectAgent = b.project(project).map { catalog.recipe($0.harnessId, user: b.harnesses).agent.kind }
            var t = BoardTask(number: 0, title: title.trimmingCharacters(in: .whitespacesAndNewlines), brief: brief,
                              columnId: BoardStage.intake.rawValue, kind: kind, priority: priority, labels: labels,
                              agent: agent ?? projectAgent ?? .claudeCode, model: model, mode: mode, effort: effort,
                              checklist: checklist.map { BoardCheck(text: $0) }, order: 0)
            t.projectId = project
            t.estimateMinutes = estimate
            t.dueAt = due
            t.source = source
            t.externalRef = externalRef
            t.day = day
            t.startMinute = day == nil ? nil : startMinute
            t.order = BoardLogic.nextOrder(in: .intake, of: b)
            if let day { t.dayOrder = (BoardLogic.tasks(onDay: day, of: b, today: today).compactMap(\.dayOrder).max() ?? 0) + 1 }
            t.activity = [BoardActivity(who: "You", what: "created the task")]
            b.tasks.append(t)
            made = t
        }
        return made
    }

    func edit(_ taskId: UUID, _ change: (inout BoardTask) -> Void) {
        update { b in
            guard let i = b.tasks.firstIndex(where: { $0.id == taskId }) else { return }
            change(&b.tasks[i])
            b.tasks[i].updatedAt = now()
        }
    }

    /// Your drop of a card on a stage, as the machine's `moves` say (`MachineBacking.place`): refused with
    /// its reason, or asked first (its `confirm`). Inside a stage it is the manual order. Whether it was taken.
    @discardableResult
    func place(_ taskId: UUID, to stage: BoardStage, before: UUID? = nil) -> Bool {
        guard let backing else { refuse(readOnly ?? ""); return false }
        return backing.place(taskId, stage, before: before)
    }

    /// Your Start: the machine's pipeline, as a drop of an Intake ticket on Triage (the `start` action).
    @discardableResult
    func start(_ taskId: UUID) -> Bool {
        guard let backing else { refuse(readOnly ?? ""); return false }
        return backing.start(taskId)
    }

    /// Approve and Looks right are answered in the ticket's page: it opens.
    func approve(_ taskId: UUID) { backing?.open(taskId) }

    /// Ticks a card done: a ticket in Intake moves to Done, which cancels it, after your yes. An ended ticket stays ended.
    func setDone(_ taskId: UUID, _ done: Bool) {
        guard let backing else { refuse(readOnly ?? ""); return }
        if done { backing.place(taskId, .done, before: nil) } else { refuse("A ticket that ended stays ended.") }
    }

    func delete(_ taskId: UUID) { delete([taskId]) }

    /// Deletes cards, each after your yes (`MachineBacking.delete`).
    func delete(_ ids: [UUID]) {
        guard let backing else { refuse(readOnly ?? ""); return }
        _ = backing.delete(ids)
    }

    /// A copy of a card as a new card: in Intake, not done, no runs.
    @discardableResult
    func duplicate(_ taskId: UUID) -> BoardTask? {
        guard let t = task(taskId) else { return nil }
        return addTask(title: t.title, brief: t.brief, project: t.projectId, day: t.day,
                       estimate: t.estimateMinutes, due: t.dueAt, kind: t.kind, priority: t.priority, labels: t.labels,
                       checklist: t.checklist.map(\.text))
    }

    /// Focused time on a task: its actual time, and the day's share in its
    /// focus log (`BoardLogic.logFocus`), which the Focus tab's week reads.
    func addActual(seconds: Int, to taskId: UUID, on day: String = FocusStore.dayString(from: Date())) {
        guard seconds > 0 else { return }
        edit(taskId) {
            $0.actualSeconds += seconds
            $0.focusLog = BoardLogic.logFocus(seconds, on: day, in: $0.focusLog)
        }
    }

    func comment(on taskId: UUID, _ comment: BoardComment) {
        edit(taskId) { $0.comments.append(comment) }
    }

    /// Puts a card on a day (nil: takes it off), before `before` among that
    /// day's cards. Its stage stays, and so does how often it rolled over
    /// ("Rolled 2x" is history, not the day).
    func schedule(_ taskId: UUID, on day: String?, before: UUID? = nil, startMinute: Int? = nil) {
        update { b in
            guard let i = b.tasks.firstIndex(where: { $0.id == taskId }) else { return }
            var t = BoardLogic.scheduling(b.tasks[i], on: day)
            t.rolledCount = b.tasks[i].rolledCount
            if let day {
                t.dayOrder = BoardLogic.dayOrder(dropping: taskId, before: before, on: day, of: b, today: today)
                if let startMinute { t.startMinute = startMinute }
            }
            if t.day != b.tasks[i].day {
                t.activity.append(BoardActivity(who: "You", what: day.map { "planned it for \($0)" } ?? "took it off its day"))
                t.updatedAt = now()
            }
            b.tasks[i] = t
        }
    }

    /// Folds a stage to a rail, or opens it.
    func setCollapsed(_ stage: BoardStage, _ on: Bool) {
        update { if on { $0.collapsed.insert(stage) } else { $0.collapsed.remove(stage) } }
    }

    func setView(_ view: BoardViewOptions) { update { $0.view = view } }
    /// Kept as `BoardSettings.clamped()` allows: the timebox's end after its start, a workday on its grid, no negative budget.
    func setSettings(_ settings: BoardSettings) { update { $0.settings = settings.clamped() } }

    // MARK: - Rituals

    /// The day planned, or its prompt put off: no planning prompt or line again today.
    func markPlanned(on day: String) { update { $0.settings.plannedOn = day } }

    /// The day shut down, or its prompt put off: no shutdown prompt today, and the plan's lines go quiet.
    func markShutDown(on day: String) { update { $0.settings.shutDownOn = day } }

    /// A card moved on from a ritual: off its time, onto `day` (nil: off any
    /// day), at the end of that day; a day later than its own counts as rolled.
    /// A card already there stays as it is, its time too.
    func moveOn(_ id: UUID, to day: String?) {
        let today = today
        update { b in
            guard let i = b.tasks.firstIndex(where: { $0.id == id }), b.tasks[i].day != day else { return }
            let from = b.tasks[i].day
            b.tasks[i].dayOrder = day.map { BoardLogic.dayOrder(dropping: id, before: nil, on: $0, of: b, today: today) }
            b.tasks[i].day = day
            b.tasks[i].startMinute = nil
            if let from, let day, day > from { b.tasks[i].rolledCount += 1 }
            b.tasks[i].activity.append(BoardActivity(at: now(), who: "You", what: day.map { "moved it on to \($0)" } ?? "took it off its day"))
            b.tasks[i].updatedAt = now()
        }
    }

    // MARK: - The day's plan

    /// Plan my day's focus blocks, kept on the day; the ones that landed.
    @discardableResult
    func keepFocusBlocks(_ blocks: [FocusBlocks.Suggestion], on day: String) -> [UUID] {
        var kept: [UUID] = []
        update { b in kept = FocusBlocks.keep(blocks, on: day, in: &b) }
        return kept
    }

    /// A kept focus block, off the timeline.
    func removeFocusBlock(_ id: UUID) { update { $0.focusBlocks.removeAll { $0.id == id } } }

    /// Plan my day's blocks, kept: each card on its time, a card carried from
    /// an earlier day put on `today`, one with no estimate taking its block's length.
    func applyDayPlan(_ blocks: [DayPlanner.Block], on today: String) {
        update { b in
            for block in blocks {
                if let i = b.tasks.firstIndex(where: { $0.id == block.taskId }) {
                    if let d = b.tasks[i].day, d < today { b.tasks[i].day = today }
                    b.tasks[i].startMinute = block.start
                    if b.tasks[i].estimateMinutes == nil { b.tasks[i].estimateMinutes = block.minutes }
                    b.tasks[i].updatedAt = now()
                }
            }
        }
    }

    /// The estimates suggested, kept, and their labels on the cards that have none.
    func setEstimates(_ estimates: [PlanSuggestions.Suggestion]) {
        update { b in
            for s in estimates {
                if let i = b.tasks.firstIndex(where: { $0.id == s.taskId }) {
                    b.tasks[i].estimateMinutes = s.minutes
                    if let l = s.label, b.tasks[i].labels.isEmpty { b.tasks[i].labels = [l] }
                }
            }
        }
    }

    /// A kept plan's one Undo.
    func undoPlan(_ undo: BoardPlanUndo) { update { undo.undo(in: &$0) } }

    // MARK: - Saved views

    /// Saves the filter's tokens under a name, for the sidebar's Views; a
    /// name already saved takes the new tokens. The search is not kept.
    @discardableResult
    func saveView(named name: String, filter: BoardLogic.Filter) -> BoardSavedView? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        // The sidebar's own views keep their names: one saved over them would light both rows.
        guard !name.isEmpty, !BoardSavedView.isReserved(name) else { return nil }
        var f = filter
        f.query = ""; f.view = nil
        var saved = BoardSavedView(name: name, filter: f)
        update { b in
            if let i = b.savedViews.firstIndex(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
                saved.id = b.savedViews[i].id
                b.savedViews[i] = saved
            } else {
                b.savedViews.append(saved)
            }
        }
        return saved
    }

    func deleteView(_ id: UUID) { update { $0.savedViews.removeAll { $0.id == id } } }

    // MARK: - Projects

    func folder(of project: UUID?) -> URL? { folders.folder(of: project) }

    func setFolder(_ folder: URL?, for project: UUID) { folders.set(folder, for: project) }

    /// The project whose folder it is; none is made: a project is the machine's.
    func projectId(at folder: URL) -> UUID? { folders.project(at: folder) }

    /// Puts a card in a project.
    func moveToProject(_ taskId: UUID, _ project: UUID) {
        update { b in
            guard let i = b.tasks.firstIndex(where: { $0.id == taskId }), b.tasks[i].projectId != project,
                  b.projects.contains(where: { $0.id == project }) else { return }
            b.tasks[i].projectId = project
            b.tasks[i].updatedAt = now()
        }
    }

    // MARK: - Recipes

    /// A recipe of yours, new or edited.
    func saveRecipe(_ recipe: HarnessRecipe) {
        update { b in
            if let i = b.harnesses.firstIndex(where: { $0.id == recipe.id }) { b.harnesses[i] = recipe } else { b.harnesses.append(recipe) }
        }
    }

    /// Takes a recipe out, and its projects back to Claude Code in the same change.
    func deleteRecipe(_ id: String) {
        update { b in
            b.harnesses.removeAll { $0.id == id }
            for i in b.projects.indices where b.projects[i].harnessId == id { b.projects[i].harnessId = HarnessRecipe.claudeCodeId }
        }
    }

    // MARK: - Labels, templates, recurrences

    func ensureLabels(_ names: [String]) {
        let missing = names.filter { n in !board.labels.contains { $0.name.caseInsensitiveCompare(n) == .orderedSame } }
        guard !missing.isEmpty else { return }
        // Round the palette: past its eighth colour a hue would match no swatch.
        update { b in for n in missing { b.labels.append(BoardLabel(name: n, hue: b.labels.count % BoardPalette.hexes.count)) } }
    }

    func editLabel(_ name: String, _ change: (inout BoardLabel) -> Void) {
        update { b in if let i = b.labels.firstIndex(where: { $0.name == name }) { change(&b.labels[i]) } }
    }

    /// Renames a label, and it on every task, template and saved view that
    /// has it. Refused (false) for an empty name or one another label has;
    /// a change of case alone is kept.
    @discardableResult
    func renameLabel(_ name: String, to newName: String) -> Bool {
        let fresh = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !fresh.isEmpty, let i = board.labels.firstIndex(where: { $0.name == name }),
              !board.labels.contains(where: { $0.name != name && $0.name.caseInsensitiveCompare(fresh) == .orderedSame })
        else { return false }
        guard fresh != name else { return true }
        let at = now()
        update { b in
            b.labels[i].name = fresh
            Self.relabel(&b, name) { _ in fresh }
            for t in b.tasks.indices where Self.has(b.tasks[t].labels, name) {
                b.tasks[t].labels = Self.renaming(b.tasks[t].labels, name, to: fresh)
                b.tasks[t].updatedAt = at
            }
        }
        return true
    }

    /// Deletes a label, and takes it off every task, template and saved view.
    func deleteLabel(_ name: String) {
        guard board.labels.contains(where: { $0.name == name }) else { return }
        let at = now()
        update { b in
            b.labels.removeAll { $0.name == name }
            Self.relabel(&b, name) { _ in nil }
            for t in b.tasks.indices where Self.has(b.tasks[t].labels, name) {
                b.tasks[t].labels.removeAll { $0.caseInsensitiveCompare(name) == .orderedSame }
                b.tasks[t].updatedAt = at
            }
        }
    }

    /// The tasks wearing `name`, matched as the cards match it: case aside.
    func uses(ofLabel name: String) -> Int {
        board.tasks.filter { Self.has($0.labels, name) }.count
    }

    private nonisolated static func has(_ labels: [String], _ name: String) -> Bool {
        labels.contains { $0.caseInsensitiveCompare(name) == .orderedSame }
    }

    /// `labels` with `name` (case aside) as `fresh`, once, where it was.
    private nonisolated static func renaming(_ labels: [String], _ name: String, to fresh: String) -> [String] {
        var out: [String] = []
        for l in labels {
            let kept = l.caseInsensitiveCompare(name) == .orderedSame ? fresh : l
            if !has(out, kept) { out.append(kept) }
        }
        return out
    }

    /// Templates and saved views: `name` renamed, or dropped when `to` gives nil.
    private nonisolated static func relabel(_ b: inout Board, _ name: String, to: (String) -> String?) {
        for i in b.templates.indices where has(b.templates[i].labels, name) {
            if let fresh = to(name) { b.templates[i].labels = renaming(b.templates[i].labels, name, to: fresh) }
            else { b.templates[i].labels.removeAll { $0.caseInsensitiveCompare(name) == .orderedSame } }
        }
        for i in b.savedViews.indices {
            let matched = b.savedViews[i].filter.labels.filter { $0.caseInsensitiveCompare(name) == .orderedSame }
            guard !matched.isEmpty else { continue }
            b.savedViews[i].filter.labels.subtract(matched)
            if let fresh = to(name) { b.savedViews[i].filter.labels.insert(fresh) }
        }
    }

    func saveTemplate(_ template: BoardTemplate) {
        update { b in
            if let i = b.templates.firstIndex(where: { $0.id == template.id }) { b.templates[i] = template } else { b.templates.append(template) }
        }
    }

    func deleteTemplate(_ id: UUID) { update { $0.templates.removeAll { $0.id == id } } }

    /// A template dropped on a column (and optionally a time): a new task
    /// from it, in Intake whichever column took the drop: new cards start there.
    @discardableResult
    func use(template id: UUID, day: String? = nil, startMinute: Int? = nil) -> BoardTask? {
        guard let tpl = board.templates.first(where: { $0.id == id }) else { return nil }
        let t = addTask(title: tpl.title, brief: tpl.brief, project: tpl.projectId, day: day, startMinute: startMinute,
                        estimate: tpl.estimateMinutes, priority: tpl.priority, labels: tpl.labels, checklist: tpl.subtasks, source: .template)
        return t
    }

    func template(from taskId: UUID) -> BoardTemplate? {
        guard let t = task(taskId) else { return nil }
        let tpl = BoardTemplate(title: t.title, brief: t.brief, estimateMinutes: t.estimateMinutes, priority: t.priority,
                                labels: t.labels, subtasks: t.checklist.map(\.text), projectId: t.projectId)
        saveTemplate(tpl)
        return tpl
    }

    /// Makes a task repeat: the task becomes the first copy.
    func repeatTask(_ taskId: UUID, rule: RecurrenceRule, atMinute: Int? = nil) {
        guard let t = task(taskId) else { return }
        let tpl = BoardTemplate(title: t.title, brief: t.brief, estimateMinutes: t.estimateMinutes, priority: t.priority,
                                labels: t.labels, subtasks: t.checklist.map(\.text), projectId: t.projectId)
        let r = BoardRecurrence(rule: rule, startDay: t.day ?? today, atMinute: atMinute, template: tpl)
        update { b in
            b.recurrences.append(r)
            if let i = b.tasks.firstIndex(where: { $0.id == taskId }) {
                b.tasks[i].recurrenceId = r.id
                if b.tasks[i].day == nil { b.tasks[i].day = today }
                if let atMinute { b.tasks[i].startMinute = atMinute }
            }
        }
        dayChanged()
    }

    /// Stops a recurrence: no copies after today; the open ones stay.
    func stopRepeating(_ recurrenceId: UUID) {
        update { b in
            if let i = b.recurrences.firstIndex(where: { $0.id == recurrenceId }) { b.recurrences[i].stoppedAfter = today }
        }
    }

    /// Every open copy takes this task's title, notes, estimate, labels and subtasks.
    func updateOpenCopies(like taskId: UUID) {
        guard let t = task(taskId), let rid = t.recurrenceId else { return }
        update { b in
            if let r = b.recurrences.firstIndex(where: { $0.id == rid }) {
                b.recurrences[r].template = BoardTemplate(title: t.title, brief: t.brief, estimateMinutes: t.estimateMinutes,
                                                          priority: t.priority, labels: t.labels, subtasks: t.checklist.map(\.text),
                                                          projectId: t.projectId)
            }
            for i in b.tasks.indices where b.tasks[i].recurrenceId == rid && !b.tasks[i].isDone && b.tasks[i].id != t.id {
                b.tasks[i].title = t.title; b.tasks[i].brief = t.brief; b.tasks[i].estimateMinutes = t.estimateMinutes
                b.tasks[i].labels = t.labels; b.tasks[i].checklist = t.checklist.map { BoardCheck(text: $0.text) }
                b.tasks[i].updatedAt = now()
            }
        }
    }
}
