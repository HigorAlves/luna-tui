import Foundation
import LunaMachine
import Testing
@testable import Luna

/// What keeps a board of hundreds of tickets quick.
@MainActor
@Suite(.tags(.process))
struct BoardPerformanceTests {
    private func board() -> (Board, BoardTask) {
        var b = Board()
        let project = BoardProject(name: "luna-notch")
        b.projects = [project]
        b.labels = [BoardLabel(name: "Agents", hue: 4), BoardLabel(name: "other", hue: 1)]
        b.settings.dueDates = true
        var t = BoardTask(number: 14, title: "Resume sessions", columnId: BoardStage.intake.rawValue, order: 1)
        t.projectId = project.id
        t.labels = ["agents", "unknown"]
        b.tasks = [t, BoardTask(number: 15, title: "Another", columnId: BoardStage.intake.rawValue, order: 2)]
        return (b, t)
    }

    /// SwiftUI compares a card's inputs on every update: a board among them is every ticket compared, once per card.
    @Test func aCardHoldsNoBoard() {
        let (b, t) = board()
        let card = BoardCardView(task: t, context: .init(t, in: b), view: b.view, session: nil, runState: nil, focused: false,
                                 onToggleDone: {}, onStart: {}, onOpenSession: {}, onOpenPullRequest: {})
        #expect(!Swift.Mirror(reflecting: card).children.contains { $0.value is Board })
    }

    @Test func aCardReadsFromItsBoardWhatItShows() {
        var (b, t) = board()
        let context = BoardCardView.Context(t, in: b)
        #expect(context.displayId == b.displayId(of: t) && context.displayId != nil)
        #expect(context.project == .init(name: "luna-notch", hue: b.projects[0].hue))
        #expect(context.dueDates && !context.readOnly)
        #expect(context.labelHues == ["agents": 4], "matched whatever its case; one the board doesn't know has none")
        // Another ticket changing is nothing to this card.
        b.tasks[1].title = "Renamed"
        #expect(BoardCardView.Context(t, in: b) == context)
        b.machine = BoardMachineState(setUp: true, readOnly: "The Harness is down.", readAt: nil, failure: nil)
        #expect(BoardCardView.Context(t, in: b).readOnly)
    }

    /// The machine's updates come in bunches, and each draw rebuilds the whole board.
    @Test func updatesThatArriveTogetherAreDrawnTogether() async throws {
        let sleeper = ManualSleeper()
        let rig = MachineBoardRig(gather: .milliseconds(30), gatherSleep: { await sleeper.sleep($0) })
        try await rig.live()
        let draw = rig.domain.onChange
        var drawn: [String] = []
        rig.domain.onChange = { draw?(); drawn.append(rig.task.title) }
        for seq in 101...105 { rig.says(["title": .string("v\(seq)")], seq: seq) }
        #expect(drawn == ["v101"], "the first at once")
        await eventually("the first gather is waiting") { sleeper.waitingCount == 1 }
        sleeper.fire()
        await eventually("the rest, in one") { drawn == ["v101", "v105"] }
        // Drawing the rest starts one more gather; it ends with nothing held.
        await eventually("the next gather is waiting") { sleeper.waitingCount == 1 }
        sleeper.fire()
        for _ in 0..<10 { await Task.yield() }
        rig.says(["title": "later"], seq: 110)
        #expect(drawn.last == "later", "one on its own isn't held back")
    }

    private func ticket(_ n: Int, _ changes: [String: WireValue] = [:]) -> MachineTicket {
        TicketJSON.ticket(changes.merging(["id": .string(String(format: "0f8c1d1e-0000-4000-8000-%012d", n)), "number": .int(n)]) { a, _ in a })
    }

    private func source(_ tickets: [MachineTicket]) -> MachineBoardMap.Source {
        var s = MachineBoardMap.Source(tickets: Dictionary(uniqueKeysWithValues: tickets.map { ($0.id, $0) }))
        label(&s, "agents", seq: 5)
        return s
    }

    private func label(_ s: inout MachineBoardMap.Source, _ name: String, seq: Int) {
        s.planner.heard(.entityUpdated(StreamEntity(kind: .label, id: TicketJSON.label, seq: seq,
            value: ["id": .string(TicketJSON.label), "seq": .int(seq), "name": .string(name), "hue": 0, "excludedFromCapacity": false])))
    }

    @Test func onlyATicketThatChangedIsMadeAgain() {
        var s = source([ticket(1), ticket(2), ticket(3)])
        let made = MachineBoardMap.Made()
        #expect(MachineBoardMap.board(s, made: made) == MachineBoardMap.board(s) && made.fresh == 3)
        _ = MachineBoardMap.board(s, made: made)
        #expect(made.fresh == 0)
        let changed = ticket(2, ["title": "Renamed"])
        s.tickets[changed.id] = changed
        #expect(MachineBoardMap.board(s, made: made) == MachineBoardMap.board(s) && made.fresh == 1)
        s.tickets[changed.id] = nil
        #expect(MachineBoardMap.board(s, made: made).tasks.count == 2 && made.fresh == 0)
    }

    /// A card kept from before must never be a stale one: each is checked against a board made from nothing.
    @Test func whateverElseACardIsMadeOfMakesItAgain() throws {
        var s = source([ticket(1), ticket(2)])
        let made = MachineBoardMap.Made()
        _ = MachineBoardMap.board(s, made: made)
        let id = ticket(1).id, uuid = try #require(UUID(uuidString: id))
        func again(_ count: Int, _ what: Comment) {
            let board = MachineBoardMap.board(s, made: made)
            #expect(board == MachineBoardMap.board(s) && made.fresh == count, what)
        }
        s.pending = [id]; again(1, "being saved")
        s.unsent[id] = ["title": "Typed"]; again(1, "typed, not sent")
        s.conflicts[id] = [(id: "c", changes: ["title": "Mine"])]; again(1, "a conflict")
        s.local.tickets[uuid] = .init(kind: .bug); again(1, "this Mac's choice")
        s.local.made[uuid] = .you; again(1, "how it was made")
        _ = s.notes.heard(.entityUpdated(StreamEntity(kind: .subtask, id: "0f8c1d1e-0000-4000-8000-0000000000c1", seq: 9,
            value: ["id": "0f8c1d1e-0000-4000-8000-0000000000c1", "taskId": .string(id), "text": "step", "done": false, "order": 0, "seq": 9])))
        again(1, "a step")
        #expect(MachineBoardMap.board(s).tasks.first { $0.id == uuid }?.checklist.map(\.text) == ["step"])
        label(&s, "renamed", seq: 12); again(2, "a label's name, on every ticket that wears it")
    }

    /// Keeping the board for the next launch writes every ticket: now and then, never after each update.
    @Test func theBoardIsKeptAWhileAfterItChanges() async throws {
        let sleeper = ManualSleeper()
        let rig = MachineBoardRig(keepAfter: .milliseconds(150), keepSleep: { await sleeper.sleep($0) })
        try await rig.live()
        rig.says(["title": "one"], seq: 101)
        rig.says(["title": "two"], seq: 102)
        #expect(rig.cache.read() == nil, "not as it happens")
        await eventually("the keep is waiting") { sleeper.waitingCount == 1 }
        sleeper.fire()
        await eventually("kept") { rig.cache.read().map { String(decoding: $0, as: UTF8.self).contains("two") } == true }
    }

    /// While updates are gathered the board shows a ticket as it was: an edit made there is made over that, so a
    /// change it didn't show yet is a conflict, never silently written over.
    @Test func anEditIsMadeOverTheTicketAsTheBoardShowedIt() async throws {
        let rig = MachineBoardRig(gather: .seconds(30))
        try await rig.live()
        rig.says(["title": "Drawn"], seq: 105)
        rig.says(["title": "Not drawn yet"], seq: 120)
        #expect(rig.task.title == "Drawn")
        rig.store.edit(TicketJSON.id) { $0.title = "Mine" }
        await eventually("sent") { rig.machine.count("PATCH \(rig.path)") == 1 }
        #expect(rig.machine.last("PATCH \(rig.path)")?.headers["If-Match"] == "105")
    }
}
