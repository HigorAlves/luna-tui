import Foundation

/// The credential a request carries, and how to get a fresh one after a 401 (tried once).
public struct AuthProvider: Sendable {
    public let headerName: String
    private let format: @Sendable (String) -> String
    private let token: @Sendable () async throws -> String
    private let renew: (@Sendable () async throws -> String)?

    public init(headerName: String = "Authorization", format: @escaping @Sendable (String) -> String = { "Bearer \($0)" },
                token: @escaping @Sendable () async throws -> String, renew: (@Sendable () async throws -> String)? = nil) {
        self.headerName = headerName
        self.format = format
        self.token = token
        self.renew = renew
    }

    public static func bearer(token: @escaping @Sendable () async throws -> String,
                              renew: (@Sendable () async throws -> String)? = nil) -> AuthProvider {
        AuthProvider(token: token, renew: renew)
    }

    func current() async throws -> String { try await token() }
    func renewed() async throws -> String? { try await renew?() }
    func header(for token: String) -> String { format(token) }
}
