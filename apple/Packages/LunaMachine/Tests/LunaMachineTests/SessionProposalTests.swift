import Foundation
import Testing
@testable import LunaMachine

/// What a session proposes: read and refused in words, shown as it would be sent, sent once.
struct SessionProposalTests {
    /// One fixed calendar, so a host's calendar or zone cannot move the day a due date reads as.
    private static let utc: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()
    private let names = ProposalNames(projects: [.init(id: "p1", name: "Luna", prefix: "LUNA", repo: "github.com/acme/app"), .init(id: "p2", name: "Bia", prefix: "BIA", repo: nil)],
                                      labels: ["agents": "l1"], own: "p1")

    private func read(_ json: String, _ names: ProposalNames? = nil) -> Result<[ProposalContent.Ticket], ProposalRefusal> {
        ProposalReader.tickets(try! JSONDecoder().decode(WireValue.self, from: Data(json.utf8)), names: names ?? self.names)
    }
    private func refusal(_ json: String) -> String? { if case .failure(let r) = read(json) { r.words } else { nil } }

    @Test func aTicketIsReadWithItsProjectLabelsAndWhatItDependsOn() throws {
        let rows = try read(#"{"tickets":[{"ref":"a","title":"Resume  sessions","criteria":["The row comes back"],"labels":["Agents"],"priority":"high","estimateMinutes":45,"due":"2026-12-24"},{"title":"Then this","project":"bia","dependsOn":["a"],"start":true}]}"#).get()
        #expect(rows.map(\.title) == ["Resume sessions", "Then this"])
        #expect(rows[0].project == "p1" && rows[0].repo == "github.com/acme/app" && rows[0].labels == ["l1"] && rows[0].labelNames == ["agents"])
        #expect(rows[1].project == "p2" && rows[1].dependsOn == [rows[0].key] && rows[1].start && !rows[0].start)
        #expect(rows[0].key != rows[1].key && rows[0].ticket != rows[1].ticket && rows[0].key.hasPrefix("proposal:"))
    }

    @Test func whatCannotBeShownIsRefusedInWords() {
        #expect(refusal(#"{}"#)?.contains("tickets") == true)
        #expect(refusal(#"{"tickets":[{"title":" "}]}"#) == "Ticket 1 needs a title.")
        #expect(refusal(#"{"tickets":[{"title":"a","project":"nope"}]}"#)?.contains("Bia, Luna") == true)
        #expect(refusal(#"{"tickets":[{"title":"a","labels":["x"]}]}"#)?.contains("agents") == true)
        #expect(refusal(#"{"tickets":[{"title":"a","priority":"p0"}]}"#) != nil)
        #expect(refusal(#"{"tickets":[{"title":"a","due":"tomorrow"}]}"#) != nil)
        #expect(refusal(#"{"tickets":[{"title":"a","dependsOn":["2"]}]}"#)?.contains("no other ticket") == true)
        #expect(refusal(#"{"tickets":[{"ref":"a","title":"a","dependsOn":["b"]},{"ref":"b","title":"b","dependsOn":["a"]}]}"#)?.contains("circle") == true)
        let many = (0...ProposalReader.ticketsAtMost).map { #"{"title":"t\#($0)"}"# }.joined(separator: ",")
        #expect(refusal("{\"tickets\":[\(many)]}")?.contains("20 tickets at most") == true)
    }

    /// A due day is a day: the one shown is the one sent.
    @Test func aDueDayIsADay() throws {
        for bad in ["2026-99-99", "2026-02-30", "2026-00-10", "0000-01-01", "٢٠٢٦-١٢-٣١", "2026-1-1", "２０２６-12-31", "1969-12-31", "3026-01-01"] {
            #expect(refusal(#"{"tickets":[{"title":"a","due":"\#(bad)"}]}"#)?.contains("due is a day") == true, "\(bad)")
        }
        let rows = try read(#"{"tickets":[{"title":"a","due":"2028-02-29"}]}"#).get()
        let sent = try #require(MachineDate.read(ProposalContent.batch(rows, calendar: Self.utc).tickets[0].draft.dueAt))
        #expect(Self.utc.dateComponents([.year, .month, .day], from: sent) == DateComponents(year: 2028, month: 2, day: 29))
    }

    /// Text is never cut, and nothing hidden is in it: what is drawn is what goes.
    @Test func longTextIsRefusedAndHiddenTextIsNotSent() throws {
        #expect(throws: ProposalRefusal.self) { try ProposalReader.text(.string(String(repeating: "a", count: ProposalReader.textLimit + 1)), "The text") }
        #expect(try ProposalReader.text("Safe\u{202E}evil\u{200E} text", "The text") == "Safeevil text")
        #expect(try ProposalReader.text("  ", "The text") == nil)
        #expect(throws: ProposalRefusal.self) { try ProposalReader.needed(nil, "The text") }
    }

    @Test func aBatchIsTheSessionsAndItsKeysAreItsRefs() throws {
        let rows = try read(#"{"tickets":[{"ref":"a","title":"A","due":"2026-12-24"},{"title":"B","dependsOn":["a"],"start":true}]}"#).get()
        let batch = ProposalContent.batch(rows, calendar: Self.utc)
        #expect(batch.tickets.map(\.ref) == rows.map(\.key) && batch.tickets.map(\.idempotencyKey) == rows.map(\.key))
        #expect(batch.tickets[0].draft.source == .luna(.session), "the clocks never answer it")
        #expect(batch.tickets[0].draft.start == nil && batch.tickets[1].draft.start == true && batch.tickets[1].dependsOnRefs == [rows[0].key])
        #expect(MachineDate.read(batch.tickets[0].draft.dueAt).map { Self.utc.component(.day, from: $0) } == 24)
    }

    // MARK: The book

    private let session = UUID()
    private func content(_ n: Int = 2, depends: Bool = false) -> ProposalContent {
        let rows = (1...n).map { #"{"ref":"\#($0)","title":"T\#($0)"\#(depends && $0 > 1 ? #","dependsOn":["1"]"# : "")}"# }.joined(separator: ",")
        return ProposalContent(.tickets(try! read("{\"tickets\":[\(rows)]}").get()), destination: "The Luna machine")
    }
    private func propose(_ book: inout ProposalBook, _ content: ProposalContent, replacing: UUID? = nil) throws -> ProposalBook.Card {
        try book.propose(content, session: session, who: "Claude", replacing: replacing, at: Date(timeIntervalSince1970: 0)).get().card
    }
    private func words(_ r: Result<[String], ProposalRefusal>) -> String? { if case .failure(let f) = r { f.words } else { nil } }

    @Test func threeAreOpenAtMostAndAnEndedOneMakesRoom() throws {
        var book = ProposalBook()
        for _ in 1...3 { _ = try propose(&book, content()) }
        #expect(throws: ProposalRefusal.self) { try propose(&book, content()) }
        let other = try book.propose(content(), session: UUID(), who: "x", at: Date()).get()
        #expect(other.card.isOpen, "another session's are its own")
        book.refuse(book.cards(of: session)[0].id)
        _ = try propose(&book, content())
    }

    @Test func aRevisedOneTakesTheOldOnesPlace() throws {
        var book = ProposalBook()
        let first = try propose(&book, content())
        let out = try book.propose(content(3), session: session, who: "x", replacing: first.id, at: Date()).get()
        #expect(out.revised && book.cards.map(\.id) == [first.id] && out.card.revision == 1 && out.card.content.keys.count == 3 && out.card.pending.count == 3)
        #expect(throws: ProposalRefusal.self) { try propose(&book, content(), replacing: UUID()) }
        let another = UUID()
        if case .success = book.propose(content(), session: another, who: "x", replacing: out.card.id, at: Date()) { Issue.record("another session's proposal is not its to replace") }
        // One thing to say there: a newer comment on the same issue is the one that shows.
        let reply = ProposalContent(.githubComment(repo: "acme/app", number: 1, body: "Yes"), destination: "#a")
        let r1 = try propose(&book, reply)
        let r2 = try book.propose(ProposalContent(.githubComment(repo: "acme/app", number: 1, body: "No"), destination: "#a"), session: session, who: "x", at: Date()).get()
        #expect(r2.revised && r2.card.id == r1.id && r2.card.revision == 1 && book.cards.last?.id == r1.id, "in its place")
    }

    /// One the user accepted is theirs until they put it away: what may have gone is never asked again under a new key.
    @Test func oneThatWasAcceptedIsNeverReplaced() throws {
        let reply = ProposalContent(.githubComment(repo: "acme/app", number: 1, body: "Yes"), destination: "#a")
        func landed(_ state: ProposalBook.RowState?) throws -> (ProposalBook, ProposalBook.Card) {
            var book = ProposalBook()
            let card = try propose(&book, reply)
            _ = try book.accept(card.id, shown: reply, rows: [ProposalContent.only]).get()
            if let state { book.landed(card.id, [ProposalContent.only: state]) }
            return (book, card)
        }
        for state in [nil, .failed("It may have gone", retry: false), .failed("The machine hasn't answered yet.", retry: true)] as [ProposalBook.RowState?] {
            var (book, card) = try landed(state)
            #expect(throws: ProposalRefusal.self) { try propose(&book, reply) }
            #expect(throws: ProposalRefusal.self) { try propose(&book, reply, replacing: card.id) }
            #expect(book.cards.map(\.id) == [card.id] && book.card(card.id)?.failures == (state == nil ? [] : book.card(card.id)?.failures), "its warning stays")
            // Put away by the user, another is another, and says so.
            guard state != nil else { continue }
            book.refuse(card.id)
            #expect(try propose(&book, reply).id != card.id)
        }
        // One that went well isn't in the way of the next.
        var (book, card) = try landed(.done("replied"))
        #expect(try propose(&book, reply).id != card.id && book.cards.count == 2)
        // The same tickets again, while some of them may have been made.
        var tickets = ProposalBook()
        let first = try propose(&tickets, content())
        _ = try tickets.accept(first.id, shown: first.content, rows: Set(first.content.keys)).get()
        tickets.landed(first.id, Dictionary(uniqueKeysWithValues: first.content.keys.map { ($0, .failed("No answer", retry: true)) }))
        #expect(throws: ProposalRefusal.self) { try propose(&tickets, content()) }
    }

    /// One place however it is spelt; and an unsettled batch is said on any other in its project.
    @Test func aPlaceIsOneHoweverItIsSpelt() throws {
        func settle(_ first: ProposalContent, _ state: ProposalBook.RowState = .failed("secret words of it", retry: true)) throws -> ProposalBook {
            var book = ProposalBook()
            let card = try propose(&book, first)
            _ = try book.accept(card.id, shown: first, rows: Set(first.keys)).get()
            book.landed(card.id, Dictionary(uniqueKeysWithValues: first.keys.map { ($0, state) }))
            return book
        }
        let pairs: [(ProposalContent.Act, ProposalContent.Act)] = [
            (.jiraComment(JiraRef(site: "acme.atlassian.net", key: "PLAT-1"), body: "x"), .jiraComment(JiraRef(site: "ACME.atlassian.net ", key: "plat-1"), body: "y")),
            (.githubComment(repo: "acme/app", number: 1, body: "x"), .githubComment(repo: "Acme/App", number: 1, body: "y")),
            (.githubReply(repo: "acme/app", number: 1, thread: "t", body: "x"), .githubReply(repo: "ACME/app", number: 1, thread: "t", body: "y")),
            (.githubPull(GitHubOpenPR(repo: "github.com/acme/app", branch: "b", title: "x")), .githubPull(GitHubOpenPR(repo: "github.com/Acme/app", branch: "b", title: "y"))),
            (.jiraIssue(MachineJiraNewIssue(site: "a.net", project: "P", issueType: "Task", summary: "Pay it", description: "")), .jiraIssue(MachineJiraNewIssue(site: "A.net", project: "p", issueType: "Bug", summary: " pay IT ", description: "z"))),
            (.jiraIssue(MachineJiraNewIssue(site: "a.net", project: "P", issueType: "Task", summary: "Pay it: the queue's slow", description: "")), .jiraIssue(MachineJiraNewIssue(site: "a.net", project: "P", issueType: "Task", summary: "Pay it - the queue’s slow!", description: ""))),
        ]
        for (one, other) in pairs {
            var book = try settle(ProposalContent(one, destination: "x"))
            #expect(throws: ProposalRefusal.self, "\(other)") { try propose(&book, ProposalContent(other, destination: "x")) }
            // Another session hears that it waits on the user, and none of the first one's words.
            if case .failure(let refusal) = book.propose(ProposalContent(other, destination: "x"), session: UUID(), who: "x", at: Date()) { #expect(!refusal.words.contains("secret words"), "\(refusal.words)") } else { Issue.record("shown") }
        }
        // Tickets: the same title spelt otherwise is the same; another in the project goes, and says what isn't settled.
        var book = try settle(ProposalContent(.tickets(try read(#"{"tickets":[{"title":"Résumé the row"}]}"#).get()), destination: "x"))
        #expect(throws: ProposalRefusal.self) { try propose(&book, ProposalContent(.tickets(try read(#"{"tickets":[{"title":"RESUME the  row "}]}"#).get()), destination: "x")) }
        let next = try propose(&book, ProposalContent(.tickets(try read(#"{"tickets":[{"title":"Another"}]}"#).get()), destination: "x"))
        #expect(next.warning?.contains("Luna") == true && next.warning?.contains("isn't settled") == true)
        let elsewhere = try book.propose(ProposalContent(.tickets(try read(#"{"tickets":[{"title":"Another","project":"Bia"}]}"#).get()), destination: "x"), session: UUID(), who: "x", at: Date()).get().card
        #expect(elsewhere.warning == nil)
    }

    @Test func aClickSendsOnceAndOnlyWhatWasShown() throws {
        var book = ProposalBook()
        let card = try propose(&book, content())
        #expect(words(book.accept(card.id, shown: content(), rows: Set(card.content.keys)))?.contains("changed") == true, "another snapshot sends nothing")
        #expect(words(book.accept(card.id, shown: card.content, rows: ["nope"])) == "Nothing is ticked.")
        #expect(try book.accept(card.id, shown: card.content, rows: Set(card.content.keys)).get() == card.content.keys)
        #expect(words(book.accept(card.id, shown: card.content, rows: Set(card.content.keys))) == "Already answered.", "a double click runs once")
        #expect(book.refuse(card.id) == nil, "nor is it refused under way")
        #expect(throws: ProposalRefusal.self) { try propose(&book, content(), replacing: card.id) }
        #expect(words(book.accept(UUID(), shown: card.content, rows: [])) == "That proposal is gone.")
    }

    @Test func aPartThatFailedStaysWithRetryUnderItsOwnKey() throws {
        var book = ProposalBook()
        let card = try propose(&book, content(3))
        let keys = card.content.keys
        _ = try book.accept(card.id, shown: card.content, rows: Set(keys.prefix(2))).get()
        book.landed(card.id, [keys[0]: .done("LUNA-61"), keys[1]: .failed("no checkout", retry: true)])
        let after = try #require(book.card(card.id))
        #expect(after.phase == .partly && after.isOpen && after.pending == [keys[1]] && after.made == ["LUNA-61"] && after.row(keys[2]) == .left)
        #expect(ProposalBook.answer(after).contains("LUNA-61") && ProposalBook.answer(after).contains("no checkout"))
        #expect(throws: ProposalRefusal.self) { try propose(&book, content(), replacing: card.id) }
        #expect(try book.accept(card.id, shown: card.content, rows: Set(keys)).get() == [keys[1]], "what is done is not sent again")
        book.landed(card.id, [keys[1]: .done("LUNA-62")])
        #expect(book.card(card.id)?.phase == .done && book.card(card.id)?.made == ["LUNA-61", "LUNA-62"])
    }

    @Test func aRowNoAnswerCameForIsNotDone() throws {
        var book = ProposalBook()
        let card = try propose(&book, content(2))
        _ = book.accept(card.id, shown: card.content, rows: Set(card.content.keys))
        book.landed(card.id, [card.content.keys[0]: .done("LUNA-1")])
        #expect(book.card(card.id)?.pending == [card.content.keys[1]])
        book.landed(card.id, [card.content.keys[1]: .done("LUNA-2")])
        #expect(book.card(card.id)?.phase == .partly, "an answer nobody asked for changes nothing")
        book.refuse(card.id)
        #expect(book.card(card.id)?.phase == .done, "Not now leaves what is made made")
    }

    @Test func aRowGoesWithWhatItDependsOn() throws {
        var book = ProposalBook()
        let card = try propose(&book, content(2, depends: true))
        let keys = card.content.keys
        #expect(words(book.accept(card.id, shown: card.content, rows: [keys[1]]))?.contains("tick both") == true)
        #expect(book.card(card.id)?.isOpen == true)
        #expect(try book.accept(card.id, shown: card.content, rows: [keys[0]]).get() == [keys[0]])
    }

    @Test func cardsDieWithTheirSession() throws {
        var book = ProposalBook()
        let card = try propose(&book, content())
        #expect(book.closed(UUID()).isEmpty && book.closed(session) == [card.id] && book.cards.isEmpty)
    }

    /// No case of a proposal, and no word of it, is a gate's decision, a merge, a close, an archive, a delete or an abort.
    @Test func noProposalIsAGateOrAnEnd() throws {
        let source = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Sources/LunaMachine/SessionProposal.swift"), encoding: .utf8)
        let act = try #require(source.range(of: "public enum Act")), end = try #require(source.range(of: "public struct Ticket"))
        let cases = source[act.lowerBound..<end.lowerBound].lowercased()
        for word in ["decision", "decide", "merge", "close", "archive", "delete", "abort", "move", "review", "approve"] { #expect(!cases.contains(word), "\(word)") }
    }
}
