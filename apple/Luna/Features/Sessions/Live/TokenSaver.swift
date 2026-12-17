import Foundation

/// PandaCode's token saver (token-saver.ts), word for word but the name:
/// per-session guidance that makes the agent spend fewer tokens. Prompt
/// text only, folded into an outgoing message when it changes, on the first
/// message, and every `remindEvery` after; every harness gets it. Caveman
/// Full is caveman-micro (MIT), Lite and Ultra follow Caveman's own rules.
/// PandaCode's RTK pack is left out: it relied on an outside tool.
enum TokenSaver {
    enum Pack: String, CaseIterable, Codable, Sendable {
        case caveman, leanCode = "lean-code", quietTools = "quiet-tools"

        var title: String {
            switch self {
            case .caveman: "Caveman"
            case .leanCode: "Lean code"
            case .quietTools: "Quiet tools"
            }
        }

        var summary: String {
            switch self {
            case .caveman: "Terse replies: answer first, no filler, every technical fact kept. Saves 15–65% of replies."
            case .leanCode: "Least code that works: reuse what exists, no speculative extras, diffs not whole files. Saves ~20–40% of code output (est.)."
            case .quietTools: "Targeted searches, line ranges, quiet flags, no re-reading files. Saves ~20–50% of tool input (est.)."
            }
        }
    }

    enum Level: String, CaseIterable, Codable, Sendable {
        case lite, full, ultra
        var label: String { rawValue.capitalized }
    }

    /// A session's packs and what was last said of them.
    struct State: Codable, Equatable, Sendable {
        var packs: [Pack] = []
        var level: Level = .full
        var sentKey = ""
        var turns = 0

        /// The block to append to an outgoing message, or "" when nothing needs saying.
        mutating func context() -> String {
            let active = TokenSaver.active(packs)
            let key = active.isEmpty ? "" : active.map(\.rawValue).joined(separator: ",") + ":" + level.rawValue
            let next = turns + 1
            let changed = key != sentKey
            let due = !key.isEmpty && (changed || next >= TokenSaver.remindEvery)
            sentKey = key
            turns = due || changed ? 0 : next
            guard changed || due else { return "" }
            return "\n\n" + TokenSaver.guidance(packs, level: level)
        }
    }

    /// Guidance is restated this many messages after it was last sent.
    static let remindEvery = 8
    static let header = "Response style (Luna token saver"

    static func active(_ packs: [Pack]) -> [Pack] {
        Pack.allCases.filter { packs.contains($0) }
    }

    static func guidance(_ packs: [Pack], level: Level) -> String {
        let active = active(packs)
        guard !active.isEmpty else { return "\(header)): off. Answer in your normal style again." }
        var lines = active.map { $0 == .caveman ? caveman[level] ?? "" : texts[$0] ?? "" }
        if active.contains(.caveman) { lines.append(exceptions) }
        return "\(header), applies to this whole thread until changed; reader pays per token):\n" + lines.joined(separator: "\n\n")
    }

    /// The share of tokens saved, for the meter: savings compound, they don't add.
    static func estimate(_ packs: [Pack], level: Level) -> Int {
        let share: [Pack: Double] = [.caveman: level == .lite ? 0.12 : level == .full ? 0.25 : 0.35, .leanCode: 0.12, .quietTools: 0.15]
        let kept = active(packs).reduce(1.0) { $0 * (1 - (share[$1] ?? 0)) }
        return Int(((1 - kept) * 100).rounded())
    }

    /// "Start new threads like this": the packs a new session starts with.
    static let defaultsKey = "agents.tokenSaver.defaults"
    static func savedDefaults(_ defaults: UserDefaults? = HookServer.isTestHost ? nil : .standard) -> State {
        guard let data = defaults?.data(forKey: defaultsKey), let s = try? JSONDecoder().decode(State.self, from: data) else { return State() }
        return State(packs: s.packs, level: s.level)
    }
    static func save(defaults state: State?, to defaults: UserDefaults? = HookServer.isTestHost ? nil : .standard) {
        guard let state else { defaults?.removeObject(forKey: defaultsKey); return }
        defaults?.set(try? JSONEncoder().encode(State(packs: state.packs, level: state.level)), forKey: defaultsKey)
    }

    private static let caveman: [Level: String] = [
        .lite: "Answer first. No greeting, preamble, recap, or offers of further help. Short sentences in normal grammar. Keep every technical detail, path, number and error exact.",
        .full: """
            Respond like smart caveman. Cut all filler, keep technical substance.
            - Drop articles (a, an, the), filler (just, really, basically, actually).
            - Drop pleasantries (sure, certainly, happy to).
            - No hedging. Fragments fine. Short synonyms.
            - Technical terms stay exact. Code blocks unchanged.
            - Pattern: [thing] [action] [reason]. [next step].
            """,
        .ultra: """
            Telegraphic. Answer first, then reason, then next step. Drop articles, connectives and pleasantries.
            - One point per line; lists over prose. Code, diffs and commands over explanation.
            - No text between routine tool calls; one line per phase, one result line at the end.
            - Never drop not/never/no/only. Code, paths, numbers and errors stay verbatim.
            """,
    ]
    private static let exceptions = "Use plain full sentences for security warnings, irreversible actions, ordered steps, questions to the user, and anything written to files, commits, PRs or docs."
    private static let texts: [Pack: String] = [
        .leanCode: "Write the least code that fully solves the task. Reuse existing helpers, the standard library and platform features before adding code or dependencies. No speculative abstractions, options or unrequested features. No new comments or docs unless asked. In chat, show changed lines with minimal context, not whole files.",
        .quietTools: "Keep tool output small. Search with targeted patterns (rg -n pattern path, rg -l) instead of listing or dumping trees. Read only the line ranges you need; do not re-read a file you already read unless it changed. Use quiet flags (git --no-pager, -q, --silent) and cap long output with head or tail. Run the tests closest to the change before the full suite.",
    ]
}
