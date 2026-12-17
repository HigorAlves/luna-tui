import Foundation

// Settings, credentials and capabilities (contract: "Settings and credentials", "Capabilities and
// health"). Shared by every domain's hand-over, so its calls are here too.

extension MachineClient {
    public enum SettingsPaths {
        public static let capabilities = MachinePath("capabilities")
        public static func area(_ area: MachineSettingsArea.Name) -> MachinePath { MachinePath("settings", area.rawValue) }
        public static let credentials = MachinePath("settings", "credentials")
        public static func credential(_ id: String) -> MachinePath { MachinePath("settings", "credentials", id) }
        public static func test(_ id: String) -> MachinePath { MachinePath("settings", "credentials", id, "test") }
    }

    public func capabilities() async throws -> MachineCapabilities { try await send("GET", SettingsPaths.capabilities) }

    public func settings(_ area: MachineSettingsArea.Name) async throws -> MachineSettingsArea { try await send("GET", SettingsPaths.area(area)) }

    /// 409 `stale_rev` when the area changed after `rev`.
    public func patch(_ area: MachineSettingsArea.Name, _ patch: MachineSettingsPatch, rev: Int) async throws -> MachineSettingsArea {
        try await send("PATCH", SettingsPaths.area(area), body: patch, .ifMatch(rev), wait: Self.writeTimeout)
    }

    public func credentials() async throws -> [MachineCredential] {
        let answer: Credentials = try await send("GET", SettingsPaths.credentials)
        return answer.credentials
    }

    public func addCredential(_ secret: MachineCredentialSecret) async throws -> MachineCredential {
        try await send("POST", SettingsPaths.credentials, body: secret, accept: [201], wait: Self.writeTimeout)
    }

    public func replaceCredential(_ id: String, with secret: MachineCredentialSecret) async throws -> MachineCredential {
        try await send("PUT", SettingsPaths.credential(id), body: secret, accept: [200, 201], wait: Self.writeTimeout)
    }

    public func deleteCredential(_ id: String) async throws { try await perform("DELETE", SettingsPaths.credential(id), wait: Self.writeTimeout) }

    /// Whether the service takes it. 409 `identity_taken` and `no_secret` are refusals; a service that
    /// refused or wasn't reached is an answer.
    public func testCredential(_ id: String) async throws -> MachineCredentialTest {
        try await send("POST", SettingsPaths.test(id), body: [String: String](), wait: Self.writeTimeout)
    }

    private struct Credentials: Decodable {
        let credentials: [MachineCredential]
        enum CodingKeys: String, CodingKey { case credentials }
        init(from decoder: Decoder) throws { credentials = try decoder.container(keyedBy: CodingKeys.self).list(.credentials) }
    }
}

/// What the machine can do, by area.
public struct MachineCapabilities: Decodable, Equatable, Sendable {
    public struct Area: Decodable, Equatable, Sendable, Identifiable {
        public let id: String
        public let enabled: Bool
        /// The Jira sites, Slack workspaces or GitHub accounts it has, as it names them.
        public let sites: [String]
        public let workspaces: [String]
        public let accounts: [String]

        enum CodingKeys: String, CodingKey { case id, enabled, sites, workspaces, accounts }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            enabled = c.lenient(.enabled) ?? false
            sites = c.list(Named.self, .sites).map(\.id)
            workspaces = c.list(Named.self, .workspaces).map(\.id)
            accounts = c.list(Named.self, .accounts).map(\.id)
        }
    }

    /// Plain text, or an object with an id.
    private struct Named: Decodable {
        let id: String
        private struct Object: Decodable { let id: String }
        init(from decoder: Decoder) throws {
            if let text = try? decoder.singleValueContainer().decode(String.self) { id = text } else { id = try Object(from: decoder).id }
        }
    }

    public let version: String?
    public let areas: [Area]
    public func area(_ id: String) -> Area? { areas.first { $0.id == id } }

    enum CodingKeys: String, CodingKey { case version, areas }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = c.lenient(.version)
        areas = c.list(.areas)
    }
}

/// One area's settings. Only the envelope is frozen: `values` are each domain's to read.
public struct MachineSettingsArea: Decodable, Equatable, Sendable {
    public enum Name: String, LenientEnum, CaseIterable { case github, jira, slack, tickets, planner, budgets, inbox, machine, docker, unknown }

    public let area: Name
    public let rev: Int
    /// Whether the area's loops and automatic writes run there.
    public let enabled: Bool
    public let values: [String: WireValue]
    /// Somebody said whether it runs. One nobody decided is off, whatever its rev (values alone move it), and a boot
    /// of the machine's may turn it on. A machine that doesn't say: nobody has at rev 0.
    public let isDecided: Bool
    /// `machine`'s structural settings, read-only: each takes a restart to change. Empty for the other areas.
    public let fixed: [MachineFixedSetting]

    enum CodingKeys: String, CodingKey { case area, rev, enabled, values, decided, fixed }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        area = c.lenient(.area) ?? .unknown
        rev = try c.decode(Int.self, forKey: .rev)
        // Never taken for off: that would let Luna's own loops run beside the machine's.
        enabled = try c.decode(Bool.self, forKey: .enabled)
        values = c.lenient(.values) ?? [:]
        isDecided = c.lenient(.decided) ?? (rev > 0)
        fixed = c.list(.fixed)
    }
}

/// A setting of the machine's that only a restart changes; a secret one has no value on the wire.
public struct MachineFixedSetting: Decodable, Equatable, Sendable, Identifiable {
    public let name: String
    public let value: String?
    public let restart: Bool
    public var id: String { name }

    enum CodingKeys: String, CodingKey { case name, value, restart }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        value = c.lenient(WireValue.self, .value).flatMap { v in v.string ?? v.number.map { $0.rounded() == $0 ? String(Int($0)) : String($0) } ?? v.bool.map { $0 ? "true" : "false" } }
        restart = c.lenient(.restart) ?? true
    }
}

/// A part of an area's values, or whether it is on.
public struct MachineSettingsPatch: Encodable, Equatable, Sendable {
    public var enabled: Bool?
    public var values: [String: WireValue]?
    public init(enabled: Bool? = nil, values: [String: WireValue]? = nil) {
        self.enabled = enabled
        self.values = values
    }
}

/// A credential the machine keeps. No answer of its holds a secret.
public struct MachineCredential: Decodable, Equatable, Sendable, Identifiable {
    public enum Kind: String, LenientEnum { case github, jira, slack, unknown }
    public enum Source: String, LenientEnum { case store, env, file, unknown }
    public struct Problem: Decodable, Equatable, Sendable {
        public enum Code: String, LenientEnum {
            case unauthorized, expired, missingScope = "missing_scope", unreachable, rateLimited = "rate_limited", identityTaken = "identity_taken", unknown
        }
        public let code: Code
        public let message: String

        enum CodingKeys: String, CodingKey { case code, message }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            code = c.lenient(.code) ?? .unknown
            message = c.lenient(.message) ?? ""
        }
    }

    /// Who it is, as its service says: the fields of its kind alone.
    public struct Identity: Decodable, Equatable, Sendable {
        /// github
        public let id, login: String?
        /// jira
        public let site, accountId, displayName, timeZone: String?
        /// slack
        public let teamId, teamName, userId, userName: String?

        enum CodingKeys: String, CodingKey { case id, login, site, accountId, displayName, timeZone, teamId, teamName, userId, userName }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = c.lenient(WireID.self, .id)?.text
            login = c.lenient(.login)
            site = c.lenient(.site)
            accountId = c.lenient(.accountId)
            displayName = c.lenient(.displayName)
            timeZone = c.lenient(.timeZone)
            teamId = c.lenient(.teamId)
            teamName = c.lenient(.teamName)
            userId = c.lenient(.userId)
            userName = c.lenient(.userName)
        }
    }

    public let id: String
    public let kind: Kind
    /// Whether a secret is stored.
    public let isSet: Bool
    /// Nil for a secret under 16 characters.
    public let last4: String?
    public let source: Source
    public let host: String?
    /// Nil until a test or a first call fills it.
    public let identity: Identity?
    public let scopes: [String]?
    public let updatedAt: String?
    public let problem: Problem?

    enum CodingKeys: String, CodingKey { case id, kind, set, last4, source, host, identity, scopes, updatedAt, problem }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = c.lenient(.kind) ?? .unknown
        isSet = c.lenient(.set) ?? false
        last4 = c.lenient(.last4)
        source = c.lenient(.source) ?? .unknown
        host = c.lenient(.host)
        identity = c.lenient(.identity)
        scopes = c.lenient(.scopes)
        updatedAt = c.lenient(.updatedAt)
        problem = c.lenient(.problem)
    }
}

/// What is handed over: written once, read back by no route. Nothing that prints it prints a secret.
public enum MachineCredentialSecret: Encodable, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    case github(host: String = "github.com", token: String)
    case jira(site: String, email: String, token: String, expiresAt: String? = nil, cloudId: String? = nil)
    case slack(userToken: String, appToken: String? = nil, botToken: String? = nil)

    public var kind: MachineCredential.Kind {
        switch self {
        case .github: .github
        case .jira: .jira
        case .slack: .slack
        }
    }

    public var description: String { "credential(\(kind.rawValue))" }
    public var debugDescription: String { description }
    public var customMirror: Swift.Mirror { Swift.Mirror(reflecting: description) }

    private enum CodingKeys: String, CodingKey { case kind, host, token, site, email, expiresAt, cloudId, userToken, appToken, botToken }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(kind.rawValue, forKey: .kind)
        switch self {
        case .github(let host, let token):
            try c.encode(host, forKey: .host)
            try c.encode(token, forKey: .token)
        case .jira(let site, let email, let token, let expiresAt, let cloudId):
            try c.encode(site, forKey: .site)
            try c.encode(email, forKey: .email)
            try c.encode(token, forKey: .token)
            try c.encodeIfPresent(expiresAt, forKey: .expiresAt)
            try c.encodeIfPresent(cloudId, forKey: .cloudId)
        case .slack(let user, let app, let bot):
            try c.encode(user, forKey: .userToken)
            try c.encodeIfPresent(app, forKey: .appToken)
            try c.encodeIfPresent(bot, forKey: .botToken)
        }
    }
}

/// What Test came to.
public struct MachineCredentialTest: Decodable, Equatable, Sendable {
    public let ok: Bool
    public let identity: MachineCredential.Identity?
    public let scopes: [String]?
    public let expiresAt: String?
    /// Not ok: why, by code and in words.
    public let error: MachineCredential.Problem.Code?
    public let message: String?

    enum CodingKeys: String, CodingKey { case ok, identity, scopes, expiresAt, error, message }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = try c.decode(Bool.self, forKey: .ok)
        identity = c.lenient(.identity)
        scopes = c.lenient(.scopes)
        expiresAt = c.lenient(.expiresAt)
        error = c.lenient(.error)
        message = c.lenient(.message)
    }
}
