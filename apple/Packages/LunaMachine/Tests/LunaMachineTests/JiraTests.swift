import Foundation
import Testing
@testable import LunaMachine

private func read<T: Decodable>(_ json: String, as type: T.Type = T.self) throws -> T { try JSONDecoder().decode(T.self, from: Data(json.utf8)) }

private final class Sent: MachineTransport, @unchecked Sendable {
    let status: Int, body: String
    private(set) var last: URLRequest?
    init(_ status: Int, _ body: String) { (self.status, self.body) = (status, body) }
    var client: MachineClient { MachineClient(transport: self, tokenPath: "/tmp/t", token: { "t" }) }
    var json: WireValue? { last?.httpBody.flatMap { try? JSONDecoder().decode(WireValue.self, from: $0) } }
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        last = request
        return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
    func lines(for request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<String, Error>) { throw URLError(.badURL) }
}

private let row = #"""
{"id":"acme.atlassian.net/PLAT-412","site":"acme.atlassian.net","key":"PLAT-412","url":"https://acme.atlassian.net/browse/PLAT-412","project":"PLAT",
 "summary":"Notch keeps asking","status":"In review","statusCategory":"indeterminate","issueType":"Bug","priority":"High","dueAt":"2026-12-01","labels":["notch"],
 "updated":"2026-12-01T10:00:00.000+0000","assignee":{"id":"A1","name":"Higor"},"reporter":null,"taskId":"t1",
 "actions":[{"id":"comment","allowed":true,"reason":null,"confirm":null},{"id":"import","allowed":false,"reason":"An open ticket already holds it.","confirm":null}]}
"""#
private let acme = JiraRef(site: "acme.atlassian.net", key: "PLAT-412")

@Suite struct JiraWireTests {
    @Test func aPageReadsItsRowsAndHowEachSiteAnswered() throws {
        let page: MachineJiraPage = try read(#"{"issues":[\#(row),{"oops":1}],"sites":[{"site":"acme.atlassian.net","error":null,"problem":null,"readAt":"x","stale":false},{"site":"home.atlassian.net","error":"refused","problem":{"code":"unauthorized","message":"refused"},"readAt":null,"stale":true}],"cursor":null}"#)
        let first = try #require(page.issues.first)
        #expect(first.ref == acme && first.id == "acme.atlassian.net/PLAT-412" && first.taskId == "t1" && page.unreadable == 1)
        #expect(first.reason("import") == "An open ticket already holds it." && first.reason("comment") == nil && first.reason("dance") == nil)
        #expect(page.sites.map(\.stale) == [false, true] && page.sites[1].error == "refused")
        #expect(throws: DecodingError.self) { try read("{}", as: MachineJiraPage.self) }
    }

    @Test func aNameIsItsSiteAndItsKey() {
        #expect(JiraRef(id: acme.id) == acme)
        #expect(JiraRef(id: "PLAT-412") == nil && JiraRef(id: "/PLAT-412") == nil && JiraRef(id: "a/b/c") == nil)
    }

    @Test func anIssueReadsWhole() throws {
        let issue: MachineJiraIssue = try read(row.dropLast() + #","description":"why","components":[],"comments":[{"id":"1","author":"Marta","authorId":"M","body":"seen","created":"x"},{"author":"no body"}]}"#)
        #expect(issue.row.ref == acme && issue.description == "why" && issue.comments.map(\.body) == ["seen"])
    }

    @Test func theSitesReadEachByItself() throws {
        let s: MachineJiraStatus = try read(#"{"configured":true,"site":"x","tokenExpiresAt":null,"error":null,"sites":[{"site":"acme.atlassian.net","url":"u","credential":"c1","identity":{"accountId":"A1","displayName":"Higor","timeZone":"America/Sao_Paulo"},"tokenExpiresAt":"2026-12-12T00:00:00Z","polledAt":"p","error":null,"problem":null,"backoffUntil":null},{"site":"b","credential":4,"identity":null,"problem":{"code":"dizzy","message":"?"}}]}"#)
        #expect(s.sites.map(\.site) == ["acme.atlassian.net", "b"] && s.sites[0].identity?.timeZone == "America/Sao_Paulo" && s.sites[1].problem?.code == .unknown)
        // The machine of before sites.
        #expect(try read(#"{"configured":false,"site":null,"tokenExpiresAt":null,"error":null}"#, as: MachineJiraStatus.self).sites.isEmpty)
    }

    @Test func aTransitionSaysWhatItAsksAndWhetherLunaCanGiveIt() throws {
        let t: MachineJiraTransition = try read(#"{"id":"31","name":"Done","to":{"name":"Done","category":"done"},"hasScreen":true,"fields":[{"id":"resolution","name":"Resolution","required":true,"hasDefault":false,"type":"resolution","items":null,"custom":null,"allowed":[{"id":"1","name":"Fixed"}]},{"id":"c","name":"Note","required":false,"hasDefault":false,"type":"string","items":null,"custom":null,"allowed":null},{"id":"p","name":"Approver","required":true,"hasDefault":false,"type":"user","items":null,"custom":null,"allowed":null}]}"#)
        #expect(t.asked.map(\.id) == ["resolution", "p"] && t.unfillable?.name == "Approver")
    }

    @Test func eachRouteIsNamedWhole() async throws {
        let list = Sent(200, #"{"issues":[],"sites":[],"cursor":null}"#)
        _ = try await list.client.jiraIssues(.intake)
        #expect(list.last?.url?.absoluteString == "http://127.0.0.1:4318/jira/issues?view=intake")
        _ = try await list.client.jiraIssues(.mine, site: "acme.atlassian.net", query: "a b")
        #expect(list.last?.url?.query() == "q=a%20b&site=acme.atlassian.net&view=mine")

        let posted = Sent(201, #"{"id":"9","url":"u"}"#)
        try await posted.client.jiraComment("seen", on: acme, key: "k1")
        #expect(posted.last?.url?.path() == "/jira/issues/acme.atlassian.net/PLAT-412/comments" && posted.last?.value(forHTTPHeaderField: "Idempotency-Key") == "k1")
        #expect(posted.json == ["body": "seen"])

        let moved = Sent(200, row.dropLast() + #","description":"","comments":[]}"#)
        _ = try await moved.client.jiraMove(acme, transition: "31", fields: ["resolution": "Fixed"], key: "k2")
        #expect(moved.json == ["id": "31", "fields": ["resolution": "Fixed"]] && moved.last?.value(forHTTPHeaderField: "Idempotency-Key") == "k2")

        let made = Sent(201, row)
        _ = try await made.client.jiraCreate(MachineJiraNewIssue(site: "acme.atlassian.net", project: "PLAT", issueType: "Bug", summary: "s", description: "d"), key: "k3")
        #expect(made.json == ["site": "acme.atlassian.net", "project": "PLAT", "issueType": "Bug", "summary": "s", "description": "d"])
    }

    @Test func aSitesProjectsAndAProjectsStatusesAreRead() async throws {
        let projects = Sent(200, #"{"projects":[{"site":"acme.atlassian.net","id":"1","key":"PLAT","name":"Platform"},{"site":"acme.atlassian.net","key":"NONAME","id":"2"},{"oops":1}],"sites":[{"site":"acme.atlassian.net","error":null,"problem":null,"readAt":"x","stale":false}]}"#)
        let read = try await projects.client.jiraProjects(site: "acme.atlassian.net")
        #expect(projects.last?.url?.absoluteString == "http://127.0.0.1:4318/jira/projects?site=acme.atlassian.net")
        #expect(read.map(\.key) == ["PLAT", "NONAME"] && read[0].name == "Platform" && read[1].name == "NONAME" && read[0].site == "acme.atlassian.net")

        let statuses = Sent(200, #"{"statuses":[{"name":"To Do","category":"new"},{"name":"In Review","category":null},{"category":"done"}]}"#)
        let names = try await statuses.client.jiraStatuses(site: "acme.atlassian.net", project: "PLAT")
        #expect(statuses.last?.url?.path() == "/jira/sites/acme.atlassian.net/projects/PLAT/statuses")
        #expect(names.map(\.name) == ["To Do", "In Review"] && names[0].category == "new" && names[1].category == nil)

        let mapping = Sent(200, #"{"repos":[{"repo":"github.com/o/app","site":"acme.atlassian.net","project":"PLAT","mapped":true,"on":{}},{"repo":"github.com/o/api","site":null,"project":null,"mapped":false},{"site":"x"}]}"#)
        let maps = try await mapping.client.jiraRepoMapping()
        #expect(mapping.last?.url?.path() == "/jira/mapping")
        #expect(maps == [MachineJiraRepoMap(repo: "github.com/o/app", site: "acme.atlassian.net", project: "PLAT"), MachineJiraRepoMap(repo: "github.com/o/api", site: nil, project: nil)])
    }

    @Test func anImportAnswersEachIssueByItself() async throws {
        let wire = Sent(201, #"{"results":[{"site":"a","key":"P-1","ok":true,"taskId":"t9","created":true,"start":null},{"site":"a","key":"P-2","ok":false,"error":"no_issue","message":"Jira has no issue P-2"}]}"#)
        let results = try await wire.client.jiraImport([JiraRef(site: "a", key: "P-1"), JiraRef(site: "a", key: "P-2")], project: "p1", key: "k")
        #expect(results.map(\.taskId) == ["t9", nil] && results[1].message == "Jira has no issue P-2" && results[0].created)
        #expect(wire.json == ["issues": [["site": "a", "key": "P-1"], ["site": "a", "key": "P-2"]], "projectId": "p1"])
    }

    @Test func aLinkNamesItsSiteAndUnlinkNone() async throws {
        let wire = Sent(200, #"{"id":"t1","title":"x","state":"draft"}"#)
        _ = try await wire.client.jiraLink(acme, ticket: "t1")
        #expect(wire.last?.url?.path() == "/tasks/t1/jira" && wire.json == ["site": "acme.atlassian.net", "key": "PLAT-412"])
        _ = try await wire.client.jiraUnlink(ticket: "t1")
        #expect(wire.last?.httpMethod == "DELETE" && wire.last?.httpBody == nil)
    }
}

@Suite struct JiraTypedTests {
    @Test func anIssueIsNamedByItsKeyItsSiteOrItsAddress() {
        #expect(JiraTyped(" plat-12 ") == JiraTyped("PLAT-12") && JiraTyped("plat-12")?.site == nil && JiraTyped("plat-12")?.key == "PLAT-12")
        #expect(JiraTyped("acme.atlassian.net/PLAT-12")?.site == "acme.atlassian.net")
        let address = JiraTyped("https://Acme.atlassian.net/browse/PLAT-12?focus=1#x")
        #expect(address?.site == "acme.atlassian.net" && address?.key == "PLAT-12")
        for text in ["", "PLAT", "12", "PLAT-", "a b", "browse/PLAT-12", "https://acme.atlassian.net/"] { #expect(JiraTyped(text) == nil, "\(text)") }
    }

    @Test func aKeyAloneIsOnTheOnlySiteOrAsksWhich() async throws {
        let one = Sent(200, #"{"configured":true,"sites":[{"site":"acme.atlassian.net"}]}"#)
        #expect(try await one.client.jiraRef(JiraTyped("PLAT-12")!) == JiraRef(site: "acme.atlassian.net", key: "PLAT-12"))
        let two = Sent(200, #"{"configured":true,"sites":[{"site":"a.net"},{"site":"b.net"}]}"#)
        await #expect(throws: JiraSiteNeeded(key: "PLAT-12", sites: ["a.net", "b.net"])) { _ = try await two.client.jiraRef(JiraTyped("PLAT-12")!) }
        let asked = JiraSiteNeeded(key: "PLAT-12", sites: ["a.net", "b.net"]).localizedDescription
        #expect(asked.contains("a.net") && asked.contains("b.net") && asked.contains("a.net/PLAT-12"))
        #expect(try await two.client.jiraRef(JiraTyped("b.net/PLAT-12")!).site == "b.net")
    }
}

@Suite struct JiraImportEditTests {
    private final class Steps: MachineTransport, @unchecked Sendable {
        private(set) var requests: [URLRequest] = []
        var answers: [String: String] = [:]
        func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            requests.append(request)
            let key = "\(request.httpMethod!) \(request.url!.path())"
            return (Data((answers[key] ?? "{}").utf8), HTTPURLResponse(url: request.url!, statusCode: request.httpMethod == "POST" ? 201 : 200, httpVersion: nil, headerFields: nil)!)
        }
        func lines(for request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<String, Error>) { throw URLError(.badURL) }
        func body(_ i: Int) -> WireValue? { requests[i].httpBody.flatMap { try? JSONDecoder().decode(WireValue.self, from: $0) } }
    }

    /// Only what the sheet changed is sent, its text on the seq read and its plan on the seq answered.
    @Test func onlyWhatTheSheetChangedIsSent() async throws {
        let s = Steps()
        s.answers["GET /tasks/t9"] = #"{"task":{"id":"t9","title":"Keeps asking","state":"draft","description":"why","criteria":["one"],"projectId":"p1","seq":7}}"#
        s.answers["PATCH /tasks/t9"] = #"{"id":"t9","title":"Mine","state":"draft","description":"why","criteria":["one"],"projectId":"p1","seq":8}"#
        s.answers["GET /planner/label"] = #"{"items":[{"id":"l1","seq":1,"name":"Notch"}],"seq":4}"#
        s.answers["POST /planner/label"] = #"{"id":"l2","seq":9,"name":"hooks"}"#
        s.answers["PATCH /tasks/t9/plan-fields"] = #"{"id":"t9","title":"Mine","state":"draft","seq":10}"#
        var edit = JiraImportEdit(title: "Mine", description: "why", criteria: ["one"])
        edit.projectId = "p1"
        edit.labels = ["notch", "hooks"]
        edit.manualPriority = .high
        let ticket = try await MachineClient(transport: s, tokenPath: "/t", token: { "t" }).jiraFinish(ticket: "t9", edit)
        #expect(ticket.seq == 10)
        #expect(s.requests.map { "\($0.httpMethod!) \($0.url!.path())" } == ["GET /tasks/t9", "PATCH /tasks/t9", "GET /planner/label", "POST /planner/label", "PATCH /tasks/t9/plan-fields"])
        #expect(s.body(1) == ["title": "Mine"] && s.requests[1].value(forHTTPHeaderField: "If-Match") == "7")
        #expect(s.body(4) == ["labels": ["l1", "l2"], "manualPriority": "high"] && s.requests[4].value(forHTTPHeaderField: "If-Match") == "8")
    }

    @Test func asTheMachineMadeItNothingIsSent() async throws {
        let s = Steps()
        s.answers["GET /tasks/t9"] = #"{"task":{"id":"t9","title":"a","state":"draft","description":"b","criteria":[],"seq":7}}"#
        _ = try await MachineClient(transport: s, tokenPath: "/t", token: { "t" }).jiraFinish(ticket: "t9", JiraImportEdit(title: "a", description: "b", criteria: []))
        #expect(s.requests.count == 1)
    }
}

@Suite struct JiraMappingTests {
    private let values: [String: WireValue] = [
        "incidents": [:], "actionItems": ["site": "acme.atlassian.net", "project": "OPS"], "later": true,
    ]

    @Test func eachSendNamesItsSiteAndProject() {
        let m = JiraMapping(values: values)
        #expect(m.target(.actionItems).project == "OPS" && m.target(.actionItems).site == "acme.atlassian.net" && m.target(.incidents).site == nil)
    }

    @Test func anEditTouchesWhatItNamesAlone() {
        let m = JiraMapping(values: values)
        let next = m.setting(.incidents, site: "a", project: "no")
        #expect(next.values["later"] == true && next.values["incidents"] == ["site": "a"], "an incident search has no project")
    }

    @Test func aPatchIsOnlyWhatChanged() {
        let m = JiraMapping(values: values)
        #expect(JiraMapping.patch(from: m, to: m.setting(.actionItems, site: nil)) == ["actionItems": ["site": .null, "project": .null]])
        #expect(JiraMapping.patch(from: m, to: m.setting(.actionItems, site: "acme.atlassian.net", project: "APP")) == ["actionItems": ["project": "APP"]])
        #expect(JiraMapping.patch(from: m, to: m).isEmpty)
    }

    @Test func aStaleEditIsMadeAgainOnlyWhereNothingOfItChanged() throws {
        let base = JiraMapping(values: values)
        let edit = base.setting(.actionItems, site: "acme.atlassian.net", project: "APP")
        let elsewhere = base.setting(.incidents, site: "home.atlassian.net")
        let again = try #require(JiraMapping.rebase(edit, madeOn: base, onto: elsewhere))
        #expect(again.target(.actionItems).project == "APP" && again.target(.incidents).site == "home.atlassian.net")
        let same = base.setting(.actionItems, site: "home.atlassian.net", project: "WEB")
        #expect(JiraMapping.rebase(edit, madeOn: base, onto: same) == nil, "theirs would be lost")
        #expect(JiraMapping.over(edit, madeOn: base, same).target(.actionItems).project == "APP")
    }
}
