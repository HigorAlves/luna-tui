import Foundation
import LunaCore
import LunaNetworking

/// A Graph call that failed, in words the pane and the log show.
enum TeamsError: Error, Equatable, Sendable, LocalizedError {
    /// The token was refused even after one renewal: sign in again.
    case signInNeeded(String)
    /// 403: a permission Microsoft hasn't granted (channels, before your admin's yes).
    case forbidden(String)
    /// 429 (or 503) that outlasted the inline wait: rest this long, then 5 min until quiet.
    case throttled(TimeInterval, String)
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .signInNeeded(let w), .forbidden(let w), .throttled(_, let w), .failed(let w): w
        }
    }
}

/// 404: what was asked for is gone (a deleted post, a chat you left). Its
/// own type, so nothing that switches over `TeamsError` has to change.
struct TeamsNotFound: Error, Equatable, Sendable, LocalizedError {
    var words: String
    var errorDescription: String? { words }
}

/// Who signed in: `GET /me`.
struct TeamsMe: Equatable, Sendable {
    var id: String
    var name: String
    var email: String
}

/// A chat as `/me/chats?$expand=lastMessagePreview` lists it.
struct TeamsChat: Equatable, Sendable, Identifiable {
    var id: String
    var kind: TeamsPlace.Kind
    var topic: String?
    var webUrl: String
    /// The newest message's time and author, without its words: what says a chat moved.
    var lastMessageAt: Date?
    var lastFromId: String?
}

/// A member of a chat: `GET /chats/{id}/members`.
struct TeamsMember: Equatable, Sendable, Hashable {
    var userId: String
    var name: String
    var email: String?
}

struct TeamsTeam: Equatable, Sendable, Identifiable {
    var id: String
    var name: String
}

struct TeamsChannel: Equatable, Sendable, Identifiable {
    var id: String
    var name: String
}

/// A mention in a message: `mentions[]`, its `id` the `<at id="N">` in the body.
struct TeamsMention: Equatable, Sendable {
    var id: Int
    var text: String
    var userId: String?
    /// `channel`, `team` or `chat` for a conversation mention (@channel, @team).
    var conversation: String?
    /// A tag's name (beta's `mentioned.tag`, or a mention that names no one in v1.0).
    var tag: String?
}

/// One message from Graph, its body read as plain text. In memory only.
struct TeamsMessage: Equatable, Sendable, Identifiable {
    var id: String
    var replyToId: String?
    var created: Date
    var modified: Date
    var author: TeamsAuthor
    var text: String
    var flag: TeamsFlag?
    var webUrl: String?
    var mentions: [TeamsMention] = []
    /// Who reacted, and when: a reaction on your message is an item.
    var reactions: [(type: String, userId: String, at: Date)] = []
    var replies: [TeamsMessage] = []
    /// `replies@odata.count` when expanded.
    var replyCount = 0

    static func == (a: TeamsMessage, b: TeamsMessage) -> Bool {
        a.id == b.id && a.modified == b.modified && a.text == b.text && a.replies == b.replies
    }
}

/// Microsoft Graph v1.0 with plain URLSession (no SDK, no MSAL): the
/// bearer from the Keychain's token, `@odata.nextLink` followed for paging,
/// a 401 renewed once then "sign in again", a 429 (or 503) waited out
/// inline for as long as Teams' `Retry-After` asks (two minutes at most,
/// exponential without one), then thrown for the loop to rest. Every
/// endpoint and permission was checked on learn.microsoft.com (2026-11-02);
/// docs/notch/INTEGRATIONS.md lists them.
struct TeamsClient: Sendable {
    static let graph = "https://graph.microsoft.com/v1.0"
    /// The longest `Retry-After` waited out inline.
    static let maxRetryWait: TimeInterval = 120
    /// Pages one listing walks.
    static let maxPages = 10

    private let token: @Sendable () async throws -> String
    private let renew: @Sendable () async throws -> String
    private let transport: TeamsTransport
    private let sleep: @Sendable (Duration) async -> Void

    init(token: @escaping @Sendable () async throws -> String, renew: @escaping @Sendable () async throws -> String,
         transport: TeamsTransport = .live, sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }) {
        self.token = token
        self.renew = renew
        self.transport = transport
        self.sleep = sleep
    }

    // MARK: - Reads

    /// `GET /me`: id, name, `mail` else `userPrincipalName`. User.Read.
    func me() async throws -> TeamsMe {
        let a = try await get("/me?$select=id,displayName,mail,userPrincipalName")
        guard let id = a["id"]?.string else { throw TeamsError.failed("/me: unexpected answer") }
        let mail = a["mail"]?.string ?? a["userPrincipalName"]?.string ?? ""
        return TeamsMe(id: id, name: a["displayName"]?.string ?? mail, email: mail)
    }

    /// `GET /organization`: the tenant's id and name (User.Read reads id and displayName).
    func organization() async throws -> (id: String, name: String)? {
        let a = try await get("/organization?$select=id,displayName")
        guard let org = a["value"]?.array?.first, let id = org["id"]?.string else { return nil }
        return (id, org["displayName"]?.string ?? "")
    }

    /// `GET /me/presence`: "Busy", "DoNotDisturb", … Presence.Read.
    func presence() async throws -> String {
        let a = try await get("/me/presence")
        return a["availability"]?.string ?? "PresenceUnknown"
    }

    /// Every chat with its newest message's time (`$expand=lastMessagePreview`,
    /// 50 a page, newest first): one request reads them all. Chat.Read.
    func chats(pages: Int = 4) async throws -> [TeamsChat] {
        try await list("/me/chats?$expand=lastMessagePreview&$top=50&$orderby=lastMessagePreview/createdDateTime%20desc", pages: pages)
            .compactMap(Self.chat)
    }

    /// A chat's messages changed after `since` (newest first from Graph,
    /// handed back oldest first). Chat.Read; `$filter` on
    /// `lastModifiedDateTime gt` needs the same `$orderby`.
    func chatMessages(_ chatId: String, since: Date?, top: Int = 50, pages: Int = 2) async throws -> [TeamsMessage] {
        var path = "/chats/\(Self.segment(chatId))/messages?$top=\(min(50, top))&$orderby=lastModifiedDateTime%20desc"
        if let since { path += "&$filter=lastModifiedDateTime%20gt%20\(Self.iso(since))" }
        return try await list(path, pages: pages).compactMap(Self.message).sorted { $0.created < $1.created }
    }

    /// A chat's people, with their emails. Chat.Read.
    func members(_ chatId: String) async throws -> [TeamsMember] {
        try await list("/chats/\(Self.segment(chatId))/members", pages: 2).compactMap { m in
            guard let id = m["userId"]?.string else { return nil }
            let email = m["email"]?.string
            return TeamsMember(userId: id, name: m["displayName"]?.string ?? id, email: email?.isEmpty == false ? email : nil)
        }
    }

    /// One chat: its kind, topic and link, for an item known only by its
    /// record. Chat.Read. 404 when you left it or it is gone.
    func chat(_ chatId: String) async throws -> TeamsChat? {
        Self.chat(try await get("/chats/\(Self.segment(chatId))"))
    }

    /// Someone's email (`mail`, else `userPrincipalName`), for a channel
    /// post's author: channel messages name a person by id only.
    /// User.ReadBasic.All (no admin needed); nil when Teams gives none.
    func userEmail(_ userId: String) async throws -> String? {
        let a = try await get("/users/\(Self.segment(userId))?$select=mail,userPrincipalName")
        let mail = a["mail"]?.string ?? a["userPrincipalName"]?.string
        return mail?.isEmpty == false ? mail : nil
    }

    /// The teams you're in. Team.ReadBasic.All.
    func joinedTeams() async throws -> [TeamsTeam] {
        try await list("/me/joinedTeams", pages: 3).compactMap { t in
            t["id"]?.string.map { TeamsTeam(id: $0, name: t["displayName"]?.string ?? $0) }
        }
    }

    /// A team's channels you can see. Channel.ReadBasic.All.
    func channels(team: String) async throws -> [TeamsChannel] {
        try await list("/teams/\(Self.segment(team))/channels?$select=id,displayName", pages: 3).compactMap { c in
            c["id"]?.string.map { TeamsChannel(id: $0, name: c["displayName"]?.string ?? $0) }
        }
    }

    /// A channel's posts with their replies (`$expand=replies`), most
    /// recently active chain first, 20 a page. ChannelMessage.Read.All, which
    /// needs your admin's consent: a 403 is "waiting on admin".
    func channelPosts(team: String, channel: String, top: Int = 20, pages: Int = 1) async throws -> [TeamsMessage] {
        try await list("/teams/\(Self.segment(team))/channels/\(Self.segment(channel))/messages?$top=\(min(50, top))&$expand=replies",
                       pages: pages).compactMap(Self.message)
    }

    /// One post. ChannelMessage.Read.All.
    func channelPost(team: String, channel: String, id: String) async throws -> TeamsMessage? {
        Self.message(try await get("/teams/\(Self.segment(team))/channels/\(Self.segment(channel))/messages/\(Self.segment(id))"))
    }

    /// A post's replies, oldest first. ChannelMessage.Read.All.
    func replies(team: String, channel: String, id: String) async throws -> [TeamsMessage] {
        try await list("/teams/\(Self.segment(team))/channels/\(Self.segment(channel))/messages/\(Self.segment(id))/replies?$top=50", pages: 4)
            .compactMap(Self.message).sorted { $0.created < $1.created }
    }

    // MARK: - Writes (each only from your click)

    /// Sends in the chat, as you. ChatMessage.Send. 201.
    @discardableResult
    func send(chat chatId: String, html: String) async throws -> String {
        let a = try await call("POST", "/chats/\(Self.segment(chatId))/messages", json: ["body": ["contentType": "html", "content": .string(html)]])
        return a["id"]?.string ?? ""
    }

    /// Replies under a channel post, never a new post. ChannelMessage.Send. 201.
    @discardableResult
    func reply(team: String, channel: String, post: String, html: String) async throws -> String {
        let a = try await call("POST", "/teams/\(Self.segment(team))/channels/\(Self.segment(channel))/messages/\(Self.segment(post))/replies",
                               json: ["body": ["contentType": "html", "content": .string(html)]])
        return a["id"]?.string ?? ""
    }

    /// Marks the chat read for you. Chat.ReadWrite. 204.
    func markRead(chat chatId: String, userId: String, tenantId: String) async throws {
        _ = try await call("POST", "/chats/\(Self.segment(chatId))/markChatReadForUser",
                           json: ["user": ["id": .string(userId), "tenantId": .string(tenantId)]])
    }

    // MARK: - The wire

    private func get(_ path: String) async throws -> JSONValue {
        try await call("GET", path, json: nil)
    }

    /// Every page of a listing, `@odata.nextLink` followed as Graph wrote it.
    private func list(_ path: String, pages: Int) async throws -> [JSONValue] {
        var all: [JSONValue] = []
        var next: String? = Self.graph + path
        var n = 0
        while let url = next, n < max(1, min(pages, Self.maxPages)) {
            let a = try await call("GET", url, json: nil)
            all += a["value"]?.array ?? []
            next = a["@odata.nextLink"]?.string
            n += 1
        }
        return all
    }

    /// An error from the caller's own closures (the token and its renewal), carried through
    /// `HTTPClient` untouched.
    private struct PassThrough: Error { let error: any Error }

    private func call(_ method: String, _ pathOrURL: String, json: JSONValue?) async throws -> JSONValue {
        let text = pathOrURL.hasPrefix("https://") ? pathOrURL : Self.graph + pathOrURL
        guard let url = URL(string: text) else { throw TeamsError.failed("\(pathOrURL): not a url") }
        let name = Self.name(url)
        let bearer = try await token()
        let renew = self.renew
        let auth = AuthProvider.bearer(token: { bearer }, renew: {
            do { return try await renew() } catch { throw PassThrough(error: error) }
        })
        let client = HTTPClient(transport: transport.http, auth: auth, retry: .retryAfter(cap: Self.maxRetryWait), sleep: sleep)
        let endpoint = Endpoint(method, text, headers: ["Accept": "application/json"], body: json.map { .json($0) } ?? .none)
        let reply: HTTPClient.Reply
        do { reply = try await client.send(endpoint) } catch {
            if let pass = error as? PassThrough { throw pass.error }
            if error is CancellationError || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            throw TeamsError.failed("\(name): \(error.localizedDescription)")
        }
        let data = reply.data
        switch reply.status {
        case 200..<300:
            if data.isEmpty { return .null }
            return (try? JSONDecoder().decode(JSONValue.self, from: data)) ?? .null
        case 401:
            throw TeamsError.signInNeeded("Teams refused the sign-in on \(name): sign in again.")
        case 429, 503:
            let after = reply.throttleWait ?? 0
            throw TeamsError.throttled(after, "Teams asked Luna to slow down on \(name): retry after \(Int(after.rounded())) s")
        case 403:
            throw TeamsError.forbidden("\(name): \(Self.graphError(data) ?? "not allowed (403)")")
        case 404:
            throw TeamsNotFound(words: "\(name): not found (404)")
        default:
            throw TeamsError.failed("\(name) answered HTTP \(reply.status)\(Self.graphError(data).map { ": \($0)" } ?? "")")
        }
    }

    /// Graph's `{"error":{"code","message"}}`, as "code: message".
    private static func graphError(_ data: Data) -> String? {
        guard let e = (try? JSONDecoder().decode(JSONValue.self, from: data))?["error"] else { return nil }
        let code = e["code"]?.string ?? ""
        let message = e["message"]?.string ?? ""
        let words = [code, message].filter { !$0.isEmpty }.joined(separator: ": ")
        return words.isEmpty ? nil : words
    }

    /// "/me/chats", "/chats/…/messages": the log's name for a call, without its ids or query.
    static func name(_ url: URL) -> String {
        url.path.replacingOccurrences(of: "/v1.0", with: "")
            .split(separator: "/").map { $0.contains(":") || $0.count > 30 || $0.allSatisfy(\.isNumber) ? "…" : String($0) }
            .joined(separator: "/").prepending("/")
    }

    /// An id as a path segment: Teams' ids carry `:` and `@`, kept; anything else unsafe is escaped.
    static func segment(_ id: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#")
        return id.addingPercentEncoding(withAllowedCharacters: allowed) ?? id
    }

    static func iso(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.string(from: date)
    }

    static func date(_ text: String?) -> Date? {
        guard let text else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: text) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: text)
    }

    // MARK: - Reading Graph's JSON

    static func chat(_ c: JSONValue) -> TeamsChat? {
        guard let id = c["id"]?.string else { return nil }
        let kind: TeamsPlace.Kind = switch c["chatType"]?.string {
        case "oneOnOne": .oneOnOne
        case "meeting": .meeting
        default: .group
        }
        let preview = c["lastMessagePreview"]
        return TeamsChat(id: id, kind: kind, topic: c["topic"]?.string, webUrl: c["webUrl"]?.string ?? "",
                         lastMessageAt: date(preview?["createdDateTime"]?.string),
                         lastFromId: preview?["from"]?["user"]?["id"]?.string ?? preview?["from"]?["application"]?["id"]?.string)
    }

    /// A message, or nil for a system event, a deleted message or one without a body.
    static func message(_ m: JSONValue) -> TeamsMessage? {
        guard let id = m["id"]?.string else { return nil }
        let type = m["messageType"]?.string ?? "message"
        guard type == "message", m["deletedDateTime"]?.string == nil else { return nil }
        let created = date(m["createdDateTime"]?.string) ?? .distantPast
        let from = m["from"]
        let author: TeamsAuthor
        if let user = from?["user"], let uid = user["id"]?.string {
            author = TeamsAuthor(id: uid, name: user["displayName"]?.string ?? "", isApp: false)
        } else if let app = from?["application"], let aid = app["id"]?.string {
            author = TeamsAuthor(id: aid, name: app["displayName"]?.string ?? "app", isApp: true)
        } else {
            author = TeamsAuthor(id: "app", name: "app", isApp: true)
        }
        let body = m["body"]?["content"]?.string ?? ""
        let isHTML = (m["body"]?["contentType"]?.string ?? "text").lowercased() == "html"
        let mentions = (m["mentions"]?.array ?? []).compactMap(mention)
        var text = isHTML ? TeamsText.plain(body) : TeamsText.decode(body)
        if let subject = m["subject"]?.string, !subject.isEmpty, !text.hasPrefix(subject) { text = subject + "\n" + text }
        let reactions = (m["reactions"]?.array ?? []).compactMap { r -> (String, String, Date)? in
            guard let user = r["user"]?["user"]?["id"]?.string else { return nil }
            return (r["reactionType"]?.string ?? "like", user, date(r["createdDateTime"]?.string) ?? created)
        }
        return TeamsMessage(id: id, replyToId: m["replyToId"]?.string, created: created,
                            modified: date(m["lastModifiedDateTime"]?.string) ?? created, author: author, text: text,
                            flag: TeamsFlag(importance: m["importance"]?.string), webUrl: m["webUrl"]?.string,
                            mentions: mentions, reactions: reactions.map { (type: $0.0, userId: $0.1, at: $0.2) },
                            replies: (m["replies"]?.array ?? []).compactMap(message).sorted { $0.created < $1.created },
                            replyCount: m["replies@odata.count"]?.int ?? (m["replies"]?.array?.count ?? 0))
    }

    static func mention(_ m: JSONValue) -> TeamsMention? {
        guard let id = m["id"]?.int else { return nil }
        let who = m["mentioned"]
        let text = m["mentionText"]?.string ?? ""
        let user = who?["user"]?["id"]?.string
        let conversation = who?["conversation"]?["conversationIdentityType"]?.string
        let app = who?["application"]?["id"]?.string
        // v1.0 has no `tag`: a mention that names no user, app or conversation is a tag's.
        let tag = who?["tag"]?["displayName"]?.string ?? (user == nil && conversation == nil && app == nil ? text : nil)
        return TeamsMention(id: id, text: text, userId: user, conversation: conversation, tag: tag)
    }
}

private extension String {
    func prepending(_ s: String) -> String { s + self }
}

/// Teams' HTML bodies as plain text for the row, the pane and the model
/// (`<at>` as @name, line breaks kept, links as their labels, emoji as
/// themselves, entities read), and what you typed made safe to send.
enum TeamsText {
    static func plain(_ html: String) -> String {
        var s = html
        s = s.replacing(/<at[^>]*>([\s\S]*?)<\/at>/) { "@" + $0.output.1 }
        s = s.replacing(/<emoji[^>]*alt="([^"]*)"[^>]*>(?:<\/emoji>)?/) { String($0.output.1) }
        s = s.replacing(/<img[^>]*alt="([^"]+)"[^>]*>/) { String($0.output.1) }
        s = s.replacing(/<attachment[^>]*>(?:<\/attachment>)?/) { _ in "" }
        s = s.replacing(/<a\s[^>]*>([\s\S]*?)<\/a>/) { String($0.output.1) }
        s = s.replacing(/<br\s*\/?>/) { _ in "\n" }
        s = s.replacing(/<\/(p|div|li|h[1-6]|tr|blockquote)>/) { _ in "\n" }
        s = s.replacing(/<li[^>]*>/) { _ in "- " }
        s = s.replacing(/<[^>]+>/) { _ in "" }
        s = decode(s)
        let lines = s.split(separator: "\n", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        var out: [String] = []
        for line in lines where !(line.isEmpty && (out.last?.isEmpty ?? true)) { out.append(line) }
        while out.last?.isEmpty == true { out.removeLast() }
        return out.joined(separator: "\n")
    }

    static func decode(_ text: String) -> String {
        var s = text
        s = s.replacing(/&#(\d+);/) { m in Int(m.output.1).flatMap(UnicodeScalar.init).map { String(Character($0)) } ?? "" }
        s = s.replacing(/&#x([0-9a-fA-F]+);/) { m in Int(m.output.1, radix: 16).flatMap(UnicodeScalar.init).map { String(Character($0)) } ?? "" }
        for (entity, char) in [("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"), ("&amp;", "&")] {
            s = s.replacingOccurrences(of: entity, with: char)
        }
        return s
    }

    /// What you typed, as HTML Teams shows as you wrote it: escaped, lines kept.
    static func html(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "\n", with: "<br>")
    }
}
