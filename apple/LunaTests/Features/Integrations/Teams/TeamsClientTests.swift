import Testing
import LunaCore
import Foundation
@testable import Luna
import LunaDesign
@testable import BuddyEngine

/// A fake Microsoft: answers by request (`route`), then from a queue, and
/// keeps every request. No network.
final class GraphWire: @unchecked Sendable {
    typealias Answer = WireAnswer

    struct Call {
        var method: String
        var url: String
        /// The path without `/v1.0`: "/me/chats".
        var path: String
        /// The query, decoded: ["$top": "50"].
        var query: [String: String]
        var headers: [String: String]
        var body: String
        var json: JSONValue?
        /// A form body's fields (the sign-in's).
        var form: [String: String]
    }

    private let lock = NSLock()
    private var queue: [Answer]
    private var calls_: [Call] = []
    private var slept_: [Duration] = []
    private let route: (@Sendable (Call) -> Answer?)?

    init(_ answers: [Answer] = [], route: (@Sendable (Call) -> Answer?)? = nil) { queue = answers; self.route = route }

    var calls: [Call] { lock.withLock { calls_ } }
    var slept: [Duration] { lock.withLock { slept_ } }
    func calls(_ path: String) -> [Call] { calls.filter { $0.path == path } }
    func calls(prefix: String) -> [Call] { calls.filter { $0.path.hasPrefix(prefix) } }

    static func call(_ request: URLRequest) -> Call {
        let url = request.url!
        let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        var query: [String: String] = [:]
        for item in comps?.queryItems ?? [] { query[item.name] = item.value ?? "" }
        let body = request.httpBody.map { String(decoding: $0, as: UTF8.self) } ?? ""
        var form: [String: String] = [:]
        if request.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("application/x-www-form-urlencoded") == true {
            for pair in body.split(separator: "&") {
                let kv = pair.split(separator: "=", maxSplits: 1).map { String($0).replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? String($0) }
                if kv.count == 2 { form[kv[0]] = kv[1] }
            }
        }
        return Call(method: request.httpMethod ?? "GET", url: url.absoluteString,
                    path: url.path.replacingOccurrences(of: "/v1.0", with: ""), query: query,
                    headers: request.allHTTPHeaderFields ?? [:], body: body,
                    json: request.httpBody.flatMap { try? JSONDecoder().decode(JSONValue.self, from: $0) }, form: form)
    }

    var transport: TeamsTransport {
        TeamsTransport { [self] request in
            let call = Self.call(request)
            let answer: Answer = lock.withLock {
                calls_.append(call)
                if let routed = route?(call) { return routed }
                return queue.isEmpty ? .json(["error": ["code": "queue_empty"]], status: 500) : queue.removeFirst()
            }
            let url = request.url!
            switch answer {
            case .json(let value, let status, let headers):
                return (try JSONEncoder().encode(value), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)!)
            case .text(let text, let status, let headers):
                return (Data(text.utf8), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)!)
            case .drop(let code):
                throw URLError(code)
            }
        }
    }

    var sleep: @Sendable (Duration) async -> Void {
        { [self] d in lock.withLock { slept_.append(d) } }
    }

    /// A client with a fixed token; renewal hands back `renewed` and counts.
    func client(token: String = "tok-1", renewed: String = "tok-2", renewals: TeamsCounter = TeamsCounter()) -> TeamsClient {
        TeamsClient(token: { token }, renew: { renewals.bump(); return renewed }, transport: transport, sleep: sleep)
    }
}

final class TeamsCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func bump() { lock.withLock { n += 1 } }
    var value: Int { lock.withLock { n } }
}

struct TeamsClientTests {
    @Test func callsCarryTheBearerAndHitGraphV1() async throws {
        let wire = GraphWire([.json(["id": "U1", "displayName": "Higor Alves", "mail": .null, "userPrincipalName": "higor@acme.com"])])
        let me = try await wire.client().me()
        #expect(me == TeamsMe(id: "U1", name: "Higor Alves", email: "higor@acme.com"), "mail null: the UPN")
        let call = try #require(wire.calls.first)
        #expect(call.url.hasPrefix("https://graph.microsoft.com/v1.0/me?"))
        #expect(call.query["$select"] == "id,displayName,mail,userPrincipalName")
        #expect(call.headers["Authorization"] == "Bearer tok-1")
        #expect(call.method == "GET")
    }

    @Test func chatsAreOneRequestWithTheLastMessagePreviewAndPagesFollowNextLink() async throws {
        let next = "https://graph.microsoft.com/v1.0/me/chats?$skiptoken=abc"
        let wire = GraphWire([
            .json(["value": [["id": "19:a@thread.v2", "chatType": "group", "topic": "Release sync", "webUrl": "https://teams.microsoft.com/l/chat/a",
                              "lastMessagePreview": ["createdDateTime": "2027-01-15T08:05:00.000Z", "from": ["user": ["id": "UCARLA"]]]]],
                   "@odata.nextLink": .string(next)]),
            .json(["value": [["id": "19:b@unq.gbl.spaces", "chatType": "oneOnOne"]]]),
        ])
        let chats = try await wire.client().chats()
        #expect(chats.map(\.id) == ["19:a@thread.v2", "19:b@unq.gbl.spaces"])
        #expect(chats[0].kind == .group && chats[1].kind == .oneOnOne)
        #expect(chats[0].topic == "Release sync")
        #expect(chats[0].lastFromId == "UCARLA")
        #expect(chats[0].lastMessageAt == TeamsClient.date("2027-01-15T08:05:00Z"))
        let first = try #require(wire.calls.first)
        #expect(first.path == "/me/chats")
        #expect(first.query["$expand"] == "lastMessagePreview")
        #expect(first.query["$top"] == "50")
        #expect(first.query["$orderby"] == "lastMessagePreview/createdDateTime desc")
        #expect(wire.calls[1].url == next, "the nextLink as Graph wrote it")
    }

    @Test func chatMessagesFilterOnLastModifiedWithTheSameOrderAndComeBackOldestFirst() async throws {
        let wire = GraphWire([.json(["value": [
            ["id": "2", "messageType": "message", "createdDateTime": "2027-01-15T08:02:00Z", "lastModifiedDateTime": "2027-01-15T08:02:00Z",
             "from": ["user": ["id": "UCARLA", "displayName": "Carla Borges"]], "importance": "high",
             "body": ["contentType": "html", "content": "<p>Can we cut beta.15 today, <at id=\"0\">Higor</at>?</p>"],
             "mentions": [["id": 0, "mentionText": "Higor", "mentioned": ["user": ["id": "UME", "displayName": "Higor"]]]]],
            ["id": "1", "messageType": "message", "createdDateTime": "2027-01-15T08:01:00Z", "lastModifiedDateTime": "2027-01-15T08:01:00Z",
             "from": ["user": ["id": "URAFA", "displayName": "Rafa Souza"]], "body": ["contentType": "text", "content": "beta.14 &amp; the crash"]],
            ["id": "0", "messageType": "systemEventMessage", "createdDateTime": "2027-01-15T08:00:00Z", "body": ["content": "<systemEventMessage/>"]],
        ]])])
        let since = TeamsClient.date("2027-01-15T07:00:00Z")!
        let messages = try await wire.client().chatMessages("19:a@thread.v2", since: since)
        #expect(messages.map(\.id) == ["1", "2"], "oldest first; a system event is no message")
        #expect(messages[1].text == "Can we cut beta.15 today, @Higor?")
        #expect(messages[1].flag == .important, "importance high is Teams' Important")
        #expect(messages[1].mentions == [TeamsMention(id: 0, text: "Higor", userId: "UME", conversation: nil, tag: nil)])
        #expect(messages[0].text == "beta.14 & the crash")
        let call = try #require(wire.calls.first)
        #expect(call.path == "/chats/19:a@thread.v2/messages")
        #expect(call.query["$orderby"] == "lastModifiedDateTime desc")
        #expect(call.query["$filter"] == "lastModifiedDateTime gt 2027-01-15T07:00:00.000Z")
    }

    @Test func aThrottleWaitsAsLongAsTeamsAsksThenAgain() async throws {
        let wire = GraphWire([
            .json(["error": ["code": "TooManyRequests"]], status: 429, headers: ["Retry-After": "7"]),
            .json(["availability": "Busy"]),
        ])
        #expect(try await wire.client().presence() == "Busy")
        #expect(wire.slept == [.seconds(7)])
        #expect(wire.calls.count == 2)

        let long = GraphWire([.json([:], status: 429, headers: ["Retry-After": "300"])])
        await #expect(throws: TeamsError.throttled(300, "Teams asked Luna to slow down on /me/presence: retry after 300 s")) {
            try await long.client().presence()
        }
        #expect(long.slept.isEmpty, "longer than two minutes: the loop rests instead")
    }

    @Test func a401RenewsOnceThenSaysSignInAgain() async throws {
        let renewals = TeamsCounter()
        let wire = GraphWire([.json([:], status: 401), .json(["availability": "Available"])])
        #expect(try await wire.client(renewals: renewals).presence() == "Available")
        #expect(renewals.value == 1)
        #expect(wire.calls.map { $0.headers["Authorization"] } == ["Bearer tok-1", "Bearer tok-2"])

        let refused = GraphWire([.json([:], status: 401), .json([:], status: 401)])
        await #expect(throws: TeamsError.signInNeeded("Teams refused the sign-in on /me/presence: sign in again.")) {
            try await refused.client().presence()
        }
    }

    @Test func aForbiddenChannelIsTheAdminsConsentMissing() async throws {
        let wire = GraphWire([.json(["error": ["code": "Forbidden", "message": "Missing scope permissions"]], status: 403)])
        do {
            _ = try await wire.client().channelPosts(team: "T1", channel: "19:c@thread.tacv2")
            Issue.record("no 403")
        } catch let TeamsError.forbidden(words) {
            #expect(words.contains("Forbidden: Missing scope permissions"))
        }
        let call = try #require(wire.calls.first)
        #expect(call.path == "/teams/T1/channels/19:c@thread.tacv2/messages")
        #expect(call.query["$expand"] == "replies")
        #expect(call.query["$top"] == "20")
    }

    @Test func aReplyGoesInTheChatOrUnderThePostAsEscapedHTML() async throws {
        let wire = GraphWire(route: { _ in .json(["id": "9"], status: 201) })
        let client = wire.client()
        try await client.send(chat: "19:a@thread.v2", html: TeamsText.html("Yes <ship it>\nafter lunch & coffee"))
        try await client.reply(team: "T1", channel: "19:c@thread.tacv2", post: "1616963377068", html: TeamsText.html("On it"))
        try await client.markRead(chat: "19:a@thread.v2", userId: "UME", tenantId: "TEN")
        #expect(wire.calls.map(\.method) == ["POST", "POST", "POST"])
        #expect(wire.calls[0].path == "/chats/19:a@thread.v2/messages")
        #expect(wire.calls[0].json == ["body": ["contentType": "html", "content": "Yes &lt;ship it&gt;<br>after lunch &amp; coffee"]])
        #expect(wire.calls[0].headers["Content-Type"] == "application/json")
        #expect(wire.calls[1].path == "/teams/T1/channels/19:c@thread.tacv2/messages/1616963377068/replies", "under the post, never a new one")
        #expect(wire.calls[2].path == "/chats/19:a@thread.v2/markChatReadForUser")
        #expect(wire.calls[2].json == ["user": ["id": "UME", "tenantId": "TEN"]])
    }

    @Test func htmlBodiesReadAsPlainText() {
        #expect(TeamsText.plain("<div><p>Hello <at id=\"0\">Jane Smith</at></p><p>line two<br>three</p></div>") == "Hello @Jane Smith\nline two\nthree")
        #expect(TeamsText.plain("<a href=\"https://x\">the log</a> &nbsp;&#128512; <emoji alt=\"👍\"></emoji>") == "the log  😀 👍")
        #expect(TeamsText.plain("<attachment id=\"ee8d\"></attachment>") == "")
        #expect(TeamsText.plain("<ul><li>one</li><li>two</li></ul>") == "- one\n- two")
    }

    @Test func mentionsOfAChannelATeamAndATag() {
        let channel = TeamsClient.mention(["id": 0, "mentionText": "General", "mentioned": ["conversation": ["id": "19:x", "conversationIdentityType": "channel"]]])
        #expect(channel?.conversation == "channel")
        let team = TeamsClient.mention(["id": 1, "mentionText": "Platform", "mentioned": ["conversation": ["id": "T1", "conversationIdentityType": "team"]]])
        #expect(team?.conversation == "team")
        let beta = TeamsClient.mention(["id": 2, "mentionText": "Mobile team", "mentioned": ["tag": ["id": "tag1", "displayName": "Mobile team"]]])
        #expect(beta?.tag == "Mobile team")
        let v1 = TeamsClient.mention(["id": 3, "mentionText": "Mobile team", "mentioned": ["user": .null, "conversation": .null]])
        #expect(v1?.tag == "Mobile team", "v1.0 names no one for a tag")
        let person = TeamsClient.mention(["id": 4, "mentionText": "Jane", "mentioned": ["user": ["id": "UJ"]]])
        #expect(person?.tag == nil && person?.userId == "UJ")
    }
}
