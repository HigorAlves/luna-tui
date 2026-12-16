import Foundation
import Observation
import os
import LunaRuntime

/// Whether Claude Code and Codex are signed in, for the chat on a
/// subscription. Asked of the CLIs as Luna starts, as Settings → Assistant
/// opens and as the chat comes into view (when older than a few minutes);
/// never polled. Only whether, and the plan's name: never a token, never an
/// email.
@MainActor
@Observable
final class AssistantSignIn {
    static let shared = AssistantSignIn()

    enum Status: Equatable, Sendable {
        case unknown, notInstalled, signedOut
        case signedIn(plan: String)

        var isSignedIn: Bool { if case .signedIn = self { true } else { false } }
    }

    private(set) var status: [AssistantProvider: Status] = [:]
    @ObservationIgnored private var asked: Date?
    @ObservationIgnored private var asking: Task<Void, Never>?

    var signedIn: Set<AssistantProvider> { Set(status.filter { $0.value.isSignedIn }.keys) }

    /// Who can answer now, by the access each has: its key, or its CLI's sign-in.
    nonisolated static func ready(accounts: AssistantAccounts, hasKey: (AssistantProvider) -> Bool,
                                  signedIn: Set<AssistantProvider>) -> Set<AssistantProvider> {
        Set(AssistantProvider.allCases.filter { provider in
            switch accounts[provider] {
            case .apiKey: return hasKey(provider)
            case .subscription:
                #if APPSTORE
                return false
                #else
                return signedIn.contains(provider)
                #endif
            }
        })
    }

    // MARK: - What the CLIs say

    /// `claude auth status`'s JSON.
    nonisolated static func claude(status json: String) -> Status {
        guard let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              object["loggedIn"] as? Bool == true else { return .signedOut }
        if let plan = object["subscriptionType"] as? String, !plan.isEmpty { return .signedIn(plan: "Claude " + plan.capitalized) }
        return .signedIn(plan: object["authMethod"] as? String == "claude.ai" ? "Claude" : "API key")
    }

    /// `~/.codex/auth.json`: its mode, and whether a credential is there. Nothing of it is kept.
    nonisolated static func codex(auth data: Data?) -> Status {
        guard let data, let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return .signedOut }
        if object["tokens"] is [String: Any] { return .signedIn(plan: object["auth_mode"] as? String == "chatgpt" ? "ChatGPT" : "Codex") }
        if let key = object["OPENAI_API_KEY"] as? String, !key.isEmpty { return .signedIn(plan: "API key") }
        return .signedOut
    }

    // MARK: - Asking

    /// Asks again when the last answer is older than `maxAge`.
    func refresh(maxAge: TimeInterval = 300) {
        guard !HookServer.isTestHost, asking == nil, Date().timeIntervalSince(asked ?? .distantPast) > maxAge else { return }
        #if !APPSTORE
        asking = Task { [weak self] in
            async let claude = Self.askClaude()
            async let codex = Self.askCodex()
            let found = await [AssistantProvider.claude: claude, .codex: codex]
            self?.status = found
            self?.asked = Date()
            self?.asking = nil
        }
        #endif
    }

    #if !APPSTORE
    /// Where each CLI was found, kept: finding it starts a login shell (about half a
    /// second of the user's shell setup, twice per ask), and the chat asks every time it
    /// comes into view once the last answer is five minutes old. A CLI not found is asked
    /// for again next time, so installing it is noticed.
    nonisolated private static let found = OSAllocatedUnfairLock<[String: (url: URL, path: String?)]>(initialState: [:])

    nonisolated private static func locate(_ kind: AgentKind) async -> (url: URL?, path: String?) {
        if let hit = found.withLock({ $0[kind.tool] }), FileManager.default.isExecutableFile(atPath: hit.url.path) {
            return (hit.url, hit.path)
        }
        let hit = await LoginShell.locate(kind.tool, fallbacks: kind.fallbacks)
        if let url = hit.url { found.withLock { $0[kind.tool] = (url, hit.path) } }
        return hit
    }

    nonisolated private static func askClaude() async -> Status {
        let found = await locate(.claudeCode)
        guard let url = found.url else { return .notInstalled }
        guard let out = await LoginShell.run(url, ["auth", "status"], path: found.path, timeout: 10) else { return .signedOut }
        return claude(status: out.stdout)
    }

    nonisolated private static func askCodex() async -> Status {
        let found = await locate(.codex)
        guard found.url != nil else { return .notInstalled }
        let home = ProcessInfo.processInfo.environment["CODEX_HOME"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
        return codex(auth: try? Data(contentsOf: home.appendingPathComponent("auth.json")))
    }
    #endif
}
