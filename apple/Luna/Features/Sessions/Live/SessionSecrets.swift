import Foundation
import LunaCore

/// A session's secrets (Labs: Session tools): what the user gave one session
/// on its agent's `secret_request`. Each is its own Keychain item,
/// `session-secret.<session>.<name>` (Luna's service, this Mac only), read
/// at each of that session's spawns into that child's environment alone,
/// and removed when the session closes. Never a tool reply, a log line,
/// argv or a file; the test host's store is memory only.
final class SessionSecrets: @unchecked Sendable {
    static let shared = SessionSecrets(store: .shared)

    private let store: KeychainStore

    init(store: KeychainStore) { self.store = store }

    nonisolated static func item(session: UUID, name: String) -> String { "session-secret.\(session.uuidString).\(name)" }

    func give(_ value: String, name: String, session: UUID) {
        store.set(Self.item(session: session, name: name), value: value)
    }

    /// What a spawn of `session` gets: each name still kept, with its value.
    func environment(for session: UUID, names: [String]) -> [String: String] {
        var env: [String: String] = [:]
        for name in names {
            if let value = store.get(Self.item(session: session, name: name)), !value.isEmpty { env[name] = value }
        }
        return env
    }

    func removeAll(session: UUID, names: [String]) {
        for name in names { store.remove(Self.item(session: session, name: name)) }
    }
}
