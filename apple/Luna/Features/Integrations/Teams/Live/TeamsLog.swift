import Foundation
import LunaCore
import Observation
import AppKit


/// What Luna's log may say of a Teams failure: the kind, Graph's call names
/// (ids already cut by `TeamsClient.name`), status codes and Microsoft's
/// AADSTS codes. Emails, anything quoted and anything after a long run of
/// words are cut: Microsoft's sign-in errors can name the account or the
/// organization, and the model's errors could quote what it was given.
enum TeamsLog {
    static func words(_ error: Error) -> String {
        let kind: String = switch error {
        case TeamsError.signInNeeded: "sign-in"
        case TeamsError.forbidden: "403"
        case TeamsError.throttled: "429"
        case TeamsError.failed: "failed"
        case is TeamsNotFound: "404"
        case is TeamsAuthError: "sign-in"
        default: "error"
        }
        return "\(kind): \(scrub(error.localizedDescription))"
    }

    static func scrub(_ text: String) -> String {
        var s = text
        s = s.replacing(/[^\s'"(<]+@[^\s'")>]+/) { _ in "…" }
        // A quote opens after a space or a mark, never inside a word ("Microsoft's").
        s = s.replacing(/(^|[\s(\[:,=])'[^'\n]*'/) { "\($0.output.1)…" }
        s = s.replacing(/"[^"]*"|‘[^’]*’|“[^”]*”/) { _ in "…" }
        s = s.replacing(/https?:\/\/\S+/) { _ in "…" }
        if s.count > 160 { s = String(s.prefix(160)) + "…" }
        return s
    }
}

/// Counts the 429s (and 503s) a read met, even those waited out inline.
final class TeamsThrottleLog: @unchecked Sendable {
    private let lock = NSLock()
    private var hits = 0
    func hit() { lock.withLock { hits += 1 } }
    var count: Int { lock.withLock { hits } }
}
