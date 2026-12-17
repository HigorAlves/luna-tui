import Foundation
import Testing
@testable import LunaMachine

@Suite struct MirrorTests {
    private func mirror(_ value: [String] = ["a"], version: Int = 1) -> Mirror<[String]> {
        var m = Mirror<[String]>()
        m.heard(value, version: version)
        return m
    }

    @Test func whatIsSeenIsTheServersWithThePendingIntentsOnTop() {
        var m = mirror()
        #expect(m.visible == ["a"] && !m.isPending)
        m.intend("b") { $0.append("b") }
        m.intend("c") { $0.append("c") }
        #expect(m.visible == ["a", "b", "c"])
        #expect(m.server == ["a"] && m.isPending)
    }

    @Test func anIntentWithNothingToStandOnShowsNothing() {
        var m = Mirror<[String]>()
        m.intend("b") { $0.append("b") }
        #expect(m.visible == nil && !m.isPending)
    }

    @Test func anAnswerBecomesTheServersAndLeavesTheOtherIntentsOnTop() {
        var m = mirror()
        m.intend("b") { $0.append("b") }
        m.intend("c") { $0.append("c") }
        m.answered("b", with: ["a", "b"], version: 2)
        #expect(m.server == ["a", "b"] && m.visible == ["a", "b", "c"])
        m.answered("c", with: ["a", "b", "c"], version: 3)
        #expect(m.visible == ["a", "b", "c"] && !m.isPending)
    }

    @Test func aConflictDropsTheIntentAndAdoptsTheServers() {
        var m = mirror()
        m.intend("b") { $0.append("b") }
        m.conflicted("b", with: ["theirs"], version: 4)
        #expect(m.visible == ["theirs"] && !m.isPending)
        // A 409 that says nothing newer drops only its own.
        m.intend("b") { $0.append("b") }
        m.intend("c") { $0.append("c") }
        m.conflicted("b")
        #expect(m.visible == ["theirs", "c"])
    }

    /// An edit ends by its own answer, 409 or failure, never by the server moving under it.
    @Test func anUnrelatedBumpKeepsThePendingEditOnTop() {
        var m = Mirror<TicketText>()
        m.heard(TicketText(title: "t", description: "", criteria: [], repoPath: nil), version: 1)
        m.intend("title") { $0.title = "mine" }
        m.heard(TicketText(title: "t", description: "theirs", criteria: [], repoPath: nil), version: 2)
        #expect(m.visible == TicketText(title: "mine", description: "theirs", criteria: [], repoPath: nil) && m.isPending)
        m.conflicted("title", with: TicketText(title: "t", description: "theirs", criteria: [], repoPath: nil), version: 2)
        #expect(m.visible?.title == "t" && !m.isPending)
    }

    @Test func theEchoOfAnEditBeforeItsAnswerKeepsTheNextOne() {
        let at = { (title: String, why: String) in TicketText(title: title, description: why, criteria: [], repoPath: nil) }
        var m = Mirror<TicketText>()
        m.heard(at("t", ""), version: 1)
        m.intend("A") { $0.title = "A" }
        m.intend("B") { $0.description = "B" }
        // A's own change by the stream, then its answer: the same version.
        m.heard(at("A", ""), version: 2)
        #expect(m.visible == at("A", "B") && m.isPending)
        m.answered("A", with: at("A", ""), version: 2)
        #expect(m.visible == at("A", "B") && m.isPending)
        m.answered("B", with: at("A", "B"), version: 3)
        #expect(m.visible == at("A", "B") && !m.isPending)
    }

    @Test func anOlderWordChangesNothing() {
        var m = mirror(["new"], version: 5)
        m.intend("b") { $0.append("b") }
        m.heard(["old"], version: 4)
        #expect(m.visible == ["new", "b"])
        m.answered("b", with: ["old"], version: 3)
        #expect(m.visible == ["new"] && m.version == 5 && !m.isPending)
    }

    @Test func aFailureTakesTheIntentBack() {
        var m = mirror()
        m.intend("b") { $0.append("b") }
        m.failed("b")
        #expect(m.visible == ["a"])
    }

    @Test func goneIsGoneForWhatCameBeforeIt() {
        var m = mirror()
        m.intend("b") { $0.append("b") }
        m.gone(version: 3)
        // Its request is refused, as anything on what is gone: nothing is pending meanwhile.
        #expect(m.visible == nil && !m.isPending)
        m.heard(["late"], version: 2)
        #expect(m.visible == nil)
        m.failed("b")
        m.heard(["made again"], version: 4)
        #expect(m.visible == ["made again"])
        m.gone(version: 2)
        #expect(m.visible == ["made again"])
    }
}

/// A 409 `stale_seq` on an edit that carries a person's text: the server's is adopted, and the text stays
/// to be seen and sent again.
@Suite struct MirrorConflictTests {
    private typealias Text = TicketText
    private let theirs = TicketText(title: "theirs", description: "d", criteria: [], repoPath: nil)

    private func mirror() -> Mirror<TicketText> {
        var m = Mirror<TicketText>()
        m.heard(TicketText(title: "t", description: "d", criteria: [], repoPath: nil), version: 1)
        return m
    }

    @Test func theUsersTextIsKeptApartAsConflictedAndTheServersIsShown() {
        var m = mirror()
        m.intend("e1", changes: ["title": "mine"]) { $0.title = "mine" }
        m.conflicted("e1", with: theirs, version: 4)
        #expect(m.visible == theirs && !m.isPending)
        #expect(m.conflicts == [Mirror<TicketText>.Conflict(id: "e1", changes: ["title": "mine"])])
        #expect(m.conflict(on: "title")?.changes["title"] == "mine" && m.conflict(on: "description") == nil)
        // The server moving on drops nothing a person wrote.
        m.heard(theirs, version: 9)
        #expect(m.conflicts.count == 1)
    }

    @Test func sentAgainItIsAnEditOnTheSeqThatWasAdopted() {
        var m = mirror()
        m.intend("e1", changes: ["title": "mine"]) { $0.title = "mine" }
        m.conflicted("e1", with: theirs, version: 4)
        #expect(m.resend("e1") == 4)
        #expect(m.visible?.title == "mine" && m.isPending && m.conflicts.isEmpty)
        m.answered("e1", with: TicketText(title: "mine", description: "d", criteria: [], repoPath: nil), version: 5)
        #expect(m.visible?.title == "mine" && !m.isPending && m.conflicts.isEmpty)
        #expect(m.resend("e1") == nil)
    }

    @Test func sentAgainAndFailedItWaitsAgain() {
        var m = mirror()
        m.intend("e1", changes: ["title": "mine"]) { $0.title = "mine" }
        m.conflicted("e1", with: theirs, version: 4)
        _ = m.resend("e1")
        m.failed("e1")
        #expect(m.visible == theirs && m.conflict(on: "title")?.changes["title"] == "mine")
        m.intend(m.conflicts[0].resending)
        #expect(m.visible?.title == "mine")
        m.conflicted("e1", with: theirs, version: 5)
        #expect(m.conflicts.count == 1 && m.resend("e1") == 5)
    }

    @Test func onlyThePersonLetsItGo() {
        var m = mirror()
        m.intend("e1", changes: ["title": "mine"]) { $0.title = "mine" }
        m.conflicted("e1", with: theirs, version: 4)
        m.adopt(theirs, version: 2)
        m.failed("e1")
        #expect(m.conflicts.count == 1)
        m.dismiss("e1")
        #expect(m.conflicts.isEmpty)
    }

    @Test func aConflictOfAnEditWithNoTextLeavesNothingBehind() {
        var m = mirror()
        m.intend("move") { $0.title = "moved" }
        m.conflicted("move", with: theirs, version: 4)
        #expect(m.conflicts.isEmpty && m.visible == theirs)
    }

    /// The same field edited again and taken: the older text is no longer waiting.
    @Test func anEditThatWasTakenEndsAnOlderConflictOnItsFields() {
        var m = mirror()
        m.intend("e1", changes: ["title": "mine", "description": "mine too"]) { $0.title = "mine" }
        m.conflicted("e1", with: theirs, version: 4)
        m.intend("e2", changes: ["title": "final"]) { $0.title = "final" }
        #expect(m.conflicts.count == 1)
        m.answered("e2", with: theirs, version: 5)
        #expect(m.conflicts == [Mirror<TicketText>.Conflict(id: "e1", changes: ["description": "mine too"])])
    }

    @Test func goneDropsTheIntentsAndKeepsTheirText() {
        var m = mirror()
        m.intend("e1", changes: ["title": "mine"]) { $0.title = "mine" }
        m.intend("move") { $0.title = "moved" }
        m.gone(version: 3)
        #expect(m.visible == nil && !m.isPending)
        #expect(m.conflicts.map(\.id) == ["e1"])
        // Made again, it doesn't come back with edits of what is gone; and with nothing to stand on none is sent again.
        #expect(m.resend("e1") == nil)
        m.heard(theirs, version: 4)
        #expect(m.visible == theirs && !m.isPending)
        // Its own answer, taken after all: nothing waits.
        m.answered("e1", with: theirs, version: 5)
        #expect(m.conflicts.isEmpty)
    }

    /// A list read is the server's word, whatever its number: another instance's begin again.
    @Test func adoptTakesTheListsValueAndNumberUnderWhatIsPending() {
        var m = mirror()
        m.heard(theirs, version: 900)
        m.intend("e1", changes: ["description": "mine"]) { $0.description = "mine" }
        m.adopt(TicketText(title: "read", description: "d", criteria: [], repoPath: nil), version: 12)
        #expect(m.version == 12 && m.visible?.title == "read" && m.visible?.description == "mine")
        m.heard(theirs, version: 13)
        #expect(m.server == theirs)
    }
}

/// One call shows an edit, sends it and always ends it.
@MainActor
@Suite struct MirrorSendTests {
    private final class Holder {
        var one = Mirror<TicketText>()
        var book = MirrorBook<TicketText>()
    }
    private struct Boom: Error {}
    private let text = { (title: String) in TicketText(title: title, description: "", criteria: [], repoPath: nil) }
    private let edit = Mirror<TicketText>.Edit(id: "e1", changes: ["title": "mine"]) { $0.title = "mine" }

    private func holder() -> Holder {
        let h = Holder()
        h.one.heard(text("t"), version: 1)
        return h
    }

    @Test func itIsShownWhileItIsOutAndTheAnswerStands() async throws {
        let h = holder(), text = text
        var seen: String?
        try await Mirror.send(edit, on: h, \.one) {
            seen = h.one.visible?.title
            return .init(text("as the machine took it"), version: 2)
        }
        #expect(seen == "mine" && h.one.visible?.title == "as the machine took it" && !h.one.isPending && h.one.version == 2)
    }

    @Test func aFailureTakesItBackAndIsThrown() async {
        let h = holder()
        await #expect(throws: Boom.self) { try await Mirror.send(edit, on: h, \.one) { throw Boom() } }
        #expect(h.one.visible?.title == "t" && !h.one.isPending && h.one.conflicts.isEmpty)
    }

    @Test func aCancelledOneLeavesNothingPending() async {
        let h = holder()
        let task = Task { try await Mirror.send(edit, on: h, \.one) { try await Task.sleep(for: .seconds(60)); return nil } }
        while !h.one.isPending { await Task.yield() }
        task.cancel()
        _ = await task.result
        #expect(!h.one.isPending && h.one.visible?.title == "t")
    }

    @Test func aStaleSeqAdoptsWhatTheAnswerCarriesAndKeepsTheText() async throws {
        let h = holder()
        struct Wire: Decodable, Sendable { let title: String; let seq: Int }
        let stale = MachineError.api(status: 409, code: "stale_seq", message: "title changed", current: ["title": "theirs", "seq": 8])
        await #expect(throws: stale) {
            try await Mirror.send(edit, on: h, \.one, current: { (w: Wire) in .init(TicketText(title: w.title, description: "", criteria: [], repoPath: nil), version: w.seq) }) { throw stale }
        }
        #expect(h.one.visible?.title == "theirs" && h.one.version == 8 && !h.one.isPending)
        #expect(h.one.conflict(on: "title")?.changes["title"] == "mine")
    }

    /// With no item in it, the text is still kept: only what the server has is as it was.
    @Test func aStaleSeqWithNothingToAdoptKeepsTheTextToo() async {
        let h = holder()
        let stale = MachineError.api(status: 409, code: "stale_seq", message: "m")
        await #expect(throws: stale) { try await Mirror.send(edit, on: h, \.one) { throw stale } }
        #expect(h.one.visible?.title == "t" && h.one.conflicts.count == 1)
        // Any other refusal takes it back, the caller having its words.
        let refused = MachineError.api(status: 409, code: "invalid_transition", message: "m")
        await #expect(throws: refused) { try await Mirror.send(.init(id: "e2", changes: ["title": "x"]) { $0.title = "x" }, on: h, \.one) { throw refused } }
        #expect(h.one.conflicts.map(\.id) == ["e1"])
    }

    @Test func itWorksOnOneOfABook() async throws {
        let h = holder(), text = text
        h.book.heard("a", text("t"), version: 1)
        try await Mirror.send(edit, on: h, \.book["a"]) { .init(text("done"), version: 2) }
        #expect(h.book["a"].visible?.title == "done" && h.book.visible.count == 1)
        // One that isn't held shows nothing, and leaves nothing behind.
        await #expect(throws: Boom.self) { try await Mirror.send(edit, on: h, \.book["ghost"]) { throw Boom() } }
        #expect(h.book.ids == ["a"])
    }
}

/// Many values by id, as a list read and the stream say them.
@Suite struct MirrorBookTests {
    @Test func theStreamSaysOneAtATimeAndTheNewestWins() {
        var b = MirrorBook<String>()
        b.heard("a", "one", version: 3)
        b.heard("a", "old", version: 2)
        b.heard("b", "two", version: 4)
        #expect(b.visible == ["a": "one", "b": "two"])
        b.gone("a", version: 5)
        b.heard("a", "late", version: 4)
        #expect(b.visible == ["b": "two"] && b.ids == ["b"])
        b.heard("a", "made again", version: 6)
        #expect(b.visible["a"] == "made again")
    }

    @Test func aListReadReplacesTheWholeAndItsNumbersCount() {
        var b = MirrorBook<String>()
        b.heard("a", "one", version: 900)
        b.heard("b", "two", version: 901)
        let asked = b.mark
        b.adopt([("a", "read", 3)], askedAt: asked)
        #expect(b.visible == ["a": "read"])
        b.heard("a", "newer", version: 4)
        #expect(b.visible == ["a": "newer"])
    }

    /// What the stream said after the list was asked for is newer than the list.
    @Test func whatChangedSinceTheListWasAskedStays() {
        var b = MirrorBook<String>()
        b.heard("a", "one", version: 1)
        b.heard("gone", "x", version: 1)
        let asked = b.mark
        b.heard("new", "just made", version: 8)
        b.heard("a", "just changed", version: 9)
        b.gone("gone", version: 10)
        b.adopt([("a", "stale", 1), ("gone", "stale", 1)], askedAt: asked)
        #expect(b.visible == ["a": "just changed", "new": "just made"])
    }

    @Test func aPendingEditAndAPersonsTextOutliveTheListThatDropsTheirValue() {
        var b = MirrorBook<String>()
        b.heard("a", "one", version: 1)
        b["a"].intend("e", changes: ["text": "mine"]) { $0 = "mine" }
        b.heard("c", "three", version: 1)
        b["c"].intend("e2", changes: ["text": "mine"]) { $0 = "mine" }
        b["c"].conflicted("e2", with: "theirs", version: 2)
        b.adopt([("a", "read", 2)], askedAt: b.mark)
        #expect(b.visible == ["a": "mine"])
        // Gone, "c" shows nothing, and what the person wrote there is still to be had.
        #expect(b.ids == ["a"] && b.conflicts.map(\.id) == ["c"])
        b["c"].dismiss("e2")
        #expect(b.conflicts.isEmpty)
    }

    @Test func forgetForgetsAll() {
        var b = MirrorBook<String>()
        b.heard("a", "one", version: 1)
        b.forget()
        #expect(b.visible.isEmpty && b.ids.isEmpty && b.isEmpty)
        b.heard("a", "one", version: 1)
        #expect(b.ids == ["a"])
    }
}

@Suite struct WireValueTests {
    @Test func everyShapeComesBackAsItWas() throws {
        let text = #"{"a":[1,2.5,"x",true,null],"b":{"c":-3}}"#
        let value = try JSONDecoder().decode(WireValue.self, from: Data(text.utf8))
        #expect(value == .object(["a": .array([.int(1), .double(2.5), .string("x"), .bool(true), .null]), "b": .object(["c": .int(-3)])]))
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        #expect(String(decoding: try encoder.encode(value), as: UTF8.self) == text)
    }
}

@Suite struct WireNumberTests {
    private func back(_ text: String) throws -> String {
        String(decoding: try JSONEncoder().encode(JSONDecoder().decode(WireValue.self, from: Data(text.utf8))), as: UTF8.self)
    }

    @Test(arguments: ["18446744073709551615", "-18446744073709551615", "9223372036854775807", "123456789012345678901234567890", "2.5"])
    func aNumberComesBackAsItWas(_ text: String) throws {
        #expect(try back("[\(text)]") == "[\(text)]")
    }

    @Test func aWholeDoubleIsTheSameNumberAsItsInteger() throws {
        #expect(WireValue.double(25.0) == .int(25) && WireValue.double(25.5) != .int(25))
        #expect(WireValue.object(["m": .double(25.0)]) == .object(["m": .int(25)]))
        // Past 2^53 a double is not every integer near it.
        #expect(WireValue.double(9_007_199_254_740_992) != .int(9_007_199_254_740_993))
        #expect(try JSONDecoder().decode(WireValue.self, from: Data("25.0".utf8)) == .double(25.0))
    }
}

@Suite struct TicketPatchTests {
    private let before = TicketText(title: "Fix it", description: "why", criteria: ["one"], repoPath: "/r")

    @Test func onlyWhatChangedIsSent() throws {
        var after = before
        after.title = "Fix the lock"
        after.repoPath = nil
        let patch = TicketPatch(from: before, to: after, base: 7)
        #expect(patch.changes == [.title: .string("Fix the lock"), .repoPath: .null])
        #expect(String(decoding: try patch.body(), as: UTF8.self) == #"{"repoPath":null,"title":"Fix the lock"}"#)
        #expect(patch.base == 7 && !patch.isEmpty)
        #expect(TicketPatch(from: before, to: before, base: 7).isEmpty)
    }

    @Test func aFieldTheMachineOwnsIsRefusedByName() {
        #expect(throws: TicketPatch.Refused(machineOwned: ["seq", "state"], unknown: [])) {
            try TicketPatch(fields: ["title": .string("x"), "state": .string("closed"), "seq": .int(4)])
        }
        // A field this build doesn't know may be anyone's: never sent either.
        #expect(throws: TicketPatch.Refused(machineOwned: [], unknown: ["shiny"])) { try TicketPatch(fields: ["shiny": .null]) }
        #expect(TicketPatch.Owner(of: "title") == .person && TicketPatch.Owner(of: "waitingOnYou") == .machine && TicketPatch.Owner(of: "shiny") == .unknown)
        // Set once, when the task is made: the machine refuses another one.
        #expect(TicketPatch.Owner(of: "source") == .machine)
    }

    @Test func aFieldOfTheWrongShapeIsRefused() {
        #expect(throws: TicketPatch.Refused(wrongShape: ["criteria", "title"])) {
            try TicketPatch(fields: ["title": .null, "criteria": .array([.int(1)]), "description": .string(""), "repoPath": .null])
        }
    }

    @Test func thePersonsFieldsGoThrough() throws {
        let patch = try TicketPatch(fields: ["title": .string("x"), "criteria": .array([.string("a")])], base: 3)
        #expect(patch.changes == [.title: .string("x"), .criteria: .array([.string("a")])])
        for name in TicketPatch.Field.allCases.map(\.rawValue) { #expect(TicketPatch.Owner(of: name) == .person) }
    }

    @Test func itShowsOnTheTicketTheWayTheMachineWouldTakeIt() {
        var after = before
        after.criteria = ["one", "two"]
        after.repoPath = nil
        let patch = TicketPatch(from: before, to: after, base: nil)
        var other = TicketText(title: "Renamed meanwhile", description: "", criteria: [], repoPath: "/r")
        patch.apply(to: &other)
        #expect(other == TicketText(title: "Renamed meanwhile", description: "", criteria: ["one", "two"], repoPath: nil))
    }
}
