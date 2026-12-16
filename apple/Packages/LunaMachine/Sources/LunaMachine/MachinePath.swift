import Foundation

/// A route's path, each part encoded on its own: an id that holds a "/" (a repository's) is still one part.
public struct MachinePath: Equatable, Sendable {
    /// As it is sent: "/budgets/repo/github.com%2Facme%2Fapp".
    public let encoded: String
    /// A part that is empty, "." or ".." would lead to another route: it isn't sent.
    public let isUsable: Bool

    public init(_ parts: String...) { self.init(parts) }

    public init(_ parts: [String]) {
        encoded = parts.map { "/" + ($0.addingPercentEncoding(withAllowedCharacters: Self.allowed) ?? "") }.joined()
        isUsable = !parts.isEmpty && parts.allSatisfy { !["", ".", ".."].contains($0) }
    }

    /// The same path, further down.
    public func appending(_ parts: String...) -> MachinePath {
        MachinePath(encoded: encoded + MachinePath(parts).encoded, isUsable: isUsable && MachinePath(parts).isUsable)
    }

    /// A repository as a route's `{owner}/{name}`: "owner/name", or "host/owner/name" less its host
    /// (a query's, `host`). Anything else is no usable path.
    public func appending(repo: String) -> MachinePath {
        let parts = repo.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2 || parts.count == 3 else { return MachinePath(encoded: encoded, isUsable: false) }
        return appending(parts[parts.count - 2], parts[parts.count - 1])
    }

    private init(encoded: String, isUsable: Bool) {
        self.encoded = encoded
        self.isUsable = isUsable
    }

    private static let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/;"))
}

/// What a request asks of the machine beside its body (the contract's "Concurrency" and "Idempotency").
public struct RequestConditions: Equatable, Sendable {
    /// The `seq` (or a settings area's `rev`) the edit was made on.
    public var ifMatch: Int?
    /// The request's own name, the same across its retries: 1 to 200 characters.
    public var idempotencyKey: String?
    /// Written through a session's tool (`X-Luna-By`): the fields are a session's until a person edits or approves them.
    public var bySession = false

    public init(ifMatch: Int? = nil, idempotencyKey: String? = nil, bySession: Bool = false) {
        self.bySession = bySession
        self.ifMatch = ifMatch
        self.idempotencyKey = idempotencyKey
    }

    public static let none = RequestConditions()
    public static func ifMatch(_ seq: Int) -> RequestConditions { RequestConditions(ifMatch: seq) }
    /// The same, by a session's tool.
    public static func ifMatch(_ seq: Int, bySession: Bool) -> RequestConditions { RequestConditions(ifMatch: seq, bySession: bySession) }
    public static func key(_ key: String) -> RequestConditions { RequestConditions(idempotencyKey: key) }

    /// Nil when the key can't be sent.
    var headers: [String: String]? {
        var headers: [String: String] = [:]
        if let ifMatch { headers["If-Match"] = String(ifMatch) }
        if bySession { headers["X-Luna-By"] = "session" }
        if let idempotencyKey {
            guard (1...200).contains(idempotencyKey.count), idempotencyKey.unicodeScalars.allSatisfy({ $0.isASCII && $0.value >= 0x21 && $0.value != 0x7F }) else { return nil }
            headers["Idempotency-Key"] = idempotencyKey
        }
        return headers
    }
}
