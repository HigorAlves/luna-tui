import Foundation
import FoundationModels
import LunaRuntime

/// Acceptance criteria written from a task's description by Apple's
/// on-device model, on the user's press. With the user's say-so it may ask
/// Claude Code questions about the project, read only, in the project's
/// folder (`AskProjectTool`). Shown first, kept only when the user keeps them;
/// never in the test host.
@MainActor
enum AcceptanceWriter {
    @Generable
    struct Criteria {
        @Guide(description: "Three to eight acceptance criteria: each one short, concrete and checkable, saying what must be true when the task is done. No steps, no implementation advice.")
        var items: [String]
    }

    enum Failure: LocalizedError {
        case unavailable, tests, empty
        var errorDescription: String? {
            switch self {
            case .unavailable: "Generating needs Apple Intelligence on this Mac."
            case .tests: "No model in the test host."
            case .empty: "Write a description first: the criteria are drawn from it."
            }
        }
    }

    nonisolated static let instructions = """
    You write acceptance criteria for a task on a software team's board. Read the title and the description. \
    Write only what must be true for the task to count as done, each criterion testable by someone who did not write it. \
    Keep to what the description asks; do not invent features. When a tool to ask about the project is offered, \
    use it at most three times, only for facts the description leaves open (where something lives, how it works today, what tests exist).
    """

    /// The prompt: the title, the kind, the description, and what is there already.
    nonisolated static func prompt(for task: BoardTask) -> String {
        var parts = ["Title: \(task.title)", "Kind: \(task.kind.label)", "Description:\n\(task.brief)"]
        if !task.checklist.isEmpty { parts.append("Its subtasks, for context:\n" + task.checklist.map { "- \($0.text)" }.joined(separator: "\n")) }
        return parts.joined(separator: "\n\n")
    }

    /// Criteria, cleaned: trimmed, no list marks, no repeats, at most eight.
    nonisolated static func clean(_ items: [String]) -> [String] {
        var seen: Set<String> = [], out: [String] = []
        for raw in items {
            var t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            while let f = t.first, "-*•0123456789.)[] ".contains(f) { t.removeFirst() }
            t = t.trimmingCharacters(in: .whitespaces)
            guard !t.isEmpty, seen.insert(t.lowercased()).inserted else { continue }
            out.append(t)
        }
        return Array(out.prefix(8))
    }

    /// Writes the criteria. `folder` set: Apple's model may ask Claude Code about the project there;
    /// each question is told to `asked` as it goes.
    static func generate(for task: BoardTask, folder: URL?, asked: @escaping @MainActor (String) -> Void) async throws -> [String] {
        guard !HookServer.isTestHost else { throw Failure.tests }
        guard !task.brief.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Failure.empty }
        guard SystemLanguageModel.default.availability == .available else { throw Failure.unavailable }
        var tools: [any Tool] = []
        #if !APPSTORE
        if let folder { tools.append(AskProjectTool(folder: folder, asked: asked)) }
        #endif
        let session = LanguageModelSession(model: .default, tools: tools, instructions: instructions)
        do {
            let reply = try await session.respond(to: prompt(for: task), generating: Criteria.self)
            return clean(reply.content.items)
        } catch {
            throw AppleChatEngine.mapped(error)
        }
    }
}

#if !APPSTORE
/// What Apple's model may ask about the project: Claude Code answers in the
/// project's folder, in plan mode (it reads, it changes nothing), on the
/// user's own sign-in. Only when the user turned it on for this generation.
struct AskProjectTool: Tool {
    let name = "askProject"
    let description = "Asks Claude Code, reading the project's code (read only), one question about the project: where something lives, how it works today, what tests exist."

    @Generable
    struct Arguments {
        @Guide(description: "One specific question about the project's code.")
        var question: String
    }

    let folder: URL
    let asked: @MainActor @Sendable (String) -> Void

    func call(arguments: Arguments) async throws -> String {
        await asked(arguments.question)
        return await ClaudeAsk.ask(arguments.question, in: folder)
    }
}

/// One question to Claude Code in a folder, answered in plain text: `claude -p`
/// in plan mode, a few turns at most, two minutes at most.
enum ClaudeAsk {
    nonisolated static func ask(_ question: String, in folder: URL) async -> String {
        let found = await LoginShell.locate(AgentKind.claudeCode.tool, fallbacks: AgentKind.claudeCode.fallbacks)
        guard let claude = found.url else { return "Claude Code is not installed, so the project could not be asked." }
        let prompt = """
        Answer briefly, in plain sentences, from this project's code, for someone writing acceptance criteria. \
        Read only; change nothing. Question: \(question)
        """
        var env: [String: String] = [:]
        // Luna started from inside a Claude Code session passes these on; a child would think itself nested.
        for key in ["CLAUDECODE", "CLAUDE_CODE_SESSION_ID", "CLAUDE_CODE_CHILD_SESSION", "CLAUDE_CODE_ENTRYPOINT", "CLAUDE_CODE_SSE_PORT", "CLAUDE_PID"] { env[key] = "" }
        guard let out = await LoginShell.run(claude, ["-p", prompt, "--permission-mode", "plan", "--output-format", "text", "--max-turns", "6"],
                                             path: found.path, timeout: 120, environment: env, cwd: folder),
              out.exitCode == 0 else { return "Claude Code could not answer that." }
        let answer = out.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return answer.count > 3000 ? String(answer.prefix(2999)) + "…" : answer
    }
}
#endif
