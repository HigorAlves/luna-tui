import Foundation
import Testing
@testable import LunaMachine

func opsRead<T: Decodable>(_ json: String, as type: T.Type = T.self) throws -> T { try JSONDecoder().decode(T.self, from: Data(json.utf8)) }

@Suite struct OpsTextTests {
    @Test func aStrangersTextIsOneLineWithNothingThatReordersIt() {
        #expect(OpsText.line("a\u{1b}[31mred\n\u{202e}gnp.exe\ttab") == "a[31mred gnp.exe tab")
        #expect(OpsText.line(String(repeating: "x", count: 20), max: 5) == "xxxx…")
        #expect(OpsText.block("a\r\nb\u{7}\u{2066}c\td") == "a\nbc\td")
    }

    @Test func aRepositoryIsNamedWithoutItsFolder() {
        #expect(OpsRepo("github.com/acme/app").label == "acme/app")
        #expect(OpsRepo("acme/app").label == "acme/app")
        #expect(OpsRepo("/Users/me/Developer/shop/").label == "shop")
        #expect(OpsRepo("/Users/me/Developer/shop/").isFolder && !OpsRepo("acme/app").isFolder)
        #expect(OpsRepo("github.com/acme/app").body(folderKey: "repoPath") == ["repo": "github.com/acme/app"])
        #expect(OpsRepo("/x/shop").body(folderKey: "repoPath") == ["repoPath": "/x/shop"])
    }
}

@Suite struct OpsBacklogTests {
    private func items() throws -> [BacklogItem] {
        try opsRead(#"""
        [{"id":"b1","title":"Fix the webhook","text":"it drops\nevents","repo":"/w/shop","size":"M","demand":3,"score":1.04,"stale":true,"addedAt":"2026-11-01T06:00:00Z",
          "sources":[{"kind":"github","repo":"acme/shop","number":12,"url":"https://github.com/acme/shop/issues/12"},{"kind":"jira","key":"PAY-1","url":"javascript:alert(1)"},{"type":"memo"}],
          "dependsOn":["b2"],"schedulable":false,"blockedBy":[{"id":"b2","kind":"item","state":"in the backlog"},{"id":"LUNA-4","kind":"card","state":"Build"}]},
         {"id":"b2","title":"Other","text":"","repo":null,"size":"S","demand":1,"score":0.4,"stale":false,"addedAt":"x","sources":[],"dependsOn":[]},
         {"id":"b3","title":"Third","repo":"/w/shop","size":"L","demand":1,"score":0.2,"stale":false,"addedAt":"x"},
         {"id":7}]
        """#, as: Lossy<BacklogItem>.self).elements
    }

    @Test func itemsReadAndTheOnesThatCantAreLeftOut() throws {
        let all = try items()
        #expect(all.map(\.id) == ["b1", "b2", "b3"])
        #expect(all[0].sources.map(\.label) == ["acme/shop #12", "PAY-1", "memo"])
        #expect(all[0].sources.map(\.link?.absoluteString) == ["https://github.com/acme/shop/issues/12", nil, nil], "only http(s) is a link")
        #expect(all[1].isSchedulable, "a machine that says nothing has nothing it waits for")
        #expect(all[0].waitsFor == "waits for b2 (in the backlog) and LUNA-4 (Build)")
        #expect(all[0].reports == "3 reports" && all[1].reports == "1 report")
    }

    @Test func theyStandByRepositoryInTheMachinesOrderAndAFindNarrowsThem() throws {
        let all = try items()
        #expect(BacklogItem.sections(all).map(\.title) == ["shop", "No repository"])
        #expect(BacklogItem.sections(all).first?.items.map(\.id) == ["b1", "b3"])
        #expect(BacklogItem.sections(all, matching: "pay-1").flatMap(\.items).map(\.id) == ["b1"])
        #expect(BacklogItem.sections(all, matching: "nothing").isEmpty)
    }
}

@Suite struct OpsTicketTests {
    private func ticket() throws -> OpsTicket {
        try opsRead(#"""
        {"key":"acme/shop#4","canonical":{"tool":"github","title":"Refund\nfails","description":"d","reporter":{"id":"u","name":"Ana"},"links":{"blocks":["PAY-2"],"duplicates":[]},"permalink":"https://github.com/acme/shop/issues/4"},
         "status":"assessed","assessments":[{"outcome":"workable","priority":"P1","size":"M","blastRadius":"low","score":0.8,"subScores":{"impact":{"value":3,"confidence":0.9},"effort":{"value":2,"confidence":0.5}},"recommendation":{"action":"schedule_now","reason":"small"}},{"outcome":"needs_info"}],
         "drafts":[{"id":"d0","kind":"assessment","status":"posted","text":"t","hash":"h0"},
                   {"id":"d1","kind":"split","status":"waiting","text":"t","hash":"h1","children":[{"title":"One","goal":"g","acceptance_criteria":["a","b"],"est_loc":120,"depends_on":[]},{"title":"Two","goal":"g2","acceptance_criteria":[],"depends_on":[1]}]},
                   {"id":"d2","kind":"needs_info","status":"edited","text":"Which plan?","hash":"h2"}],
         "cardId":null,"clocks":{"overdue":["acknowledge","stale"]},"splitTarget":"acme/shop","repo":"/w/shop"}
        """#)
    }

    @Test func aTicketReads() throws {
        let t = try ticket()
        #expect(t.title == "Refund fails" && t.repo?.label == "shop" && t.reporter == "Ana" && t.link?.host() == "github.com")
        #expect(t.waiting.map(\.id) == ["d1", "d2"] && t.overdue == ["acknowledge", "stale"] && t.linked == ["PAY-2"])
        #expect(t.scored?.recommendation == "schedule now" && t.scored?.reason == "small" && t.scored?.facts == "P1 · M · low blast radius · 0.80")
        #expect(t.scored?.subScores.map(\.name) == ["effort", "impact"])
        #expect(t.statusLabel == "assessed")
        let bare: OpsTicket = try opsRead(#"{"key":"PAY-1","canonical":{"title":"x"}}"#)
        #expect(bare.waiting.isEmpty && bare.scored == nil && bare.statusLabel == "new")
    }

    /// What a tap would create is all of it, and said before it.
    @Test func aSplitSaysWhatItCreatesAndWhere() throws {
        let t = try ticket()
        #expect(t.effect(of: t.waiting[0]) == "Creates 2 tickets in acme/shop and comments on acme/shop#4")
        #expect(t.effect(of: t.waiting[1]) == "Posts to acme/shop#4")
        #expect(t.waiting[0].children.map(\.line) == ["1. One, about 120 lines", "2. Two, after 1"])
        #expect(t.canEdit(t.waiting[0]) == "a split can't be edited")
        #expect(t.canEdit(t.waiting[1]) == nil)
    }

    @Test func whatWaitsComesFirstInItsTool() throws {
        let t = try ticket()
        let quiet: OpsTicket = try opsRead(#"{"key":"PAY-1","canonical":{"tool":"jira","title":"x"}}"#)
        let sections = OpsTicket.sections([quiet, t])
        #expect(sections.map(\.title) == ["Waiting on you", "Assessed by the Harness"])
        #expect(sections.map { $0.items.map(\.key) } == [["acme/shop#4"], ["PAY-1"]])
        #expect(OpsTicket.sections([quiet, t], matching: "refund").map { $0.items.map(\.key) } == [["acme/shop#4"]])
    }
}

@Suite struct OpsComplianceTests {
    private func draft(_ id: String, _ kind: String, _ period: String?, _ status: String, targets: String = "[]") throws -> ComplianceDraft {
        try opsRead(#"{"id":"\#(id)","kind":"\#(kind)","repo":"acme/api","title":"t","period":\#(period.map { "\"\($0)\"" } ?? "null"),"summary":"s","text":"The body","status":"\#(status)","hash":"h","targets":\#(targets),"history":[{"at":"2026-11-02T08:00:00Z","did":"edited","from":"board"}],"createdAt":"a","updatedAt":"b"}"#)
    }

    @Test func whatWaitsComesFirstInItsKindNewestPeriodFirst() throws {
        let sections = ComplianceDraft.sections(try [
            draft("a", "change_evidence", "2026-08", "ignored"), draft("b", "change_evidence", "2026-09", "posted"),
            draft("c", "change_evidence", "2026-09", "waiting"), draft("d", "change_evidence", "2026-10", "edited"),
            draft("e", "change_evidence", nil, "waiting"), draft("f", "change_evidence", "2026-07", "posting"), draft("g", "access_review", nil, "waiting"),
        ])
        #expect(sections.map(\.title) == ["Access review", "Change evidence"])
        #expect(sections.last?.items.map(\.id) == ["d", "c", "e", "f", "b", "a"])
    }

    /// A kind, a target or a status a later machine adds is shown as it says itself.
    @Test func whatThisBuildDoesntKnowIsStillShown() throws {
        let d = try draft("x:acme/api", "carbon_report", nil, "brewing", targets: #"[{"kind":"fax","channel":"leads"},{"kind":"wiki","repo":"acme/api","path":"Compliance/x.md"},{"kind":"github_release","repo":"acme/api","tag":"v2"}]"#)
        #expect(d.kindLabel == "Carbon report" && !d.isWaiting && !d.isSettled)
        #expect(d.targets.map(\.label) == ["Fax leads", "acme/api wiki › Compliance/x.md", "acme/api release v2"])
        #expect(d.goesTo == "Fax leads, acme/api wiki › Compliance/x.md and acme/api release v2")
        #expect(try draft("y", "questionnaire", nil, "waiting").goesTo == "nowhere the Harness named")
    }

    @Test func onlyAWaitingQuestionnaireHasARepositoryToPick() throws {
        #expect(try draft("q", "questionnaire", nil, "waiting").repoOff == nil)
        #expect(try draft("q", "questionnaire", nil, "posted").repoOff == "nothing waiting on it")
        #expect(try draft("q", "access_review", nil, "waiting").repoOff == "only a questionnaire has a repository to pick")
    }
}

@Suite struct OpsEconomyTests {
    private func full() throws -> Economy {
        try opsRead(#"""
        {"envelopes":{"build":{"samples":12,"envelope":48000},"plan":{"samples":2,"envelope":null}},
         "guard":[{"action":"gate","calls":9,"cause":"same call twice","at":"2026-11-01T10:00:00Z","runId":"r1","pack":"build"},{"action":"stop","calls":30,"failure":"budget","at":"2026-11-02T10:00:00Z","runId":"r2","pack":"plan"}],
         "cost":{"exec":90000,"overhead":10000,"overheadShare":0.1,"overheadUnpriced":3},
         "facts":[{"id":"f1","family":"test","source":"free","state":"dropped","text":"old"},{"id":"f2","family":"test","source":"proposed","state":"candidate","text":"pnpm test runs vitest","confirmations":1},{"id":"f3","family":"var","source":"free","state":"active","text":"CI=1","confirmations":5},{"id":"f4","family":"var","source":"proposed","state":"promoted","text":"kept"}],
         "tools":{"build":{"mask":["web"],"proposal":[{"unit":"agent","unusedRuns":8,"cards":5}]}}}
        """#)
    }

    @Test func rowsAreFactsByStateThenToolsThenTheLoopGuardNewestFirst() throws {
        let rows = try full().rows
        #expect(rows.map(\.section) == [.facts, .facts, .facts, .facts, .tools, .tools, .guardEvents, .guardEvents])
        #expect(rows.prefix(4).map(\.title) == ["CI=1", "pnpm test runs vitest", "kept", "old"])
        #expect(rows[4].id == "mask:build:web" && rows[5].id == "proposal:build:agent" && rows[6].id.hasPrefix("guard:r2"))
        #expect(rows[5].detail == "Unused in 8 runs over 5 cards")
    }

    @Test func whatEachRowTakes() throws {
        let rows = try full().rows
        #expect(rows.map { $0.dropOff == nil } == [true, true, false, false, false, false, false, false])
        #expect(rows.map { $0.approveOff == nil } == [false, false, false, false, false, true, false, false])
        #expect(rows.map { $0.restoreOff == nil } == [false, false, false, false, true, true, false, false])
        #expect(rows[2].dropOff == "only a candidate or active fact" && rows[0].approveOff == "only on a proposed tool")
    }

    @Test func envelopesSayLearningAndTheGuardKeepsTheNewestTwenty() throws {
        let e = try full()
        #expect(e.envelopeRows.map(\.name) == ["build", "plan"] && e.envelopeRows[1].value == "Learning · 2 samples" && e.envelopeRows[0].value == "48K calls")
        #expect(e.cost.overheadLine == "10% overhead · 3 runs had no token count")
        let many = (0..<30).map { #"{"action":"gate","calls":1,"at":"2026-11-\#(String(format: "%02d", $0 + 1))","runId":"r\#($0)","pack":"p"}"# }.joined(separator: ",")
        #expect(try opsRead(#"{"guard":[\#(many)]}"#, as: Economy.self).rows.count == 20)
        #expect(try opsRead("{}", as: Economy.self).rows.isEmpty)
    }
}
