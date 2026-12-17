import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Pin, snooze, park (Labs: Session tools): triage a long sidebar without closing anything.
@Suite(.tags(.ui)) @MainActor struct SessionShelvesTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func row(_ id: String, ago: TimeInterval = 0, terminal: Bool = false) -> SessionGroups.Row {
        SessionGroups.Row(id: id, source: terminal ? .terminal(id) : .own(UUID()), kind: .claudeCode, title: id, subline: "",
                          hex: "#fff", unread: false, lastActivity: now.addingTimeInterval(-ago))
    }

    private var groups: [SessionGroups.Group] {
        [SessionGroups.Group(id: "/w/luna", title: "luna", rows: [row("a"), row("b", ago: 60), row("c", ago: 120)]),
         SessionGroups.Group(id: "/w/site", title: "site", rows: [row("d", ago: 30), row("t", ago: 40, terminal: true)])]
    }

    @Test func pinnedFirstSnoozedHiddenParkedInItsFold() {
        let shelves: [String: SessionShelves.Shelf] = [
            "b": .init(pinned: true),
            "c": .init(snoozedUntil: now.addingTimeInterval(3600)),
            "d": .init(parked: true),
        ]
        let l = SessionShelves.arrange(groups, shelves: shelves, now: now)
        #expect(l.pinned.map(\.id) == ["b"])
        #expect(l.groups.map(\.id) == ["/w/luna", "/w/site"])
        #expect(l.groups.flatMap(\.rows).map(\.id) == ["a", "t"])
        #expect(l.snoozed.map(\.id) == ["c"] && l.snoozedBack == now.addingTimeInterval(3600))
        #expect(l.parked.map(\.id) == ["d"])
        #expect(SessionShelves.arrange(groups, shelves: [:], now: now).pinned.isEmpty, "nothing on a shelf: the list as it was")
    }

    @Test func aSnoozePastItsTimeIsBackInTheList() {
        let l = SessionShelves.arrange(groups, shelves: ["c": .init(snoozedUntil: now.addingTimeInterval(-1))], now: now)
        #expect(l.snoozed.isEmpty && l.groups.flatMap(\.rows).contains { $0.id == "c" })
    }

    @Test func theNextWakeIsTheEarliestSnoozeToCome() {
        let shelves: [String: SessionShelves.Shelf] = ["a": .init(snoozedUntil: now + 600), "b": .init(snoozedUntil: now + 60),
                                                       "c": .init(snoozedUntil: now - 60)]
        #expect(SessionShelves.nextWake(shelves.values.map(\.snoozedUntil), now: now) == now + 60)
        #expect(SessionShelves.nextWake([], now: now) == nil)
    }

    @Test func upAndDownMoveThroughWhatShows() {
        let l = SessionShelves.arrange(groups, shelves: ["b": .init(pinned: true), "d": .init(parked: true)], now: now)
        let order = SessionShelves.order(l, parkedOpen: false)
        #expect(order == ["b", "a", "c", "t"])
        #expect(SessionShelves.order(l, parkedOpen: true) == ["b", "a", "c", "t", "d"])
        #expect(SessionShelves.move("a", by: 1, in: order) == "c")
        #expect(SessionShelves.move("a", by: -1, in: order) == "b")
        #expect(SessionShelves.move("t", by: 1, in: order) == "t", "the end stays")
        #expect(SessionShelves.move(nil, by: 1, in: order) == "b")
        #expect(SessionShelves.move("gone", by: -1, in: order) == "b")
    }

    @Test func theKeys() {
        #expect(SessionShelves.key("p") == .pin && SessionShelves.key("P") == .pin)
        #expect(SessionShelves.key("s") == .snooze)
        #expect(SessionShelves.key("x") == nil)
    }

    @Test func snoozeChoices() {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        let at = cal.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: 15, minute: 20))!
        let choices = SessionShelves.snoozeChoices(now: at, calendar: cal)
        #expect(choices.map(\.label) == ["1 hour", "Tomorrow 9:00"])
        #expect(choices[0].until == at + 3600)
        #expect(choices[1].until == cal.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 9))!)
    }

    @Test func theFoldsSayWhatTheyHold() {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        let back = cal.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: 14))!
        #expect(SessionShelves.snoozedLine(count: 2, back: back, now: back - 3600, calendar: cal) == "Snoozed · 2 · back at 14:00")
        #expect(SessionShelves.snoozedLine(count: 1, back: back, now: back - 86_400, calendar: cal) == "Snoozed · 1 · back Mon 14:00")
        #expect(SessionShelves.parkedLine(5) == "Parked · 5")
    }

    @Test func terminalRowsHaveNoShelf() {
        #expect(!SessionShelves.canShelve(row("t", terminal: true)) && SessionShelves.canShelve(row("a")))
    }

    // MARK: - In the store

    private func waiting(_ held: HookServer.HeldRequests) -> (AgentSessionStore, UUID) {
        let store = AgentSessionStore(archive: nil, held: held)
        var s = AgentSession(id: UUID(), kind: .claudeCode, cwd: URL(fileURLWithPath: "/w"), agentSessionId: "t1")
        s.status = .idle
        store.preview(s)
        return (store, s.id)
    }

    @Test func aSessionThatStartsWaitingOnYouLeavesSnoozeAndPark() async {
        let held = HookServer.HeldRequests()
        let (store, id) = waiting(held)
        store.snooze(id, until: Date().addingTimeInterval(3600))
        store.park(id, true)
        held.approvals = [ApprovalInfo(sessionId: "t1", tool: "Bash", command: "make")]
        await soon { store.sessions[0].status == .approval }
        let s = store.sessions[0]
        #expect(s.status == .approval)
        #expect(s.snoozedUntil == nil && !s.parked)
    }

    @Test func aSnoozeThatEndsComesBackUnread() {
        let (store, id) = waiting(HookServer.HeldRequests())
        let t = Date()
        store.snooze(id, until: t.addingTimeInterval(60))
        #expect(store.nextSnoozeWake == t.addingTimeInterval(60))
        store.wakeSnoozes(now: t.addingTimeInterval(61))
        #expect(store.sessions[0].snoozedUntil == nil && store.sessions[0].unread)
        #expect(store.nextSnoozeWake == nil)
    }

    @Test func theShelfIsSavedWithTheSession() {
        var s = AgentSession(id: UUID(), kind: .claudeCode, cwd: URL(fileURLWithPath: "/w"))
        s.pinned = true; s.parked = true; s.snoozedUntil = now
        let back = SavedSession(s).session
        #expect(back?.pinned == true && back?.parked == true && back?.snoozedUntil == now)
        // An older save, without the fields, reads as on no shelf.
        let old = try? JSONDecoder().decode(SavedSession.self, from: Data("""
        {"id":"\(UUID().uuidString)","kind":"claudeCode","cwd":"/w","title":"t","mode":"default","messages":[],"lastActivity":0}
        """.utf8))
        #expect(old?.session?.pinned == false && old?.session?.snoozedUntil == nil)
    }

    @Test func pinToggles() {
        let (store, id) = waiting(HookServer.HeldRequests())
        store.pin(id, true)
        #expect(store.sessions[0].pinned)
        store.pin(id, false)
        #expect(!store.sessions[0].pinned)
    }
}
