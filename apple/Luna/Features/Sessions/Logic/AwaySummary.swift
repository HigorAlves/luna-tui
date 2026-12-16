import Foundation

/// What a session did while you were away (docs/notch/SESSION-ROADMAP.md §1.4),
/// pure: from the first turn that ended unseen to now — how many turns, the
/// files changed with their lines, the tests the agent ran and how they came
/// out, the plans it wrote, its last words and what waits on you. Read from
/// the messages the session already holds; no model is asked.
struct AwaySummary: Equatable, Sendable {
    struct File: Equatable, Sendable {
        var path: String
        var added: Int
        var removed: Int
        var name: String { (path as NSString).lastPathComponent }
    }

    struct Test: Equatable, Sendable {
        var command: String
        /// Nil while it runs or when it never said.
        var passed: Bool?
    }

    var turns: Int
    var files: [File]
    var tests: [Test]
    var plans: Int
    var lastWords: String?
    var waiting: String?

    var added: Int { files.reduce(0) { $0 + $1.added } }
    var removed: Int { files.reduce(0) { $0 + $1.removed } }
    /// The last run of each test command: a test fixed later counts as passed.
    var testsPassed: Bool? {
        let last = Dictionary(tests.map { ($0.command, $0.passed) }, uniquingKeysWith: { _, b in b })
        guard !last.isEmpty else { return nil }
        if last.values.contains(where: { $0 == false }) { return false }
        return last.values.allSatisfy { $0 == true } ? true : nil
    }

    /// A command that runs tests, as agents write them.
    nonisolated static func isTest(_ command: String) -> Bool {
        let c = command.lowercased()
        let words = ["xcodebuild test", " test ", "swift test", "npm test", "pnpm test", "yarn test", "npx vitest", "vitest",
                     "jest", "pytest", "go test", "cargo test", "plugin test", "-only-testing", "make test", "bun test"]
        return words.contains { (" " + c + " ").contains($0) }
    }

    nonisolated static func make(_ messages: [AgentMessage], from start: UUID, waiting: String?,
                                 counts: (ToolRecord) -> (added: Int, removed: Int) = { Diff.counts($0.diff) }) -> AwaySummary? {
        guard let i = messages.firstIndex(where: { $0.id == start }) else { return nil }
        let away = messages[i...].filter { $0.waiting == nil }
        var turns = 0, plans = 0
        var files: [File] = [], tests: [Test] = []
        var last: String?
        for m in away {
            switch m.role {
            case .user: turns += 1
            case .thought, .marker: break
            case .assistant:
                let line = m.text.split(whereSeparator: \.isNewline).first.map(String.init)?.trimmingCharacters(in: .whitespaces)
                if let line, !line.isEmpty { last = line }
            case .tool:
                guard let t = m.tool else { continue }
                if case .plan? = t.write { plans += 1 }
                switch t.kind {
                case .edit:
                    let c = counts(t)
                    if let k = files.firstIndex(where: { $0.path == t.detail }) { files[k].added += c.added; files[k].removed += c.removed }
                    else { files.append(File(path: t.detail, added: c.added, removed: c.removed)) }
                case .command where isTest(t.detail):
                    tests.append(Test(command: t.detail, passed: t.exitCode.map { $0 == 0 } ?? (t.finished ? !t.isError : nil)))
                default: break
                }
            }
        }
        guard turns > 0 else { return nil }
        return AwaySummary(turns: turns, files: files, tests: tests, plans: plans, lastWords: last, waiting: waiting)
    }

    /// "2 turns · 3 files +45 −12 · tests passed".
    var headline: String {
        var parts = ["\(turns) turn\(turns == 1 ? "" : "s")"]
        if !files.isEmpty { parts.append("\(files.count) file\(files.count == 1 ? "" : "s") +\(added) −\(removed)") }
        switch testsPassed {
        case true?: parts.append("tests passed")
        case false?: parts.append("tests failing")
        case nil: if !tests.isEmpty { parts.append("tests ran") }
        }
        if plans > 0 { parts.append("\(plans) plan\(plans == 1 ? "" : "s") written") }
        return parts.joined(separator: " · ")
    }
}
