import Foundation
import Observation
import LunaRuntime

/// The models each agent's installed CLI offers, for the pickers that have
/// no session behind them (the board's card and sheets, the hero). A
/// session's own report fills it; failing that, one probe per launch of
/// Luna asks Claude Code without a prompt (`ClaudeCatalogProbe`). The
/// built-in list stands in until either has answered.
@MainActor
@Observable
final class AgentCatalog {
    static let shared = AgentCatalog()

    private var reported: [AgentKind: [AgentModel]] = [:]
    @ObservationIgnored private var probed = false

    func models(for kind: AgentKind) -> [AgentModel] {
        reported[kind] ?? kind.builtInModels
    }

    func learn(_ models: [AgentModel], for kind: AgentKind) {
        guard !models.isEmpty, reported[kind] != models else { return }
        reported[kind] = models
    }

    /// Asks Claude Code once, unless a session already said; never in the test host.
    func probeIfNeeded() {
        guard !probed, reported[.claudeCode] == nil, !HookServer.isTestHost else { return }
        probed = true
        Task.detached(priority: .utility) {
            guard let models = await ClaudeCatalogProbe.run() else { return }
            await MainActor.run { self.learn(models, for: .claudeCode) }
        }
    }
}

/// `claude -p` started only to answer `initialize`: no prompt, no inference,
/// no session kept, no hook, no MCP server, in a temporary folder; 15 s and
/// 1 MiB at most (PandaCode's discovery).
enum ClaudeCatalogProbe {
    static let arguments = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                            "--no-session-persistence", "--strict-mcp-config", "--mcp-config", #"{"mcpServers":{}}"#,
                            "--settings", #"{"disableAllHooks":true}"#]

    static func run() async -> [AgentModel]? {
        let found = await LoginShell.locate(AgentKind.claudeCode.tool, fallbacks: AgentKind.claudeCode.fallbacks)
        guard let url = found.url else { return nil }
        let process = LineProcess(executable: url, arguments: arguments, cwd: FileManager.default.temporaryDirectory,
                                  environment: ["PATH": found.path ?? "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin", "CI": "1",
                                                "CLAUDECODE": "", "CLAUDE_CODE_ENTRYPOINT": ""])
        guard (try? process.run()) != nil else { return nil }
        defer { process.stop() }
        process.write(line: ClaudeFrames.initialize(id: "luna-probe").line)
        return await withTaskGroup(of: [AgentModel]?.self) { group in
            group.addTask {
                var read = 0
                for await line in process.lines {
                    read += line.utf8.count
                    if read > 1 << 20 { return nil }
                    if let models = models(fromLine: line) { return models }
                }
                return nil
            }
            group.addTask { try? await Task.sleep(for: .seconds(15)); return nil }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    /// The models in `initialize`'s answer; nil for any other line.
    static func models(fromLine line: String) -> [AgentModel]? {
        guard let json = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
              json["type"] as? String == "control_response",
              let response = json["response"] as? [String: Any], response["subtype"] as? String == "success" else { return nil }
        return ClaudeProtocol.models((response["response"] as? [String: Any])?["models"])
    }
}
