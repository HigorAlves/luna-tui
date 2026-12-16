import Foundation
import LunaMachine

/// What already happened on this Mac and the machine hasn't heard yet: minutes
/// focused on a ticket, what a session working one has to say. Kept in one
/// file, sent in order once the machine is there, each under its own key so
/// it counts once. Nothing to be done is ever in it.
@MainActor
final class MachineReports {
    private var outbox: Outbox?
    private let client: () -> MachineClient?
    private let now: () -> Date
    private let say: (String) -> Void
    private var pumping: Task<Void, Never>?

    /// `client` nil: the machine isn't there now, so nothing is sent.
    init(store: @autoclosure () throws -> any OutboxStore, client: @escaping () -> MachineClient?, now: @escaping () -> Date = Date.init, say: @escaping (String) -> Void = { _ in }) {
        outbox = try? Outbox(store: store())
        self.client = client
        self.now = now
        self.say = say
    }

    var pending: Int { outbox?.pending.count ?? 0 }

    /// Minutes focused on a ticket, on their day.
    func focus(_ ticket: UUID, seconds: Int, day: String) {
        let id = UUID().uuidString.lowercased()
        add(.focus, key: id, ["id": .string(id), "taskId": .string(MachineBoardMap.wire(ticket)), "day": .string(day),
                              // A day's entry is a day at most.
                              "seconds": .int(min(seconds, 86_400)), "at": .string(MachineBoardMap.iso(now()))])
    }

    /// A session's word on its ticket.
    func report(_ ticket: UUID, session: UUID, stage: TicketSession.Stage? = nil, status: TicketSession.Status? = nil, summary: String? = nil, costUsd: Double? = nil, pr: TicketSession.PR? = nil, branch: String? = nil) {
        let key = UUID().uuidString.lowercased()
        var body = TicketReport(sessionId: MachineBoardMap.wire(session), reportKey: key)
        body.stage = stage
        body.status = status
        body.summary = summary.map { String($0.prefix(4000)) }
        body.costUsd = costUsd
        body.pr = pr
        body.branch = branch
        guard let payload = try? WireValue(encoding: body) else { return }
        add(.sessionReport, key: key, ["ticket": .string(MachineBoardMap.wire(ticket)), "report": payload])
    }

    private func add(_ kind: Outbox.Kind, key: String, _ payload: WireValue) {
        guard outbox != nil else { return }
        do { try outbox?.add(kind, key: key, happenedAt: now(), payload: payload, now: now()) } catch { say("Luna couldn't keep what it has to tell the Harness.") }
        pump()
    }

    /// Sends what waits, in order, while the machine is there.
    func pump() {
        guard pumping == nil, outbox?.next != nil, client() != nil else { return }
        pumping = Task { [weak self] in
            while let self, let entry = self.outbox?.next, let client = self.client(), !Task.isCancelled {
                do {
                    try await Self.send(entry, client)
                    try self.outbox?.delivered(entry.key)
                } catch let error as MachineError {
                    guard Self.isFinal(error) else { try? self.outbox?.failed(entry.key); break }
                    // It will never be taken: let go, and said.
                    try? self.outbox?.refused(entry.key)
                    self.say(entry.kind == .focus ? "The Harness didn't take the minutes focused: \(error.message)" : "The Harness didn't take a session's report: \(error.message)")
                } catch { break }
            }
            self?.pumping = nil
        }
    }

    private static func send(_ entry: Outbox.Entry, _ client: MachineClient) async throws {
        switch entry.kind {
        case .focus: try await client.log(focus: entry.payload, key: entry.key)
        case .sessionReport:
            guard let ticket = entry.payload["ticket"]?.string, let report = entry.payload["report"] else { return }
            _ = try await client.report(ticket: ticket, body: report)
        case .unknown: break
        }
    }

    /// The machine said no to it, and will again. A machine that is away, busy or of another token may yet take it.
    private static func isFinal(_ error: MachineError) -> Bool {
        guard case .api(let status, let code, _, _) = error else { return false }
        return (400..<500).contains(status) && ![401, 403, 408, 425, 429].contains(status) && code != "idempotency_pending"
    }
}
