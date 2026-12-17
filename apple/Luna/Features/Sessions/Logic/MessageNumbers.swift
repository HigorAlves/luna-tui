import Foundation

/// The numbers of the user's prompts in a session (#M1, #M2…), counted in thread order: what
/// the prompt rail, Sent messages, Copy reference and `#M` in the composer name.
enum MessageNumbers {
    nonisolated static func numbers(_ messages: [AgentMessage]) -> [UUID: Int] {
        var out: [UUID: Int] = [:]
        var n = 0
        for m in messages where m.role == .user && m.waiting == nil {
            n += 1
            out[m.id] = n
        }
        return out
    }

    nonisolated static func label(_ n: Int) -> String { "#M\(n)" }

    nonisolated static func reference(_ token: String) -> Int? {
        guard token.hasPrefix("#M"), let n = Int(token.dropFirst(2)), n > 0 else { return nil }
        return n
    }
}
