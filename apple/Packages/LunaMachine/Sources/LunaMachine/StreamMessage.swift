import Foundation

/// One message on the machine's `/events` stream that Luna reads. Everything else the stream
/// carries (the board's task events, old snapshots) is `other`, and a message this build can't
/// read is `other` too: the stream never stops for one.
public enum StreamMessage: Equatable, Sendable {
    /// The inbox changed; the whole snapshot rides along.
    case githubPRs(PrSnapshot)
    /// Every open PR in the repos you reach changed.
    case githubAllPRs(PrSnapshot)
    /// What changed in the inbox since the poll before.
    case githubActivity([PrActivity])
    /// A task changed (Luna keeps the PR tasks).
    case taskUpdated(MachineTask)
    /// A task is gone.
    case taskDeleted(String, seq: Int?)
    /// A message of a type Luna reads that this build couldn't: its type, the id and the
    /// seq it named, never its content.
    case unreadable(event: String, id: String?, seq: Int?)
    /// A planner entity changed or is new, or is gone.
    case entityUpdated(StreamEntity)
    case entityDeleted(StreamEntity.Kind, id: String, seq: Int)
    /// The machine can't replay from what was asked: everything is read again, and `seq` is where to go
    /// on from. Before `ready`, in place of the replay.
    case reset(seq: Int, reason: ResetReason)
    /// A stage's run began, or is over.
    case runStarted(RunStarted)
    case runEnded(RunEnded)
    /// An area's list is another one: it is read again.
    case changed(MachineChange)
    /// The replay is done; live from here.
    case ready
    /// The machine is still there (every 15 s).
    case ping
    case other(String)

    /// Why the machine doesn't replay: its tombstones are gone, or `since` is past its newest.
    public enum ResetReason: String, LenientEnum { case pruned, ahead, unknown }

    /// Where a message about a task or an entity is in the machine's one sequence of changes.
    public var seq: Int? {
        switch self {
        case .taskUpdated(let task): task.seq
        case .taskDeleted(_, let seq), .unreadable(_, _, let seq): seq
        case .entityUpdated(let entity): entity.seq
        case .entityDeleted(_, _, let seq): seq
        default: nil
        }
    }

    /// Reads one event; never throws.
    public static func read(_ event: ServerSentEvent, decoder: JSONDecoder = JSONDecoder()) -> StreamMessage {
        let data = Data(event.data.utf8)
        switch event.event {
        case "ready": return .ready
        case "ping": return .ping
        case "github.prs":
            if let m = try? decoder.decode(SnapshotMessage.self, from: data) { return .githubPRs(m.snapshot) }
        case "github.prs.all":
            if let m = try? decoder.decode(SnapshotMessage.self, from: data) { return .githubAllPRs(m.snapshot) }
        case "github.activity":
            if let m = try? decoder.decode(ActivityMessage.self, from: data) { return .githubActivity(m.activity) }
        case "task.updated":
            if let m = try? decoder.decode(TaskMessage.self, from: data) { return .taskUpdated(m.task.numbered(m.seq)) }
        case "task.deleted":
            if let m = try? decoder.decode(Named.self, from: data), let id = m.id { return .taskDeleted(id, seq: m.seq) }
        case "entity.updated":
            if let m = try? decoder.decode(ChangeWire.Entity.self, from: data) { return .entityUpdated(m.entity) }
        case "entity.deleted":
            if let m = try? decoder.decode(ChangeWire.Deleted.self, from: data) { return .entityDeleted(m.entity, id: m.id, seq: m.seq) }
        case "reset":
            if let m = try? decoder.decode(ChangeWire.Reset.self, from: data) { return .reset(seq: m.seq, reason: m.reason) }
        case "run.started":
            if let m = try? decoder.decode(ChangeWire.Run.self, from: data) { return .runStarted(m.started) }
        case "run.ended":
            if let m = try? decoder.decode(ChangeWire.Run.self, from: data) { return .runEnded(m.ended) }
        default: return MachineChange.read(event.event, data, decoder: decoder).map(StreamMessage.changed) ?? .other(event.event)
        }
        let named = try? decoder.decode(Named.self, from: data)
        return .unreadable(event: event.event, id: named?.id ?? named?.task?.id, seq: named?.seq)
    }

    /// Only the ids and the seq of a message that couldn't be read, whichever of them can be.
    private struct Named: Decodable {
        struct Inner: Decodable { let id: String? }
        let id: String?
        let task: Inner?
        let seq: Int?
        enum CodingKeys: String, CodingKey { case id, task, seq }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try? c.decodeIfPresent(String.self, forKey: .id)
            task = try? c.decodeIfPresent(Inner.self, forKey: .task)
            seq = try? c.decodeIfPresent(Int.self, forKey: .seq)
        }
    }

    private struct SnapshotMessage: Decodable { let snapshot: PrSnapshot }
    private struct ActivityMessage: Decodable { let activity: [PrActivity] }
    private struct TaskMessage: Decodable {
        let task: MachineTask
        let seq: Int?
        enum CodingKeys: String, CodingKey { case task, seq }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            task = try c.decode(MachineTask.self, forKey: .task)
            seq = try? c.decodeIfPresent(Int.self, forKey: .seq)
        }
    }
}
