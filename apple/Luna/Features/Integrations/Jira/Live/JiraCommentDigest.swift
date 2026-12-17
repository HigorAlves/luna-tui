import Foundation
import LunaCore
import FoundationModels
import LunaMachine
import Observation

/// Context from an issue's comments, for the ticket the Import sheet
/// makes: the comments go to a model only from that sheet's Summarize click,
/// on the Assistant's engine (Auto → Apple; Claude or Codex only when chosen,
/// there or in the sheet), cut to its context. What comes back is shown first
/// and joins the brief only on Keep; the comments themselves are never kept.
/// Intake's automatic import never comes here.
enum JiraCommentDigest {
    /// What the model answers when the comments are chatter.
    nonisolated static let nothingMarker = "NOTHING USEFUL"
    /// The brief's last section, holding what was kept.
    nonisolated static let heading = "## Context from Jira comments"

    nonisolated static let instructions = """
    You read the comments on a Jira issue for the person about to do the work. Keep only what helps them do it: \
    decisions made, constraints, steps to reproduce, versions, links, and who asked for what. Leave out greetings, \
    thanks, status pings, +1s, jokes, and anything the description already says. Write at most eight short markdown \
    bullets, naming who said something when it matters. Never add anything the comments do not say. \
    When nothing in the comments would help, answer exactly \(nothingMarker) and nothing else.
    """

    /// The prompt: the issue's key and summary, its description (a quarter of
    /// the budget at most), then the latest comments that fit, oldest first.
    /// `used` is how many comments went.
    nonisolated static func prompt(issue: JiraIssue, tokens: Int) -> (text: String, used: Int) {
        var budget = max(200, tokens)
        var head = "Issue \(issue.key): \(issue.summary)"
        let description = JiraInbox.criteria(issue.description).body
        if !description.isEmpty {
            head += "\n\nDescription:\n" + cut(description, tokens: budget / 4)
        }
        budget -= ContextBudget.estimate(head)
        var kept: [String] = []
        for c in issue.comments.reversed() {
            let when = JiraInbox.commentDate(c.created).map { " (\($0.formatted(.iso8601.year().month().day())))" } ?? ""
            var block = "\(c.author)\(when):\n\(c.text.trimmingCharacters(in: .whitespacesAndNewlines))"
            let cost = ContextBudget.estimate(block) + 2
            if cost > budget {
                // The latest comment always goes, cut; an earlier one that doesn't fit ends the list.
                guard kept.isEmpty, budget > 50 else { break }
                block = cut(block, tokens: budget - 2)
            }
            kept.append(block)
            budget -= ContextBudget.estimate(block) + 2
            if budget <= 0 { break }
        }
        var text = head + "\n\nComments, oldest first:"
        if kept.count < issue.comments.count { text += "\n[Earlier comments are left out: too long to read here.]" }
        text += "\n\n" + kept.reversed().joined(separator: "\n\n")
        return (text, kept.count)
    }

    /// `text` within about `tokens`, cut on a line or sentence where it can be.
    nonisolated static func cut(_ text: String, tokens: Int) -> String {
        let limit = max(0, tokens * 3)
        guard text.count > limit else { return text }
        var kept = String(text.prefix(limit))
        if let br = kept.lastIndex(where: { $0.isNewline || $0 == "." }), kept.distance(from: kept.startIndex, to: br) > limit / 2 {
            kept = String(kept[...br])
        }
        return kept.trimmingCharacters(in: .whitespacesAndNewlines) + " […]"
    }

    enum Outcome: Equatable, Sendable {
        /// The comments are chatter: nothing is added.
        case nothing
        case summary(String)
    }

    /// The model's reply read: the marker (give or take quotes, a full stop or
    /// a few words around it), or nothing at all, is nothing.
    nonisolated static func outcome(_ reply: String) -> Outcome {
        let text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        let bare = text.trimmingCharacters(in: CharacterSet(charactersIn: "\"'`*_.!:- ").union(.whitespacesAndNewlines)).uppercased()
        if bare.isEmpty || bare == nothingMarker { return .nothing }
        if bare.hasPrefix(nothingMarker), bare.count < nothingMarker.count + 40 { return .nothing }
        return .summary(text)
    }

    /// The brief with `context` as its last section, once: a section already
    /// there is replaced; nil or empty takes it out.
    nonisolated static func appending(_ context: String?, to brief: String) -> String {
        var body = brief
        if let r = body.range(of: heading), r.lowerBound == body.startIndex || body[body.index(before: r.lowerBound)] == "\n" {
            body = String(body[..<r.lowerBound])
        }
        body = body.trimmingCharacters(in: .whitespacesAndNewlines)
        let kept = (context ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !kept.isEmpty else { return body }
        return body.isEmpty ? "\(heading)\n\n\(kept)" : "\(body)\n\n\(heading)\n\n\(kept)"
    }

    /// "Summarize 4 comments".
    nonisolated static func buttonTitle(_ count: Int) -> String {
        "Summarize \(count) comment\(count == 1 ? "" : "s")"
    }

    nonisolated static let nothingLine = "Nothing in the comments worth adding."
}

// MARK: - Which engine

/// Why an engine can't summarize now, and what the sheet offers for it.
struct JiraDigestBlock: Equatable, Sendable {
    enum Action: Equatable, Sendable {
        /// System Settings → Apple Intelligence & Siri.
        case systemSettings
        /// Settings → Assistant, where Claude and Codex are set up.
        case assistant
        /// Opens the engine chip.
        case anotherEngine

        var title: String {
            switch self {
            case .systemSettings: "Open System Settings"
            case .assistant: "Open Settings → Assistant"
            case .anotherEngine: "Try another engine"
            }
        }
    }
    let line: String
    let action: Action?
}

/// Which engine summarizes, by the Assistant's preference: Auto and On this
/// Mac are Apple's on-device model (an Auto that would fall back to Claude or
/// Codex stays on Apple and says why: the comments go to them only when
/// chosen); Claude or Codex when that is the preference. The sheet's chip
/// lists all three, the ones not set up dimmed.
enum JiraDigestEngines {
    nonisolated static func pick(preference: AssistantPreference, apple: AppleAvailability, ready: Set<AssistantProvider>,
                                 accounts: AssistantAccounts) -> AssistantEngine {
        let route = AssistantRouter.route(preference: preference, apple: apple, privateCloud: .unsupported, privateCloudOn: false,
                                          ready: ready, accounts: accounts, fitsOnDevice: true)
        switch route {
        case .engine(let e, _):
            guard let p = AssistantProvider(engine: e) else { return .onDevice }
            return preference == p.preference ? e : .onDevice
        case .unavailable(.notReady(let p, _)): return p.engine
        case .unavailable(.apple): return .onDevice
        }
    }

    /// The chip's list: Apple's, Claude and Codex, always in that order.
    nonisolated static let engines: [AssistantEngine] = [.onDevice, .claude, .codex]

    /// A row is dimmed when its engine isn't set up, unless it is the one picked.
    nonisolated static func offered(_ engine: AssistantEngine, ready: Set<AssistantProvider>, chosen: AssistantEngine) -> Bool {
        engine == chosen || AssistantProvider(engine: engine).map(ready.contains) ?? true
    }

    nonisolated static func name(_ engine: AssistantEngine) -> String {
        engine.isApple ? "Apple Intelligence" : engine.displayName
    }

    /// The chip's and the list's glyph.
    nonisolated static func symbol(_ engine: AssistantEngine) -> String {
        engine.isApple ? "apple.intelligence" : engine.symbol
    }

    /// The row's line: "On this Mac · the default", "Your subscription · sends
    /// the comments", "Off: not set up in Assistant".
    nonisolated static func detail(_ engine: AssistantEngine, accounts: AssistantAccounts, ready: Set<AssistantProvider>,
                                   isDefault: Bool) -> String {
        let suffix = isDefault ? " · the default" : ""
        guard let p = AssistantProvider(engine: engine) else { return "On this Mac" + suffix }
        guard ready.contains(p) else { return "Off: not set up in Assistant" }
        return (accounts[p] == .apiKey ? "Your key" : "Your subscription") + suffix + " · sends the comments"
    }

    /// Where it runs, after "Suggested · <name>,": "on this Mac", "via your subscription".
    nonisolated static func whereItRuns(_ engine: AssistantEngine, accounts: AssistantAccounts) -> String {
        guard let p = AssistantProvider(engine: engine) else { return "on this Mac" }
        return accounts[p] == .apiKey ? "via your key" : "via your subscription"
    }

    /// Why it can't summarize now, and what to offer, or nil.
    nonisolated static func block(_ engine: AssistantEngine, apple: AppleAvailability, ready: Set<AssistantProvider>,
                                  accounts: AssistantAccounts) -> JiraDigestBlock? {
        let others: JiraDigestBlock.Action = ready.isEmpty ? .assistant : .anotherEngine
        if let p = AssistantProvider(engine: engine) {
            guard !ready.contains(p) else { return nil }
            if accounts[p] == .apiKey { return JiraDigestBlock(line: "\(p.displayName) needs an \(p.keyVendor) API key.", action: .assistant) }
            #if APPSTORE
            return JiraDigestBlock(line: "\(p.displayName) on your subscription needs Luna's direct build.", action: .anotherEngine)
            #else
            return JiraDigestBlock(line: "\(p.cliName) isn't signed in.", action: .assistant)
            #endif
        }
        switch apple {
        case .available: return nil
        case .unavailable(.deviceNotEligible): return JiraDigestBlock(line: "This Mac can't run Apple Intelligence.", action: others)
        case .unavailable(.appleIntelligenceNotEnabled): return JiraDigestBlock(line: "Apple Intelligence is off on this Mac.", action: .systemSettings)
        case .unavailable(.modelNotReady):
            return JiraDigestBlock(line: "Apple Intelligence is still getting ready. Try again in a few minutes.",
                                   action: ready.isEmpty ? nil : .anotherEngine)
        }
    }

    /// The comments' budget, in tokens: 40 % of Apple's on-device context;
    /// a long thread's worth for Claude and Codex.
    nonisolated static func tokens(for engine: AssistantEngine, onDeviceContext: Int) -> Int {
        engine.isApple ? ContextBudget.tokens(forContext: onDeviceContext) : 40_000
    }
}

// MARK: - The call

/// One completion, no conversation: the instructions and the prompt in, the
/// reply's text out. Tests hand in their own.
@MainActor
protocol JiraCommentSummarizer {
    func summarize(instructions: String, prompt: String, on engine: AssistantEngine) async throws -> String
}

/// The engines as they are: Apple's on-device model, Claude on the user's key
/// (Messages API) or Claude Code's sign-in, Codex on the user's OpenAI key
/// (Responses API, `store: false`) or Codex's sign-in. Never in the test host.
@MainActor
struct LiveJiraCommentSummarizer: JiraCommentSummarizer {
    var island: IslandState = .shared
    var claude: ClaudeService = .shared
    var openAI: OpenAIService = .shared
    var accounts: (() -> AssistantAccounts)?

    func summarize(instructions: String, prompt: String, on engine: AssistantEngine) async throws -> String {
        guard !HookServer.isTestHost else { throw ChatEngineError.noModelInTests }
        let accounts = accounts?() ?? island.assistantAccounts
        switch engine {
        case .onDevice, .privateCloud:
            do {
                let session = LanguageModelSession(model: .default, instructions: instructions)
                return try await session.respond(to: prompt).content
            } catch {
                throw AppleChatEngine.mapped(error)
            }
        case .claude:
            if accounts.claude == .apiKey {
                guard let key = claude.apiKey, !key.isEmpty else {
                    throw ChatEngineError.failed("Claude needs an Anthropic API key in Settings → Assistant.")
                }
                let body: JSONValue = ["model": .string(ClaudeService.model), "max_tokens": 1024, "system": .string(instructions),
                                       "messages": [["role": "user", "content": [.text(prompt)]]]]
                do {
                    return ClaudeService.answerText(from: try await ClaudeService.post(try JSONEncoder().encode(body), key: key, beta: nil, timeout: 60))
                } catch {
                    throw ChatEngineError.failed("No reply: \(error.localizedDescription)")
                }
            }
            return try CLIChat.claudeReply(try await CLIChat.run(.claudeCode, CLIChat.claudeArguments(system: instructions, resume: nil),
                                                                 input: prompt)).text
        case .codex:
            if accounts.codex == .apiKey {
                guard let key = openAI.apiKey, !key.isEmpty else {
                    throw ChatEngineError.failed("Codex needs an OpenAI API key in Settings → Assistant.")
                }
                let turn: JSONValue = ["role": "user", "content": [["type": "input_text", "text": .string(prompt)]]]
                let body = try OpenAIService.body(model: accounts.openAIModel, instructions: instructions, turns: [turn])
                return try OpenAIService.reply(try await OpenAIService.post(body, key: key)).text
            }
            return try CLIChat.codexReply(try await CLIChat.run(.codex, CLIChat.codexArguments(instructions: instructions, resume: nil, images: []),
                                                                input: prompt)).text
        }
    }
}

// MARK: - The sheet's state

/// The Import sheet's state: the draft as the user edits it, the
/// engine picked, the summary's phase, and the ticket once made.
@MainActor
@Observable
final class JiraIssueImport {
    enum Phase: Equatable {
        case idle, working
        /// The comments are chatter: nothing was added.
        case nothing
        /// A summary, shown first, editable in `proposal`, kept only on Keep.
        case proposed
        case failed(String)
    }

    /// What the comments' section shows, as the study's right column draws it.
    enum Section: Equatable {
        /// The line and Summarize.
        case idle
        /// Three dots: "Reading 4 comments on this Mac…".
        case working
        /// "Nothing in the comments worth adding." and Try another engine.
        case nothing
        /// The engine can't: the amber line and its action.
        case unavailable(JiraDigestBlock)
        /// It answered with an error: the line and Try again.
        case failed(String)
        /// The suggestion, editable, with Discard and Keep.
        case proposed
        /// "Context from Jira comments · kept", Edit and Remove.
        case kept
    }

    let issue: JiraIssue
    var draft: JiraTicketDraft
    var engine: AssistantEngine
    /// The engine the Assistant's preference picks: "the default" in the chip.
    let defaultEngine: AssistantEngine
    var phase: Phase = .idle
    /// The summary as shown, and as edited, while proposed.
    var proposal = ""
    /// How many comments the summary read.
    var read = 0
    /// What the machine made of it.
    private(set) var onMachine: JiraImported?
    /// The machine is making it, or putting the sheet's edits on it.
    private(set) var isImporting = false
    /// Why it made none, in its words; `mayHaveGone`: nobody knows whether it did.
    private(set) var importFailure: String?
    private(set) var mayHaveGone = false
    @ObservationIgnored private var sendKey = JiraSendKey()
    @ObservationIgnored private var triages = false
    let accounts: AssistantAccounts
    let apple: AppleAvailability
    let ready: Set<AssistantProvider>
    /// The account's zone, where the due day ends.
    let timeZone: String?
    @ObservationIgnored private let onDeviceContext: Int
    @ObservationIgnored private let summarizer: JiraCommentSummarizer

    init(issue: JiraIssue, project: UUID?, timeZone: String?, preference: AssistantPreference, accounts: AssistantAccounts,
         apple: AppleAvailability, ready: Set<AssistantProvider>, onDeviceContext: Int = 4096,
         summarizer: JiraCommentSummarizer = LiveJiraCommentSummarizer()) {
        self.issue = issue
        self.draft = JiraTicketDraft(issue: issue, project: project, timeZone: timeZone)
        self.timeZone = timeZone
        self.accounts = accounts
        self.apple = apple
        self.ready = ready
        self.onDeviceContext = onDeviceContext
        self.summarizer = summarizer
        let picked = JiraDigestEngines.pick(preference: preference, apple: apple, ready: ready, accounts: accounts)
        self.engine = picked
        self.defaultEngine = picked
    }

    /// The sheet as Luna is now: the Assistant's preference and accounts, Apple's
    /// model, who is signed in; the issue's board project and the account's zone.
    static func live(_ issue: JiraIssue, state: IslandState = .shared, jira: JiraStore = .shared, window: JiraWindow = .shared) -> JiraIssueImport {
        let system = LiveAssistantSystem()
        return JiraIssueImport(issue: issue, project: jira.project(forJiraKey: issue.projectKey, site: issue.site),
                                  timeZone: window.account(of: issue)?.timeZone, preference: state.assistantEngine,
                                  accounts: state.assistantAccounts, apple: system.apple,
                                  ready: HookServer.isTestHost ? [] : system.ready, onDeviceContext: system.onDeviceTokens)
    }

    /// The comments row shows: the issue has comments and the board's suggestions are on.
    func offersDigest(suggestions: Bool) -> Bool { suggestions && !issue.comments.isEmpty }

    /// Why the picked engine can't summarize now, and what to offer, or nil.
    var block: JiraDigestBlock? { JiraDigestEngines.block(engine, apple: apple, ready: ready, accounts: accounts) }

    /// Why the picked engine can't summarize now, or nil.
    var problem: String? { block?.line }

    var section: Section {
        switch phase {
        case .working: return .working
        case .proposed: return .proposed
        case .nothing: return .nothing
        case .failed(let why): return .failed(why)
        case .idle:
            if draft.context != nil { return .kept }
            if let block { return .unavailable(block) }
            return .idle
        }
    }

    func pick(_ engine: AssistantEngine) {
        guard phase != .working else { return }
        self.engine = engine
        if phase != .proposed { phase = .idle }
    }

    /// The Summarize click: the comments to the picked engine, and its answer shown.
    func summarize() async {
        guard phase != .working, !issue.comments.isEmpty else { return }
        if let problem { phase = .failed(problem); return }
        phase = .working
        let tokens = JiraDigestEngines.tokens(for: engine, onDeviceContext: onDeviceContext)
        let prompt = JiraCommentDigest.prompt(issue: issue, tokens: tokens)
        read = prompt.used
        do {
            let reply = try await summarizer.summarize(instructions: JiraCommentDigest.instructions, prompt: prompt.text, on: engine)
            switch JiraCommentDigest.outcome(reply) {
            case .nothing: phase = .nothing
            case .summary(let text): proposal = text; phase = .proposed
            }
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    /// Keep: the summary, as edited, becomes the description's last section
    /// (a second Keep replaces it).
    func keep() {
        guard phase == .proposed else { return }
        let text = proposal.trimmingCharacters(in: .whitespacesAndNewlines)
        draft.context = text.isEmpty ? nil : text
        proposal = ""
        phase = .idle
    }

    /// Discard: nothing is added (a context kept before stays).
    func discard() {
        proposal = ""
        phase = .idle
    }

    /// Edit: the kept context, shown again to change; Keep replaces it, Discard leaves it.
    func editContext() {
        guard let kept = draft.context, phase != .working else { return }
        proposal = kept
        phase = .proposed
    }

    /// Takes the kept context back out.
    func removeContext() { draft.context = nil }

    // MARK: On the machine

    /// The sheet as the machine takes it. Its type is triage's to say there, and a tick of the criteria is the pipeline's.
    var edit: JiraImportEdit {
        let title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        var edit = JiraImportEdit(title: title.isEmpty ? issue.summary : title, description: draft.fullBrief, criteria: draft.acceptance.map(\.text))
        edit.projectId = draft.project.map { $0.uuidString.lowercased() }
        edit.labels = draft.labels
        edit.dueAt = draft.due.map { $0.formatted(.iso8601) }
        edit.manualPriority = TicketPlan.Priority(rawValue: draft.priority.rawValue) ?? .none
        edit.estimateMinutes = draft.estimate
        return edit
    }

    /// Import, or Import and triage, on the machine: the ticket, then the sheet's edits on it, then its start.
    func importToMachine(_ machine: (any JiraMachine)?, triage: Bool) async {
        guard let machine, let ref = issue.ref, issue.isWhole, onMachine == nil, !isImporting else { return }
        isImporting = true
        importFailure = nil
        mayHaveGone = false
        triages = triage
        let edit = edit
        do { onMachine = try await machine.importIssue(ref, edit: edit, start: triage, key: sendKey.of("\(ref.id) \(edit.projectId ?? "")")) }
        catch { importFailure = JiraMachineWords.words(error); mayHaveGone = JiraMachineWords.mayHaveGone(error) }
        isImporting = false
    }

    /// The person looked: another request.
    func importAgain(_ machine: (any JiraMachine)?) async {
        sendKey.again()
        await importToMachine(machine, triage: triages)
    }

    /// What didn't go on a ticket already made, again.
    func finish(_ machine: (any JiraMachine)?) async {
        guard let machine, let made = onMachine, made.problem != nil, !isImporting else { return }
        isImporting = true
        onMachine = await machine.finish(made, edit: edit, start: triages)
        isImporting = false
    }
}
