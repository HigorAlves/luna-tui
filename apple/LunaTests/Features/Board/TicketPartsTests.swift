import Foundation
import LunaMachine
import Testing
@testable import Luna

/// A ticket split into parts (one per repository), as its page lists them.
@Suite struct TicketPartsTests {
    static let parent = "0f8c1d1e-0000-4000-8000-0000000000p0"
    static let backend = "0f8c1d1e-0000-4000-8000-0000000000b1"
    static let app = "0f8c1d1e-0000-4000-8000-0000000000a1"

    static func part(_ id: String, _ title: String, n: Int, repo: String, dependsOn: [String] = [], state: String = "implementing", column: String = "Build") -> MachineTicket {
        TicketJSON.ticket(["id": .string(id), "title": .string(title), "repo": .string(repo), "state": .string(state), "column": .string(column),
                           "dependsOn": .array(dependsOn.map(WireValue.string)), "splitFrom": .string(parent), "splitPart": ["n": .int(n), "of": 2]])
    }

    static func parentTicket(_ children: [String]) -> MachineTicket {
        TicketJSON.ticket(["id": .string(parent), "state": "archived", "column": "Done", "archiveReason": "split", "splitInto": .array(children.map(WireValue.string))])
    }

    @Test func listsEachPartByItsNumberWithItsRepositoryAndWhatItWaitsFor() {
        // The app part is listed first by the machine, but it is part 2.
        let tickets = [
            Self.app: Self.part(Self.app, "Show the screen", n: 2, repo: "github.com/orchid/app", dependsOn: [Self.backend], state: "draft", column: "Intake"),
            Self.backend: Self.part(Self.backend, "Add the endpoint", n: 1, repo: "github.com/orchid/backend"),
        ]
        let rows = TicketParts.rows(Self.parentTicket([Self.app, Self.backend]), tickets: tickets, prs: [:])
        #expect(rows.map(\.n) == [1, 2])
        #expect(rows.map(\.repo) == ["backend", "app"])
        #expect(rows.map(\.title) == ["Add the endpoint", "Show the screen"])
        #expect(rows.map(\.state) == ["Build", "Intake"])
        #expect(rows[0].waitsFor.isEmpty)
        #expect(rows[1].waitsFor == [1])
        #expect(rows.allSatisfy { $0.known })
    }

    @Test func givesAPartItsPullRequestOnlyWhenOneWasRead() {
        let tickets = [Self.backend: Self.part(Self.backend, "Add the endpoint", n: 1, repo: "github.com/orchid/backend")]
        let pr = TicketPart.PR(number: 12, url: URL(string: "https://github.com/orchid/backend/pull/12")!)
        let read = TicketParts.rows(Self.parentTicket([Self.backend]), tickets: tickets, prs: [Self.backend: pr])
        #expect(read.first?.pr == pr)
        let none = TicketParts.rows(Self.parentTicket([Self.backend]), tickets: tickets, prs: [:])
        #expect(none.first?.pr == nil)
        #expect(none.first?.prLine == "No PR yet")
        #expect(read.first?.prLine == "#12")
    }

    @Test func keepsAPartThisMacDoesNotHoldAsUnknown() {
        let rows = TicketParts.rows(Self.parentTicket([Self.backend]), tickets: [:], prs: [:])
        #expect(rows.count == 1)
        #expect(rows[0].known == false)
        #expect(rows[0].n == 1)
        #expect(rows[0].repo == nil)
    }

    @Test func hasNoPartsWithoutChildren() {
        #expect(TicketParts.rows(TicketJSON.ticket(), tickets: [:], prs: [:]).isEmpty)
    }

    @Test func namesARepositoryByItsLastPart() {
        #expect(TicketParts.repoName("github.com/orchid/app") == "app")
        #expect(TicketParts.repoName("orchid/backend") == "backend")
        #expect(TicketParts.repoName(nil) == nil)
        #expect(TicketParts.repoName("") == nil)
    }

    @Test func opensAKnownPartAsItsTicketAndItsPullRequestAsAPage() {
        let tickets = [Self.backend: Self.part(Self.backend, "Add the endpoint", n: 1, repo: "github.com/orchid/backend")]
        let pr = TicketPart.PR(number: 12, url: URL(string: "https://github.com/orchid/backend/pull/12")!)
        let row = TicketParts.rows(Self.parentTicket([Self.backend]), tickets: tickets, prs: [Self.backend: pr])[0]
        #expect(row.reference.ticket == Self.backend)
        #expect(row.prReference?.url == pr.url)
    }

    @Test func readsTheRepositoryOfEachProposedPartAtTheSplitGate() throws {
        let asked: WireValue = ["outcome": "split", "split": ["children": [["title": "Add the endpoint", "est_loc": 120, "repo": "orchid/backend"], ["title": "Show the screen", "est_loc": 200]]]]
        let ticket = TicketJSON.ticket(["state": "awaiting_approval", "column": "Plan", "gate": ["id": "g1", "state": "awaiting_approval", "requested": asked]])
        let page = try #require(PlanPage(ticket, nil))
        #expect(page.children.map(\.repo) == ["orchid/backend", nil])
    }
}
