import Foundation
import LunaNetworking

/// The Add key sheet's Test: one authenticated call to the provider's
/// cheapest endpoint, listing one model, to see the key is accepted. Only
/// from the user's click, never in the test host, over an ephemeral session
/// (no cookies, no cache). Nothing of the answer is kept.
///
/// - Anthropic: `GET https://api.anthropic.com/v1/models?limit=1` with
///   `x-api-key` and `anthropic-version` (the Models API, checked against
///   platform.claude.com/docs/en/api/models/list, Nov 2026).
/// - OpenAI: `GET https://api.openai.com/v1/models` with `Authorization:
///   Bearer` (developers.openai.com's models list, Nov 2026).
enum HarnessKeyCheck {
    /// A request and its answer; tests hand in their own.
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    enum Verdict: Equatable, Sendable {
        case works
        /// The provider refused it, in its words.
        case refused(String)
        /// It couldn't be asked: offline, a timeout.
        case unreachable(String)

        /// Under the field.
        var line: String {
            switch self {
            case .works: "The key works."
            case .refused(let why): why
            case .unreachable(let why): "Couldn't reach the provider: \(why)"
            }
        }
    }

    /// The same version `ClaudeService` sends.
    static let anthropicVersion = "2023-06-01"

    static func request(_ provider: AssistantProvider, key: String) -> URLRequest {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        switch provider {
        case .claude:
            var r = URLRequest(url: URL(string: "https://api.anthropic.com/v1/models?limit=1")!, timeoutInterval: 15)
            r.httpMethod = "GET"
            r.setValue(key, forHTTPHeaderField: "x-api-key")
            r.setValue(anthropicVersion, forHTTPHeaderField: "anthropic-version")
            return r
        case .codex:
            var r = URLRequest(url: URL(string: "https://api.openai.com/v1/models")!, timeoutInterval: 15)
            r.httpMethod = "GET"
            r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            return r
        }
    }

    /// What the answer means: a 2xx works; anything else is refused in the
    /// provider's own `error.message` (both send one), else its status.
    static func verdict(status: Int, body: Data, provider: AssistantProvider) -> Verdict {
        if (200..<300).contains(status) { return .works }
        let message = (try? JSONSerialization.jsonObject(with: body) as? [String: Any])
            .flatMap { $0["error"] as? [String: Any] }
            .flatMap { $0["message"] as? String }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let message, !message.isEmpty { return .refused("\(provider.keyVendor) says: \(message)") }
        return .refused("\(provider.keyVendor) refused the key (HTTP \(status)).")
    }

    /// Why a key can't be right before asking anyone, or nil.
    static func shapeProblem(_ key: String, provider: AssistantProvider) -> String? {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if key.isEmpty { return "Paste a key first." }
        if key.contains(where: \.isWhitespace) { return "A key has no spaces in it." }
        switch provider {
        case .claude where !key.hasPrefix("sk-ant-"): return "An Anthropic key starts with sk-ant-."
        case .codex where !key.hasPrefix("sk-"): return "An OpenAI key starts with sk-."
        default: return nil
        }
    }

    static func check(_ key: String, provider: AssistantProvider, transport: Transport = live) async -> Verdict {
        if let problem = shapeProblem(key, provider: provider) { return .refused(problem) }
        do {
            let (data, response) = try await transport(request(provider, key: key))
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            return verdict(status: status, body: data, provider: provider)
        } catch {
            return .unreachable(error.localizedDescription)
        }
    }

    /// The real call: never from the test host, which runs as Luna.app.
    static let live: Transport = { request in
        guard !HookServer.isTestHost else { throw URLError(.notConnectedToInternet) }
        return try await URLSessionTransport().send(request)
    }
}
