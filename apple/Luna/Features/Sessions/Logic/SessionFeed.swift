import Foundation

/// What the notch's session view shows of a session (NotchSessions2 "A
/// session running", "A session finished"): the feed's lines, with the
/// subagents indented under the `Agent` call that started them, and a
/// finished turn's four numbers. Only what the session already reports. Pure.
enum SessionFeed {
    struct Line: Identifiable, Equatable {
        enum Kind: Equatable {
            /// The user's own words, quoted.
            case prompt
            /// A tool call: running, done or failed, an edit's counts.
            case tool(Mark, added: Int, removed: Int, meta: String)
            /// A subagent under its call.
            case subagent(Mark, meta: String)
            /// The agent's words.
            case reply
        }
        enum Mark: Equatable { case running, done, failed }
        let id: String
        let kind: Kind
        let text: String
    }

    /// The newest turn: everything after the last prompt of the user's that was taken.
    nonisolated static func lastTurn(_ messages: [AgentMessage]) -> ArraySlice<AgentMessage> {
        guard let start = messages.lastIndex(where: { $0.role == .user && $0.waiting == nil }) else { return messages[...] }
        return messages[(start + 1)...]
    }

    /// The first line with something on it, trimmed; read up to it only,
    /// never the whole of a long reply.
    nonisolated static func firstLine(_ text: String) -> String {
        firstLineRange(text).map { String(text[$0]).trimmingCharacters(in: .whitespaces) } ?? ""
    }

    /// The first line has ended: a newline follows it. A reply still arriving
    /// on its first line has not.
    nonisolated static func hasWholeFirstLine(_ text: String) -> Bool {
        firstLineRange(text).map { $0.upperBound < text.endIndex } ?? false
    }

    private nonisolated static func firstLineRange(_ text: String) -> Range<String.Index>? {
        var start = text.startIndex
        while start < text.endIndex {
            let end = text[start...].firstIndex(where: \.isNewline) ?? text.endIndex
            if text[start..<end].contains(where: { !$0.isWhitespace }) { return start..<end }
            guard end < text.endIndex else { break }
            start = text.index(after: end)
        }
        return nil
    }

    /// An edit's added and removed lines.
    typealias Counts = (ToolRecord) -> (added: Int, removed: Int)

    /// A Luna-run session's newest lines, oldest first, `limit` at most; a
    /// message still waiting for its turn is the queued line's, not the feed's.
    /// Walked from the newest back, so a long session costs only what is
    /// shown; `counts` reads an edit's lines (a view's memo, or `Diff`'s).
    nonisolated static func lines(_ messages: [AgentMessage], limit: Int, counts: Counts = { Diff.counts($0.diff) }) -> [Line] {
        guard limit > 0 else { return [] }
        var out: [Line] = []   // newest first
        for m in messages.reversed() where m.waiting == nil {
            switch m.role {
            case .user:
                out.append(Line(id: m.id.uuidString, kind: .prompt, text: firstLine(m.text)))
            case .assistant:
                let text = firstLine(m.text)
                if !text.isEmpty { out.append(Line(id: m.id.uuidString, kind: .reply, text: text)) }
            case .tool:
                guard let t = m.tool else { continue }
                if let a = t.subagent {
                    out.append(Line(id: m.id.uuidString + ".sub", kind: .subagent(mark(a), meta: subagentMeta(a)),
                                    text: subagentText(a)))
                }
                let c = t.kind == .edit ? counts(t) : (added: 0, removed: 0)
                out.append(Line(id: m.id.uuidString, kind: .tool(mark(t), added: c.added, removed: c.removed, meta: meta(t)),
                                text: t.label))
            case .thought, .marker:
                continue   // the notch's feed shows what was done, not the reasoning or the window's dividers
            }
            if out.count >= limit { break }
        }
        return Array(out.prefix(limit).reversed())
    }

    nonisolated static func mark(_ t: ToolRecord) -> Line.Mark {
        if t.isError { return .failed }
        if let a = t.subagent { return mark(a) }
        return t.finished ? .done : .running
    }

    nonisolated static func mark(_ a: SubagentSnapshot) -> Line.Mark {
        switch a.status { case .running: .running; case .done: .done; case .failed: .failed }
    }

    /// What follows a call: a failed command's exit; an `Agent` call's counts
    /// go on its subagent's line.
    nonisolated static func meta(_ t: ToolRecord) -> String {
        if t.isError, t.kind == .command { return t.exitCode.map { "exit \($0)" } ?? "failed" }
        return ""
    }

    /// The subagent's own line under its call: what it does now, or what it ended with.
    nonisolated static func subagentText(_ a: SubagentSnapshot) -> String {
        switch a.status {
        case .running:
            if !a.activity.isEmpty, a.activity != a.name { return a.activity }
            return a.lastTool.isEmpty ? "Working" : a.lastTool
        case .done:
            let said = firstLine(a.lastText)
            return said.isEmpty ? "Finished" : said
        case .failed:
            let said = firstLine(a.lastText)
            return said.isEmpty ? "Failed" : "Failed · \(said)"
        }
    }

    nonisolated static func subagentMeta(_ a: SubagentSnapshot) -> String {
        let tools = "\(a.tools) tool\(a.tools == 1 ? "" : "s")"
        switch a.status {
        case .running: return a.tools > 0 ? tools : ""
        case .done: return a.tools > 0 ? "done, \(tools)" : "done"
        case .failed: return "failed"
        }
    }

    /// A terminal session's newest lines: its conversation as the transcript
    /// has it up to this turn's prompt, then this turn's tool steps as done
    /// lines (the one running last), then what it said this turn — its final
    /// word under its tools. The steps the notch adds itself (the Stop's
    /// summary of the reply, "Waiting on 2 background tasks") are not tools.
    nonisolated static func lines(conversation: [ConversationMessage], steps: [String], running: Bool, limit: Int) -> [Line] {
        func line(_ m: ConversationMessage) -> Line { Line(id: m.id, kind: m.role == .user ? .prompt : .reply, text: firstLine(m.text)) }
        let cut = conversation.lastIndex { $0.role == .user }.map { $0 + 1 } ?? 0
        let before = conversation[..<cut], replies = conversation[cut...]
        let summaries = Set(replies.compactMap { HookServer.summaryLine($0.text) })
        let tools = steps.filter { !summaries.contains($0) && !isBackgroundWait($0) }
        var out = before.map(line).filter { !$0.text.isEmpty }
        for (i, step) in tools.enumerated() {
            let live = running && i == tools.count - 1
            out.append(Line(id: "step-\(i)-\(step)", kind: .tool(live ? .running : .done, added: 0, removed: 0, meta: ""), text: step))
        }
        out += replies.map(line).filter { !$0.text.isEmpty }
        return Array(out.suffix(limit))
    }

    /// The line `HookServer` adds when a turn stops with background work left.
    nonisolated static func isBackgroundWait(_ step: String) -> Bool {
        step.wholeMatch(of: /Waiting on \d+ background tasks?/) != nil
    }

    // MARK: - A finished turn

    /// "3 files +45 −12 · 14 ✓ tests passed · 18 m worked · $0.92 spent".
    struct Finish: Equatable {
        var files: Int = 0
        var added: Int = 0
        var removed: Int = 0
        /// Only when a test command ran and said how many passed.
        var testsPassed: Int? = nil
        var worked: TimeInterval? = nil
        var spent: Double? = nil
        var lastLine: String? = nil
    }

    nonisolated static func finish(_ messages: [AgentMessage], turn: TurnSummary?, cost: Double?) -> Finish {
        let tools = lastTurn(messages).compactMap(\.tool)
        let files = ChangedFiles.collect(tools)
        var f = Finish()
        f.files = files.count
        f.added = files.reduce(0) { $0 + $1.added }
        f.removed = files.reduce(0) { $0 + $1.removed }
        f.testsPassed = tools.filter { $0.kind == .command && isTest($0.detail) && !$0.isError }
            .compactMap { $0.output.flatMap(passed(in:)) }.last
        f.worked = turn?.durationMs.map { TimeInterval($0) / 1000 }
        f.spent = cost ?? turn?.costUSD
        f.lastLine = messages.last(where: { $0.role == .assistant }).map { firstLine($0.text) }
        return f
    }

    /// A command that runs tests, as the usual tools write it.
    nonisolated static func isTest(_ command: String) -> Bool {
        let c = command.lowercased()
        let words = ["xcodebuild", "swift test", "npm test", "npm run test", "pnpm test", "pnpm run test", "yarn test",
                     "pytest", "cargo test", "go test", "vitest", "jest", "bun test", "rspec", "mix test"]
        return words.contains { c.contains($0) } && (!c.contains("xcodebuild") || c.contains(" test"))
    }

    /// The runners' own words for how many passed, compiled once.
    private nonisolated static let passPatterns: [NSRegularExpression] = [
        #"Executed (\d+) tests?, with 0 failures"#,                // XCTest
        #"Test run with (\d+) tests? (?:in \d+ suites? )?passed"#,  // Swift Testing
        #"Tests?:?\s+(\d+) passed"#,                                // Jest, Vitest
        #"(\d+) passed"#,                                           // pytest, Vitest
        #"test result: ok\. (\d+) passed"#,                         // cargo
        #"(\d+) examples?, 0 failures"#,                            // rspec
    ].compactMap { try? NSRegularExpression(pattern: $0) }

    /// "3 failed", "1 failure", "2 failing": a run that did not all pass.
    private nonisolated static let failPattern = try? NSRegularExpression(pattern: #"\b[1-9]\d* (?:failed|failures?|failing)\b"#)

    /// How many tests passed, in the runners' own words; nil when it doesn't
    /// say, or when it says some failed ("3 failed, 10 passed").
    nonisolated static func passed(in output: String) -> Int? {
        let range = NSRange(output.startIndex..., in: output)
        if failPattern?.firstMatch(in: output, range: range) != nil { return nil }
        for re in passPatterns {
            let found = re.matches(in: output, range: range).last
            if let m = found, let r = Range(m.range(at: 1), in: output), let n = Int(output[r]) { return n }
        }
        return nil
    }

    /// "18 m", "1 h 05 m", "40 s".
    nonisolated static func worked(_ t: TimeInterval) -> String {
        let s = Int(t.rounded())
        if s < 60 { return "\(s) s" }
        let m = s / 60
        if m < 60 { return "\(m) m" }
        return m % 60 == 0 ? "\(m / 60) h" : "\(m / 60) h \(String(format: "%02d", m % 60)) m"
    }
}
