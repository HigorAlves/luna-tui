import Testing
@testable import LunaMachine

/// What is typed goes out one request a ticket at a time, each field on the seq it was typed over.
struct TicketOutgoingTests {
    @Test func whatIsTypedInAMomentIsOneRequest() {
        var out = TicketOutgoing()
        out.edit("t", ["title": "A"], over: 10)
        out.edit("t", ["title": "AB", "day": "2026-12-01"], over: 10)
        #expect(out.ready == ["t"] && out.unsent("t") == ["title": "AB", "day": "2026-12-01"])
        #expect(out.next("t") == .init(ticket: "t", changes: ["title": "AB", "day": "2026-12-01"], seq: 10))
        #expect(out.next("t") == nil && out.unsent("t").isEmpty && out.ready.isEmpty)
        out.taken("t", seq: 11)
        #expect(out.isEmpty)
    }

    /// Typing on while a request is out is an edit of one's own text.
    @Test func anEditNeverConflictsWithTheOneBeforeIt() {
        var out = TicketOutgoing()
        out.edit("t", ["title": "A"], over: 10)
        _ = out.next("t")
        out.edit("t", ["title": "AB"], over: 10)
        #expect(out.next("t") == nil, "one at a time")
        out.taken("t", seq: 12)
        #expect(out.next("t") == .init(ticket: "t", changes: ["title": "AB"], seq: 12))
    }

    /// Someone else's change of another field came meanwhile: that field's edit keeps the seq it was typed over.
    @Test func anotherFieldKeepsTheSeqItWasTypedOver() {
        var out = TicketOutgoing()
        out.edit("t", ["title": "A"], over: 10)
        _ = out.next("t")
        out.edit("t", ["description": "D", "title": "AB"], over: 10)
        out.taken("t", seq: 12)
        #expect(out.next("t") == .init(ticket: "t", changes: ["description": "D"], seq: 10))
        out.taken("t", seq: 13)
        #expect(out.next("t") == .init(ticket: "t", changes: ["title": "AB"], seq: 12))
    }

    @Test func aFieldTypedOverIsStillOverWhereItBegan() {
        var out = TicketOutgoing()
        out.edit("t", ["title": "A"], over: 10)
        out.edit("t", ["title": "AB"], over: 11)
        #expect(out.next("t")?.seq == 10, "the machine's 11 may have been another title")
    }

    @Test func aRefusalTakesWhatWasTypedOverItAndNothingElse() {
        var out = TicketOutgoing()
        out.edit("t", ["title": "A"], over: 10)
        _ = out.next("t")
        out.edit("t", ["title": "AB", "day": nil], over: 10)
        #expect(out.refused("t") == ["title": "AB"])
        #expect(out.unsent("t") == ["day": nil] && out.ready == ["t"])
        #expect(out.refused("other").isEmpty)
    }

    @Test func ticketsDontWaitForEachOther() {
        var out = TicketOutgoing()
        out.edit("a", ["title": "A"], over: 1)
        out.edit("b", ["title": "B"], over: 2)
        _ = out.next("a")
        #expect(out.ready == ["b"] && out.next("b")?.seq == 2)
        out.forget("a")
        #expect(!out.isEmpty)
        out.forget()
        #expect(out.isEmpty)
    }
}
