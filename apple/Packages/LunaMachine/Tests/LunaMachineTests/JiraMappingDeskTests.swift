import Foundation
import Testing
@testable import LunaMachine

/// The machine's `settings/jira`, kept as it keeps it: patched on its rev.
private final class Area: MachineTransport, @unchecked Sendable {
    private let lock = NSLock()
    var rev = 1
    var actionItems: [String: WireValue] = ["site": "a", "project": "OPS"]
    var enabled = true

    /// RFC 7396, as the machine's.
    private static func merged(_ target: WireValue?, _ patch: WireValue) -> WireValue? {
        guard case .object(let parts) = patch else { return patch == .null ? Optional<WireValue>.none : patch }
        var out: [String: WireValue] = [:]
        if case .object(let had)? = target { out = had }
        for (name, part) in parts { out[name] = merged(out[name], part) }
        return .object(out)
    }
    var fails: (Int, String, String)?
    private(set) var patches: [WireValue] = []
    /// What another client does just before the next PATCH is read.
    var meanwhile: (@Sendable (Area) -> Void)?

    var body: WireValue { ["area": "jira", "rev": .int(rev), "enabled": .bool(enabled), "values": ["incidents": [:], "actionItems": .object(actionItems)]] }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (status, out): (Int, WireValue) = lock.withLock {
            guard request.httpMethod == "PATCH" else { return (200, body) }
            if let fails { return (fails.0, ["error": .string(fails.1), "message": .string(fails.2)]) }
            if let meanwhile { self.meanwhile = nil; meanwhile(self) }
            let patch = try! JSONDecoder().decode(WireValue.self, from: request.httpBody!)
            patches.append(patch)
            guard request.value(forHTTPHeaderField: "If-Match") == String(rev) else { return (409, ["error": "stale_rev", "message": "the jira settings changed", "current": body]) }
            if case .object(let o) = patch, case .object(let v)? = o["values"], let a = v["actionItems"], case .object(let next)? = Self.merged(.object(actionItems), a) { actionItems = next }
            rev += 1
            return (200, body)
        }
        return (try JSONEncoder().encode(out), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
    func lines(for request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<String, Error>) { throw URLError(.badURL) }
}

@MainActor
@Suite struct JiraMappingDeskTests {
    private let area = Area()
    private func desk() async -> JiraMappingDesk {
        let d = JiraMappingDesk { [area] in MachineClient(transport: area, tokenPath: "/t", token: { "t" }) }
        await d.load()
        return d
    }
    private func project(_ key: String) -> (JiraMapping) -> JiraMapping { { $0.setting(.actionItems, site: "a", project: key) } }

    @Test func anEditIsSentOnItsRevAndOnlyWhatChanged() async {
        let d = await desk()
        await d.edit(project("APP"))
        #expect(d.mapping.target(.actionItems).project == "APP" && d.area?.rev == 2 && d.waiting == nil && !d.isSaving)
        #expect(area.patches == [["values": ["actionItems": ["project": "APP"]]]])
        await d.edit(project("APP"))
        #expect(area.patches.count == 1, "nothing changed")
    }

    @Test func theSameOneEditedMeanwhileWaitsAndIsStillShown() async {
        let d = await desk()
        area.meanwhile = { $0.actionItems = ["site": "b", "project": "WEB"]; $0.rev += 1 }
        await d.edit(project("APP"))
        #expect(d.waiting?.isConflict == true && d.mapping.target(.actionItems).project == "APP", "mine is what is shown")
        // What is typed on goes with it, and nothing is sent by itself.
        await d.edit(project("APPS"))
        #expect(area.patches.count == 1)
        await d.sendWaiting()
        #expect(d.waiting == nil && d.mapping.target(.actionItems).project == "APPS" && area.actionItems == ["site": "a", "project": "APPS"])
    }

    @Test func theMachinesIsTakenWhenThePersonSaysSo() async {
        let d = await desk()
        area.meanwhile = { $0.actionItems = ["site": "b", "project": "WEB"]; $0.rev += 1 }
        await d.edit(project("APP"))
        d.takeTheirs()
        #expect(d.waiting == nil && d.mapping.target(.actionItems).project == "WEB" && d.mapping.target(.actionItems).site == "b")
    }

    @Test func aRefusalKeepsTheEditAndSendsItAgainOnlyWhenAsked() async {
        let d = await desk()
        area.fails = (400, "bad_request", "a Jira project key like OPS")
        await d.edit(project("ops"))
        #expect(d.waiting == .init(words: "a Jira project key like OPS", isConflict: false) && d.mapping.target(.actionItems).project == "ops")
        area.fails = nil
        await d.edit(project("OPS2"))
        #expect(area.patches.isEmpty)
        await d.sendWaiting()
        #expect(d.waiting == nil && d.area?.rev == 2)
    }

    @Test func forgettingDropsAllOfIt() async {
        let d = await desk()
        d.forget()
        #expect(d.area == nil && d.mapping.target(.actionItems).site == nil)
    }
}
