import Foundation
import LunaMachine
import Testing
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

struct SlackKeysTests {
    private static let slack: [SlackKeys.Facts] = {
        var out: [SlackKeys.Facts] = []
        for off in [nil, [:], [.reply: "no token", .nudge: "no token", .task: "already a ticket", .kind: "not assessed yet", .relation: "not assessed yet"]] as [[MachineSlackAction.Name: String]?] {
            for priority in [nil, ChatPriority.p0, .p2, .p3] {
                for flag in [false, true] {
                    out.append(SlackKeys.Facts(off: off, priority: priority, isDone: flag, waitsOnOthers: flag, hasLink: !flag, hasTicket: flag, hasRows: !flag,
                                               reading: flag, offline: flag ? "the machine isn't connected" : nil))
                }
            }
        }
        return out
    }()
    private static let watches = [false, true].flatMap { a in [false, true].map { WatchKeys.Facts(picked: a, builtin: $0, hasRows: a, hasWorkspace: $0) } }

    @Test func theirKeysHold() {
        #expect(KeyAudit.problems(SlackKeys.self, facts: Self.slack) == [])
        #expect(KeyAudit.problems(WatchKeys.self, facts: Self.watches) == [])
    }

    /// The plan's "Slack" row, as it is written there.
    @Test func theyAreThePlans() {
        func keys<S: KeySurface>(_ s: S.Type) -> Set<String> { Set(s.bindings.map(\.keys)) }
        #expect(keys(SlackKeys.self).isSuperset(of: ["r", "t", "d", "s", "o", "N", "!", "-", "c", "L", "W", "R", "1-6"]))
        #expect(keys(WatchKeys.self).isSuperset(of: ["n", "d", "space", "e"]))
    }

    private func match(_ facts: SlackKeys.Facts, _ key: KeyStroke) -> KeyMatch { KeyTable([SlackKeys.rows(facts)]).resolve(KeyInput(key)) }
    private func label(_ facts: SlackKeys.Facts, _ key: KeyStroke) -> String? { if case .run(let row) = match(facts, key) { row.label } else { nil } }
    private func why(_ facts: SlackKeys.Facts, _ key: KeyStroke) -> String? { if case .off(_, let why) = match(facts, key) { why } else { nil } }

    @Test func aLettersCaseIsAnotherKey() {
        #expect(label(.init(), KeyStroke("r"))?.hasPrefix("reply") == true && label(.init(), KeyStroke("R")) == "read Slack now")
        #expect(label(.init(waitsOnOthers: true), KeyStroke("N"))?.hasPrefix("nudge") == true && match(.init(), KeyStroke("n")) == .none)
        #expect(label(.init(), KeyStroke("l")) == "next group" && label(.init(), KeyStroke("L"))?.hasPrefix("link") == true)
    }

    @Test func whatIsOffSaysTheMachinesReason() {
        #expect(why(.init(off: nil), KeyStroke("d")) == SlackKeys.none)
        #expect(why(.init(off: [.task: "already a ticket"]), KeyStroke("t")) == "already a ticket")
        #expect(why(.init(off: [.done: "already done"], offline: "the machine isn't connected"), KeyStroke("d")) == "the machine isn't connected")
        #expect(why(.init(priority: .p0), KeyStroke("!")) == "already P0" && why(.init(priority: .p3), KeyStroke("-")) == "already P3")
        #expect(why(.init(), KeyStroke("N")) == "only while waiting on them")
        #expect(label(.init(offline: "x"), KeyStroke("j")) == "next message", "what was read is still walked")
    }

    /// Nothing is sent by a held key, and what takes a watch away asks.
    @Test func nothingRepeatsButMoves() {
        for key in ["r", "t", "d", "s", "!", "-", "R"] { #expect(KeyTable([SlackKeys.rows(.init(priority: .p1))]).resolve(KeyInput(KeyStroke(key.first!), repeating: true)) == .inert, "\(key)") }
        #expect(WatchKeys.bindings.filter { $0.risk != .none }.map(\.action) == [.remove] && WatchKeys.bindings.first { $0.action == .remove }?.risk == .destructive)
    }

    @Test func eStepsTheFloorRound() {
        var floor: MachineSlackPriority?
        var seen: [String] = []
        for _ in 0..<5 { floor = WatchKeys.nextFloor(floor); seen.append(floor?.rawValue ?? "none") }
        #expect(seen == ["P3", "P2", "P1", "P0", "none"])
    }

    @Test func groupsAreWalkedRound() {
        func item(_ id: String) -> SlackItem { SlackItem(id: id, kind: .mention, channel: .init(id: "C", name: "c", kind: .channel), author: .init(id: "U", name: "U", isBot: false), text: "", ts: "1", arrivedAt: .now) }
        let groups = [InboxSlack.Group(id: "needsReply", title: "", items: [item("a"), item("b")]), InboxSlack.Group(id: "fyi", title: "", items: [item("c")]),
                      InboxSlack.Group(id: "done", title: "", items: [item("d")], folds: true, open: false)]
        #expect(InboxSlack.step(from: "b", by: 1, in: groups)?.id == "fyi" && InboxSlack.step(from: "a", by: -1, in: groups)?.id == "done")
        #expect(InboxSlack.step(from: nil, by: 1, in: groups)?.id == "needsReply" && InboxSlack.step(from: "x", by: 1, in: []) == nil)
    }
}
