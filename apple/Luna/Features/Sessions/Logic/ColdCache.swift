import Foundation

/// Compact first, when it pays (GxComposer.dc.html, pin 27), pure: on ↩ in a Claude Code session that
/// rests, once the prompt cache has gone cold and the context holds more than half its window, the
/// next message would re-read the whole context at the uncached price; compacting first sends a
/// summary instead. Codex and Apple's runner report no cache window, so they are never asked.
///
/// Facts read: the session's `contextUsed` / `contextWindow` (what the context meter shows) and when its
/// last turn ended (`AgentSession.turnEndedAt`, else its last activity). Claude's prompt cache lives
/// five minutes; a compaction keeps about a tenth of the context (the study's 380K → 40K).
enum ColdCache {
    /// Claude's prompt cache lives this long after the turn that wrote it.
    nonisolated static let cacheLife: TimeInterval = 5 * 60
    /// Past this share of the window, re-reading it uncached costs enough to ask.
    nonisolated static let contextShare = 0.5
    /// What a compaction leaves of the context, roughly.
    nonisolated static let compactedShare = 0.1

    struct Ask: Equatable, Sendable {
        let minutes: Int
        let tokens: Int
        let compacted: Int
    }

    nonisolated static func ask(kind: AgentKind, idle: Bool, lastTurnEnded: Date?, now: Date, used: Int?, window: Int?) -> Ask? {
        guard kind == .claudeCode, idle, let lastTurnEnded, let used, let window, window > 0 else { return nil }
        let quiet = now.timeIntervalSince(lastTurnEnded)
        guard quiet >= cacheLife, Double(used) >= Double(window) * contextShare else { return nil }
        return Ask(minutes: Int(quiet / 60), tokens: used, compacted: Int((Double(used) * compactedShare).rounded()))
    }

    nonisolated static func title(_ ask: Ask) -> String { "This session has been quiet for \(ask.minutes) min" }

    nonisolated static func detail(_ ask: Ask) -> String {
        "The prompt cache has expired, so this message re-reads \(count(ask.tokens)) tokens. Compacting first sends about \(count(ask.compacted))."
    }

    /// 380K, 1.2M, 950.
    nonisolated static func count(_ n: Int) -> String {
        if n >= 1_000_000 {
            let m = (Double(n) / 1_000_000 * 10).rounded() / 10
            return (m == m.rounded() ? String(Int(m)) : String(m)) + "M"
        }
        if n >= 1000 { return "\(Int((Double(n) / 1000).rounded()))K" }
        return "\(n)"
    }
}
