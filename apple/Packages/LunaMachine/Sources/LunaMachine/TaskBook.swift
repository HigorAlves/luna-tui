import Foundation

/// Where the event stream resumes (`GET /events?since=`): the last task change handed on, in memory
/// only. A machine that names no instance is never asked past the newest seq of a list read just before.
public struct StreamCursor: Equatable, Sendable {
    private var last: Int?
    /// Whether the open stream replays: only then does the machine send changes in seq order, so only
    /// then is every change up to the last one heard also heard.
    private var replays = false
    /// The machine's instance, when it names one (`/health`): another is another database.
    private var instance: String?

    public init() {}

    /// The machine about to be asked, before each stream: what was heard from another one is dropped.
    public mutating func connecting(to now: String?) {
        if let now, let was = instance, now != was { self = StreamCursor() }
        instance = now
    }

    /// What the next stream asks for, by the newest seq of the machine's list. A machine that names its
    /// instance is asked from the cursor, the list only being where a first stream begins: it says
    /// `reset` itself when it can't go on from there. From one that names none, a list that doesn't
    /// reach `last` is a database that started over, or whose newest task was deleted: asked from the
    /// list's own newest, both are right; nil (that isn't known) streams from now.
    public func since(newest: Int?) -> Int? {
        if instance != nil { return last ?? newest }
        return newest.map { min(last ?? $0, $0) }
    }

    /// A stream opened, asking for `since`.
    public mutating func opened(since: Int?) {
        replays = since != nil
        last = since ?? last
    }

    /// A message on the open stream.
    public mutating func heard(_ message: StreamMessage) {
        if case .reset(let seq, _) = message { last = seq; return }
        guard replays, let seq = message.seq else { return }
        last = max(last ?? seq, seq)
    }

    public mutating func forget() { self = StreamCursor() }
}

/// The machine's tasks as Luna holds them: the PR tasks that live, each only ever replaced by one as
/// new or newer. Answers, the list and the stream come in any order; the seq says which is newest.
/// Pure. A task without a seq (an older machine's) is taken as it comes.
public struct TaskBook: Sendable {
    public private(set) var tasks: [String: MachineTask] = [:]
    /// What left, by the seq it left at: an answer older than that doesn't bring it back.
    private var left: [String: Int] = [:]
    /// When each task last changed here, in `mark`s.
    private var changed: [String: Int] = [:]
    /// Now, for a list about to be asked: what changes after it is newer than that list.
    public private(set) var mark = 0

    public init() {}

    /// Holds the task, or lets it go when it ended.
    public mutating func keep(_ task: MachineTask) {
        guard isCurrent(task.id, task.seq) else { return }
        if task.isPRTask, !task.isOver {
            stamp(task.id)
            left[task.id] = nil
            if tasks[task.id] != task { tasks[task.id] = task }
        } else if task.isPRTask || tasks[task.id] != nil {
            leave(task.id, task.seq)
        }
    }

    /// A task that is gone, or that can't be read any more.
    public mutating func drop(_ id: String, seq: Int?) {
        guard isCurrent(id, seq) else { return }
        leave(id, seq)
    }

    /// The machine's list, asked for at `askedAt`: what isn't in it goes, and its numbers are the ones
    /// that count, except for what changed since it was asked.
    public mutating func adopt(_ list: [MachineTask], askedAt: Int) {
        let after = Set(changed.filter { $0.value > askedAt }.keys)
        tasks = tasks.filter { after.contains($0.key) }
        left = left.filter { after.contains($0.key) }
        changed = changed.filter { $0.value > askedAt }
        for task in list { keep(task) }
    }

    public mutating func forget() {
        tasks = [:]
        left = [:]
        changed = [:]
    }

    private func isCurrent(_ id: String, _ seq: Int?) -> Bool {
        guard let seq, let held = tasks[id]?.seq ?? left[id] else { return true }
        return seq >= held
    }

    private mutating func leave(_ id: String, _ seq: Int?) {
        stamp(id)
        tasks[id] = nil
        left[id] = seq
    }

    private mutating func stamp(_ id: String) {
        mark += 1
        changed[id] = mark
    }
}
