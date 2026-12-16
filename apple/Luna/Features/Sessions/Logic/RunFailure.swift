import Foundation

/// A failed turn, read from the CLI's own words (Labs: Session tools): what kind it was, what
/// the card says and offers, and whether it is tried again by itself. Only an overloaded API or
/// a dropped connection is, five times at 4, 8, 16, 30 and 60 s, and only a turn that had done
/// nothing yet: no reply begun, no tool run. The message is never lost.
enum RunFailure {
    enum Kind: Equatable, Sendable { case overloaded, rateLimited, network, signedOut, refused, other }
    enum Offer: Equatable, Sendable { case tryNow, stopTrying, signIn, copyDetails }

    nonisolated static let delays: [TimeInterval] = [4, 8, 16, 30, 60]
    nonisolated static let kept = "Your message is kept."

    nonisolated static func kind(_ text: String) -> Kind {
        let t = text.lowercased()
        func any(_ words: [String]) -> Bool { words.contains { t.contains($0) } }
        if any(["401", "unauthorized", "invalid api key", "/login", "not logged in", "authentication_error",
                "authentication failed", "oauth token has expired"]) { return .signedOut }
        if any(["529", "overloaded"]) { return .overloaded }
        if any(["429", "rate limit", "rate_limit", "too many requests"]) { return .rateLimited }
        if any(["connection error", "connection refused", "connection reset", "network", "timed out", "timeout",
                "disconnected", "econnreset", "enotfound", "offline", "could not resolve", "socket hang up"]) { return .network }
        if any(["usage policy", "refused", "violate", "blocked by"]) { return .refused }
        return .other
    }

    nonisolated static func retries(_ kind: Kind) -> Bool { kind == .overloaded || kind == .network }

    /// How long before try `attempt` (1…5); nil once the tries are spent.
    nonisolated static func delay(attempt: Int) -> TimeInterval? {
        delays.indices.contains(attempt - 1) ? delays[attempt - 1] : nil
    }

    /// The card's buttons: Stop trying only while a try is on its way.
    nonisolated static func offers(_ kind: Kind, trying: Bool) -> [Offer] {
        switch kind {
        case .overloaded, .network: trying ? [.tryNow, .stopTrying, .copyDetails] : [.tryNow, .copyDetails]
        case .rateLimited: [.tryNow, .copyDetails]
        case .signedOut: [.signIn, .copyDetails]
        case .refused, .other: [.copyDetails]
        }
    }

    nonisolated static func title(_ kind: Kind, agent: String, vendor: String?) -> String {
        switch kind {
        case .overloaded, .network: "\(agent) couldn't reach \(vendor ?? "its model")"
        case .rateLimited: "\(agent) hit a rate limit"
        case .signedOut: "\(agent) isn't signed in"
        case .refused: "\(agent) refused the turn"
        case .other: "The turn stopped"
        }
    }

    nonisolated static func detail(_ kind: Kind, text: String) -> String {
        switch kind {
        case .overloaded: return "Overloaded (529)."
        case .network: return "The connection dropped."
        case .rateLimited: return "Too many requests for now."
        case .signedOut: return "Sign in again to go on."
        case .refused, .other:
            let line = ThoughtRow.firstLine(text)
            return line.count > 200 ? String(line.prefix(200)) + "…" : line
        }
    }

    nonisolated static func countdown(attempt: Int, seconds: Int) -> String {
        "Trying again in \(seconds) s, attempt \(attempt) of \(delays.count)"
    }

    /// The last prompt sent had nothing come of it yet: no reply begun, no tool run.
    nonisolated static func canRetry(_ messages: [AgentMessage]) -> Bool {
        let sent = messages.filter { $0.waiting == nil }
        guard let last = sent.lastIndex(where: { $0.role == .user }) else { return false }
        return !sent[(last + 1)...].contains { $0.role == .assistant || $0.role == .tool }
    }
}

/// A failed turn's quiet retries: which try comes next, and when (nil: none on its way).
struct RunRetry: Equatable, Sendable {
    var attempt: Int
    var at: Date?
}
