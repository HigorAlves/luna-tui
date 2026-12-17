import Foundation
import Testing
@testable import LunaMachine

private func read(_ event: String, _ data: String) -> StreamMessage {
    StreamMessage.read(ServerSentEvent(event: event, data: data))
}

/// What the contract adds to the stream ("Messages").
@Suite struct EntityMessageTests {
    @Test func anEntityCarriesItsKindItsSeqAndItsValueAsItCame() throws {
        let message = read("entity.updated", #"{"type":"entity.updated","entity":"label","id":"l1","seq":41,"value":{"id":"l1","seq":41,"name":"bug","hue":12}}"#)
        guard case .entityUpdated(let entity) = message else { Issue.record("not an entity: \(message)"); return }
        #expect(entity.kind == .label && entity.id == "l1" && entity.seq == 41 && message.seq == 41)
        #expect(entity.value == .object(["id": "l1", "seq": 41, "name": "bug", "hue": 12]))
        struct Named: Decodable { let name: String }
        #expect(try entity.decoded(as: Named.self).name == "bug")
        #expect(read("entity.deleted", #"{"type":"entity.deleted","entity":"subtask","id":"s1","seq":42}"#) == .entityDeleted(.subtask, id: "s1", seq: 42))
    }

    @Test func aKindThisBuildDoesNotKnowStillMovesTheCursor() {
        let message = read("entity.updated", #"{"entity":"mural","id":"m1","seq":43,"value":null}"#)
        #expect(message == .entityUpdated(StreamEntity(kind: .unknown, id: "m1", seq: 43, value: .null)))
        #expect(message.seq == 43)
    }

    @Test func oneThatCantBeReadIsNamedWithItsSeqAndNeverItsContent() {
        #expect(read("entity.updated", #"{"entity":"label","id":"l1","seq":44}"#) == .unreadable(event: "entity.updated", id: "l1", seq: 44))
        #expect(read("entity.deleted", #"{"entity":"label","seq":45}"#) == .unreadable(event: "entity.deleted", id: nil, seq: 45))
        #expect(read("entity.updated", "not json") == .unreadable(event: "entity.updated", id: nil, seq: nil))
    }

    @Test func everyEntityOfTheContractHasAKind() {
        for name in ["project", "label", "template", "recurrence", "view", "day", "focus", "recipe", "comment", "subtask"] {
            #expect(StreamEntity.Kind(rawValue: name) != nil, "\(name)")
        }
    }

    @Test func aResetSaysWhereToGoOnFrom() {
        #expect(read("reset", #"{"type":"reset","seq":90,"reason":"pruned"}"#) == .reset(seq: 90, reason: .pruned))
        #expect(read("reset", #"{"type":"reset","seq":4,"reason":"ahead"}"#) == .reset(seq: 4, reason: .ahead))
        #expect(read("reset", #"{"seq":4,"reason":"moon"}"#) == .reset(seq: 4, reason: .unknown))
        // It is no change in the sequence: the cursor takes it on its own terms.
        #expect(read("reset", #"{"seq":4,"reason":"ahead"}"#).seq == nil)
        #expect(read("reset", "{}") == .unreadable(event: "reset", id: nil, seq: nil))
    }
}

@Suite struct RunMessageTests {
    @Test func aRunStartsAndEnds() {
        let started = read("run.started", #"{"type":"run.started","taskId":"t1","runId":"r1","stage":"implementing","attempt":2,"engine":"claude:opus","startedAt":"2026-12-01T10:00:00Z"}"#)
        #expect(started == .runStarted(RunStarted(taskId: "t1", runId: "r1", stage: "implementing", attempt: 2, engine: "claude:opus", startedAt: "2026-12-01T10:00:00Z")))
        let ended = read("run.ended", #"{"type":"run.ended","taskId":"t1","runId":"r1","stage":"implementing","status":"passed","outcome":null,"endedAt":"2026-12-01T10:05:00Z"}"#)
        #expect(ended == .runEnded(RunEnded(taskId: "t1", runId: "r1", stage: "implementing", status: "passed", outcome: nil, endedAt: "2026-12-01T10:05:00Z")))
    }

    @Test func whatItsDetailsSayMayBeMissingItsIdsMayNot() {
        #expect(read("run.started", #"{"taskId":"t1","runId":"r1"}"#) == .runStarted(RunStarted(taskId: "t1", runId: "r1")))
        #expect(read("run.ended", #"{"taskId":"t1","runId":"r1","outcome":{"deep":1}}"#) == .runEnded(RunEnded(taskId: "t1", runId: "r1")))
        #expect(read("run.started", #"{"taskId":"t1"}"#) == .unreadable(event: "run.started", id: nil, seq: nil))
    }
}

@Suite struct ChangedMessageTests {
    @Test(arguments: ["inbox", "notices", "floor", "jira", "slack", "backlog", "tickets", "compliance", "economy", "repos", "settings", "credentials", "budgets", "job"])
    func everyInvalidationOfTheContractNamesItsArea(_ area: String) {
        guard case .changed(let change) = read("\(area).changed", #"{"type":"\#(area).changed"}"#) else { Issue.record("not a change"); return }
        #expect(change.area.rawValue == area && change.area != .unknown && change.name == area)
    }

    @Test func itCarriesWhatItNames() {
        let change = { (event: String, data: String) -> MachineChange? in
            if case .changed(let c) = read(event, data) { c } else { nil }
        }
        #expect(change("jira.changed", #"{"site":"acme.atlassian.net"}"#)?.site == "acme.atlassian.net")
        #expect(change("slack.changed", #"{"workspace":"T01"}"#)?.workspace == "T01")
        let settings = change("settings.changed", #"{"area":"jira","rev":7}"#)
        #expect(settings?.settingsArea == "jira" && settings?.rev == 7)
        #expect(change("credentials.changed", #"{"id":"c1"}"#)?.id == "c1")
        let budget = change("budgets.changed", #"{"scope":"project","id":"p1"}"#)
        #expect(budget?.scope == "project" && budget?.id == "p1")
        let job = change("job.changed", #"{"id":"j1","state":"done"}"#)
        #expect(job?.id == "j1" && job?.state == "done")
    }

    /// Whatever it carries, it says one thing: read that list again.
    @Test func oneThisBuildDoesNotKnowOrCantReadIsStillAnInvalidation() {
        #expect(read("murals.changed", "{}") == .changed(MachineChange(area: .unknown, name: "murals")))
        #expect(read("jira.changed", "not json") == .changed(MachineChange(area: .jira, name: "jira")))
        #expect(read("jira.changed", #"{"site":4}"#) == .changed(MachineChange(area: .jira, name: "jira")))
        #expect(read("slack.items", "{}") == .other("slack.items"))
    }
}

/// `reset` and `instanceId` (the contract's "Instance and reset").
@Suite struct StreamInstanceTests {
    @Test func aResetMovesTheCursorToItsSeqBothWays() {
        var c = StreamCursor()
        c.connecting(to: "A")
        c.opened(since: 100)
        c.heard(.reset(seq: 40, reason: .ahead))
        #expect(c.since(newest: 40) == 40)
        c.heard(.reset(seq: 400, reason: .pruned))
        #expect(c.since(newest: 500) == 400)
    }

    @Test func aMachineThatNamesItsInstanceIsAskedFromTheCursorNeverCappedByAList() {
        var c = StreamCursor()
        c.connecting(to: "A")
        c.opened(since: 3)
        c.heard(.entityDeleted(.label, id: "l", seq: 9))
        // The list's newest is below: what was newest is gone, which only the instance can tell from a database that started over.
        #expect(c.since(newest: 7) == 9)
        #expect(c.since(newest: nil) == 9)
        c.connecting(to: "A")
        #expect(c.since(newest: 7) == 9)
    }

    @Test func anotherInstanceDropsIt() {
        var c = StreamCursor()
        c.connecting(to: "A")
        c.opened(since: 3)
        c.heard(.taskDeleted("t", seq: 9))
        c.connecting(to: "B")
        #expect(c.since(newest: 2) == 2)
        #expect(c.since(newest: nil) == nil)
    }

    @Test func aMachineThatNamesNoneIsAskedAsBefore() {
        var c = StreamCursor()
        c.connecting(to: nil)
        c.opened(since: 3)
        c.heard(.taskDeleted("t", seq: 9))
        #expect(c.since(newest: 7) == 7)
        #expect(c.since(newest: nil) == nil)
    }

    @Test func healthSaysItsInstance() throws {
        let health = try JSONDecoder().decode(MachineHealth.self, from: Data(#"{"ok":true,"problems":[],"instanceId":"i1","version":"2.6.0"}"#.utf8))
        #expect(health.instanceId == "i1" && health.version == "2.6.0")
        #expect(try JSONDecoder().decode(MachineHealth.self, from: Data(#"{"ok":true,"instanceId":4}"#.utf8)).instanceId == nil)
    }
}
