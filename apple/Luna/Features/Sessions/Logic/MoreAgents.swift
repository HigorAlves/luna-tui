import Foundation
import LunaRuntime

/// Agent CLIs beyond Claude Code and Codex (Labs: Session tools), pure:
/// OpenCode runs in Luna once installed; the others are listed, not
/// installed or not yet in Luna, each a later slice. Whether one is
/// installed is asked of the login shell when the composer shows, never polled.
enum MoreAgents {
    struct Entry: Equatable, Sendable {
        let name: String
        let tool: String
        /// The session kind it runs as in Luna; nil until it can.
        let kind: AgentKind?
    }

    static let all: [Entry] = [
        Entry(name: "OpenCode", tool: "opencode", kind: .opencode),
        Entry(name: "Cursor CLI", tool: "cursor-agent", kind: nil),
        Entry(name: "Gemini CLI", tool: "gemini", kind: nil),
        Entry(name: "GitHub Copilot CLI", tool: "copilot", kind: nil),
    ]

    /// Under the harness switch: what else there is, and why it isn't offered.
    static func line(installed: Set<String>) -> String {
        let words = all.compactMap { e -> String? in
            if e.kind != nil, installed.contains(e.tool) { return nil }
            return e.kind == nil ? "\(e.name) (not in Luna yet)" : "\(e.name) (not installed)"
        }
        return words.isEmpty ? "" : "Also: " + words.joined(separator: ", ") + "."
    }
}

/// Which of `MoreAgents` this Mac has, asked of the login shell when the
/// composer shows (once a minute at most), never in the test host.
@MainActor
@Observable
final class AgentInstalls {
    static let shared = AgentInstalls()
    private(set) var installed: Set<String> = []
    @ObservationIgnored private var askedAt: Date?

    var opencode: Bool { installed.contains("opencode") }

    func refresh() async {
        guard !HookServer.isTestHost, askedAt.map({ Date().timeIntervalSince($0) > 60 }) ?? true else { return }
        askedAt = Date()
        var found: Set<String> = []
        for e in MoreAgents.all where e.kind != nil {
            if await LoginShell.locate(e.tool, fallbacks: e.kind?.fallbacks ?? []).url != nil { found.insert(e.tool) }
        }
        installed = found
    }
}
