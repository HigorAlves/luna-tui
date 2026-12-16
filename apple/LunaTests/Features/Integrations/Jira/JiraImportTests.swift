import LunaMachine
import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Import: everything Jira gives that the board holds, as the sheet drafts it for the machine; and
/// context from the comments, only from the sheet's click, shown first and kept only on Keep. No
/// network, no model: the summarizer is handed in.
@MainActor
struct JiraImportTests {
    nonisolated static let description = """
    When the user answers in the terminal, the card stays.

    ## Acceptance criteria
    - [x] Terminal Yes closes the card
    - [ ] Stale cards are put away
    """

    private func issue(priority: String? = "High", type: String? = "Bug", due: String? = "2026-11-04", labels: [String] = ["notch", "hooks"],
                       comments: [JiraComment] = JiraFixture.thread) -> JiraIssue {
        JiraIssue(key: "PLAT-412", url: "https://acme.atlassian.net/browse/PLAT-412", summary: "Notch keeps asking",
                  description: Self.description, status: "To Do", statusCategory: .new, issueType: type, priority: priority,
                  dueAt: due, labels: labels, comments: comments)
    }

    // MARK: - The mapping

    @Test func priorityMapsOntoTheBoardsFive() {
        let table: [(String?, BoardPriority)] = [("Highest", .urgent), ("Blocker", .urgent), ("Critical", .urgent), ("High", .high),
                                                 ("Major", .high), ("Medium", .medium), (" medium ", .medium), ("Low", .low), ("Minor", .low),
                                                 ("Lowest", .low), ("Trivial", .low), ("P2", .none), (nil, .none)]
        for (jira, board) in table { #expect(JiraTicketDraft.priority(jira) == board, "\(jira ?? "nil")") }
    }

    @Test func typeMapsOntoTheBoardsKinds() {
        let table: [(String?, BoardTaskKind)] = [("Bug", .bug), ("Defect", .bug), ("Story", .feature), ("New Feature", .feature),
                                                 ("Improvement", .feature), ("Epic", .feature), ("Spike", .research), ("Documentation", .docs),
                                                 ("Chore", .chore), ("Task", .task), ("Sub-task", .task), (nil, .task)]
        for (jira, board) in table { #expect(JiraTicketDraft.kind(jira) == board, "\(jira ?? "nil")") }
    }

    @Test func theDraftCarriesEverythingJiraGives() {
        let p = UUID()
        let d = JiraTicketDraft(issue: issue(labels: ["notch", " hooks ", "Notch", ""]), project: p, timeZone: "America/Sao_Paulo")
        #expect(d.title == "Notch keeps asking")
        #expect(d.brief == "When the user answers in the terminal, the card stays.", "the tick boxes and their heading leave the brief")
        #expect(d.acceptance.map(\.text) == ["Terminal Yes closes the card", "Stale cards are put away"])
        #expect(d.acceptance.map(\.done) == [true, false], "ticked stays ticked")
        #expect(d.priority == .high && d.kind == .bug && d.project == p)
        #expect(d.labels == ["notch", "hooks"], "trimmed, once each")
        // 2026-11-04 23:59:59 in São Paulo (UTC−3) is 2026-11-05 02:59:59 UTC.
        #expect(d.due == Date(timeIntervalSince1970: 1_793_847_599))
        #expect(JiraTicketDraft(issue: issue(), project: nil, timeZone: "Asia/Tokyo").due == Date(timeIntervalSince1970: 1_793_804_399),
                "the same day ends earlier in Tokyo")
        #expect(JiraTicketDraft(issue: issue(due: nil), project: nil, timeZone: nil).due == nil)
        #expect(d.fullBrief == d.brief && d.context == nil)
    }

    // MARK: - The digest

    @Test func theMarkerMeansNothing() {
        for reply in ["NOTHING USEFUL", " nothing useful. ", "\"NOTHING USEFUL\"", "**NOTHING USEFUL**", "", "NOTHING USEFUL — just thanks."] {
            #expect(JiraCommentDigest.outcome(reply) == .nothing, "\(reply)")
        }
        #expect(JiraCommentDigest.outcome("- Repro: answer Yes in the terminal\n") == .summary("- Repro: answer Yes in the terminal"))
    }

    @Test func theContextSectionIsAppendedOnce() {
        let once = JiraCommentDigest.appending("- a", to: "Body")
        #expect(once == "Body\n\n## Context from Jira comments\n\n- a")
        #expect(JiraCommentDigest.appending("- b", to: once) == "Body\n\n## Context from Jira comments\n\n- b", "replaced, never twice")
        #expect(JiraCommentDigest.appending(nil, to: once) == "Body")
        #expect(JiraCommentDigest.appending("- a", to: "") == "## Context from Jira comments\n\n- a")
        #expect(JiraCommentDigest.appending("  ", to: "Body") == "Body")
    }

    @Test func thePromptHoldsTheLatestCommentsThatFit() {
        let long = (0..<30).map { i in JiraComment(author: "P\(i)", authorId: nil, text: String(repeating: "word ", count: 120) + "#\(i)",
                                                   created: "2026-10-28T13:05:00.000+0000") }
        let cut = JiraCommentDigest.prompt(issue: issue(comments: long), tokens: 1_000)
        #expect(cut.used > 0 && cut.used < 30)
        #expect(cut.text.contains("#29") && !cut.text.contains("#0\n"), "the latest go first")
        #expect(cut.text.contains("Earlier comments are left out"))
        #expect(!cut.text.contains("- [x]"), "the description goes without its tick boxes")
        let whole = JiraCommentDigest.prompt(issue: issue(), tokens: 4_000)
        #expect(whole.used == JiraFixture.thread.count && whole.text.contains("Marta Kato (2026-10-28):\nSeen on 2.1.300 too."))
        #expect(JiraDigestEngines.tokens(for: .onDevice, onDeviceContext: 4096) == 1638)
    }

    // MARK: - Which engine

    @Test func autoSummarizesOnAppleAndClaudeOrCodexOnlyWhenChosen() {
        let accounts = AssistantAccounts()
        #expect(JiraDigestEngines.pick(preference: .auto, apple: .available, ready: [.claude], accounts: accounts) == .onDevice)
        #expect(JiraDigestEngines.pick(preference: .auto, apple: .unavailable(.appleIntelligenceNotEnabled), ready: [.claude], accounts: accounts)
                == .onDevice, "Auto's fallback to Claude doesn't take the comments: they go to it only when chosen")
        #expect(JiraDigestEngines.pick(preference: .onDevice, apple: .available, ready: [.claude, .codex], accounts: accounts) == .onDevice)
        #expect(JiraDigestEngines.pick(preference: .claude, apple: .available, ready: [.claude], accounts: accounts) == .claude)
        #expect(JiraDigestEngines.pick(preference: .codex, apple: .available, ready: [], accounts: accounts) == .codex)
        #expect(JiraDigestEngines.engines == [.onDevice, .claude, .codex], "all three, the ones not set up dimmed")
        #expect(JiraDigestEngines.offered(.codex, ready: [], chosen: .onDevice) == false)
        #expect(JiraDigestEngines.offered(.claude, ready: [], chosen: .claude), "the one picked stays offered")
        #expect(JiraDigestEngines.offered(.onDevice, ready: [], chosen: .claude))
        #expect(JiraDigestEngines.name(.onDevice) == "Apple Intelligence")
        #expect(JiraDigestEngines.detail(.onDevice, accounts: accounts, ready: [], isDefault: true) == "On this Mac · the default")
        #expect(JiraDigestEngines.detail(.claude, accounts: AssistantAccounts(claude: .subscription), ready: [.claude], isDefault: false)
                == "Your subscription · sends the comments")
        #expect(JiraDigestEngines.detail(.claude, accounts: AssistantAccounts(claude: .apiKey), ready: [.claude], isDefault: false)
                == "Your key · sends the comments")
        #expect(JiraDigestEngines.detail(.codex, accounts: accounts, ready: [], isDefault: false) == "Off: not set up in Assistant")
        #expect(JiraDigestEngines.block(.onDevice, apple: .available, ready: [], accounts: accounts) == nil)
        #expect(JiraDigestEngines.block(.onDevice, apple: .unavailable(.appleIntelligenceNotEnabled), ready: [], accounts: accounts)
                == JiraDigestBlock(line: "Apple Intelligence is off on this Mac.", action: .systemSettings))
        #expect(JiraDigestBlock.Action.systemSettings.title == "Open System Settings")
        #expect(JiraDigestEngines.block(.onDevice, apple: .unavailable(.deviceNotEligible), ready: [.claude], accounts: accounts)?.action
                == .anotherEngine)
        #expect(JiraDigestEngines.block(.claude, apple: .available, ready: [], accounts: AssistantAccounts(claude: .apiKey))
                == JiraDigestBlock(line: "Claude needs an Anthropic API key.", action: .assistant))
    }

    // MARK: - The sheet's state

    @MainActor
    final class FakeSummarizer: JiraCommentSummarizer {
        var replies: [String]
        var asked: [(prompt: String, engine: AssistantEngine)] = []
        var error: Error?
        init(_ replies: [String]) { self.replies = replies }
        func summarize(instructions: String, prompt: String, on engine: AssistantEngine) async throws -> String {
            asked.append((prompt, engine))
            if let error { throw error }
            return replies.isEmpty ? "" : replies.removeFirst()
        }
    }

    private func sheet(_ fake: FakeSummarizer, project: UUID?, apple: AppleAvailability = .available, preference: AssistantPreference = .auto,
                       ready: Set<AssistantProvider> = [], comments: [JiraComment] = JiraFixture.thread) -> JiraIssueImport {
        JiraIssueImport(issue: issue(comments: comments), project: project, timeZone: "America/Sao_Paulo", preference: preference,
                        accounts: AssistantAccounts(), apple: apple, ready: ready, summarizer: fake)
    }

    @Test func chatterAddsNothing() async {
        let fake = FakeSummarizer(["NOTHING USEFUL"])
        let s = sheet(fake, project: UUID())
        await s.summarize()
        #expect(s.phase == .nothing && s.draft.context == nil)
        #expect(fake.asked.count == 1 && fake.asked[0].engine == .onDevice && fake.asked[0].prompt.contains("PR #29 fixes it for me."))
        #expect(!s.edit.description.contains(JiraCommentDigest.heading))
    }

    @Test func aKeptSummaryEndsTheBriefOnce() async {
        let fake = FakeSummarizer(["- Repro: answer Yes in the terminal", "- Fixed by PR #29"])
        let s = sheet(fake, project: UUID())
        await s.summarize()
        #expect(s.phase == .proposed && s.proposal == "- Repro: answer Yes in the terminal" && s.draft.context == nil, "shown first")
        s.proposal += " (Higor)"
        s.keep()
        #expect(s.phase == .idle && s.draft.context == "- Repro: answer Yes in the terminal (Higor)")
        await s.summarize()
        s.keep()
        let sent = s.edit.description
        #expect(sent.components(separatedBy: JiraCommentDigest.heading).count == 2, "one section")
        #expect(sent.hasSuffix("## Context from Jira comments\n\n- Fixed by PR #29"))
    }

    @Test func discardAddsNothing() async {
        let s = sheet(FakeSummarizer(["- Something"]), project: UUID())
        await s.summarize()
        s.discard()
        #expect(s.phase == .idle && s.draft.context == nil)
        #expect(!s.edit.description.contains(JiraCommentDigest.heading))
    }

    @Test func aModelThatCantAnswerSaysWhyAndNothingIsSent() async {
        let fake = FakeSummarizer(["- x"])
        let s = sheet(fake, project: nil, apple: .unavailable(.deviceNotEligible))
        #expect(s.problem == "This Mac can't run Apple Intelligence.")
        await s.summarize()
        #expect(fake.asked.isEmpty)
        guard case .failed = s.phase else { Issue.record("not failed"); return }
        fake.error = ChatEngineError.refused
        let claude = sheet(fake, project: nil, preference: .claude, ready: [.claude])
        await claude.summarize()
        #expect(claude.phase == .failed("I can't help with that one.") && fake.asked.last?.engine == .claude)
    }

    @Test func theRowShowsOnlyWithCommentsAndSuggestionsOn() {
        let s = sheet(FakeSummarizer([]), project: nil)
        #expect(s.offersDigest(suggestions: true))
        #expect(!s.offersDigest(suggestions: false))
        #expect(!sheet(FakeSummarizer([]), project: nil, comments: []).offersDigest(suggestions: true))
    }

    // MARK: - The comments' section

    @Test func theSectionsStatesAreTheStudys() async {
        let fake = FakeSummarizer(["NOTHING USEFUL", "- Repro: answer Yes"])
        let s = sheet(fake, project: nil)
        #expect(s.section == .idle)
        await s.summarize()
        #expect(s.section == .nothing)
        await s.summarize()
        #expect(s.section == .proposed && s.read == JiraFixture.thread.count)
        s.keep()
        #expect(s.section == .kept)
        s.editContext()
        #expect(s.section == .proposed && s.proposal == "- Repro: answer Yes")
        s.discard()
        #expect(s.section == .kept && s.draft.context == "- Repro: answer Yes", "Discard while editing leaves what was kept")
        s.removeContext()
        #expect(s.section == .idle)
        let off = sheet(fake, project: nil, apple: .unavailable(.appleIntelligenceNotEnabled))
        #expect(off.section == .unavailable(JiraDigestBlock(line: "Apple Intelligence is off on this Mac.", action: .systemSettings)))
        off.pick(.claude)
        #expect(off.section == .unavailable(JiraDigestBlock(line: "Claude needs an Anthropic API key.", action: .assistant)))
    }

    // MARK: - Words

    @Test func importIsSaidImport() {
        #expect(JiraImportWords.button == "Import…" && JiraImportWords.rowChip == "Import" && JiraImportWords.confirm == "Import")
        #expect(JiraImportWords.triage == "Import and triage" && JiraImportWords.page == "Import")
        #expect(JiraImportWords.caption == "From the issue as Jira has it. Edit anything before it lands; nothing here changes the issue.")
        #expect(JiraImportWords.linked("PLAT-412") == "Linked to PLAT-412")
        #expect(JiraImportWords.done(JiraImported(ticket: UUID(), created: true, name: "LUNA-52"), key: "PLAT-412") == "LUNA-52 is in Intake, linked to PLAT-412.")
        #expect(JiraUnlink.none.title == "Link to a ticket…")
        #expect(JiraCommentDigest.buttonTitle(4) == "Summarize 4 comments" && JiraCommentDigest.buttonTitle(1) == "Summarize 1 comment")
        #expect(JiraCommentDigest.nothingLine == "Nothing in the comments worth adding.")
        #expect(JiraImportWords.idleLine(.onDevice)
                == "Only what helps the work: decisions, constraints, repro steps, links. Read on this Mac when you press it; nothing leaves it.")
        #expect(JiraImportWords.idleLine(.claude)
                == "Only what helps the work: decisions, constraints, repro steps, links. The comments go to Claude only when you press it.")
        #expect(JiraImportWords.workingLine(4, engine: .onDevice) == "Reading 4 comments on this Mac…")
        #expect(JiraImportWords.workingLine(1, engine: .codex) == "Reading 1 comment with Codex…")
        #expect(JiraImportWords.suggested(.onDevice, accounts: AssistantAccounts()) == "Suggested · Apple Intelligence, on this Mac")
        #expect(JiraImportWords.suggested(.claude, accounts: AssistantAccounts(claude: .subscription)) == "Suggested · Claude, via your subscription")
        #expect(JiraImportWords.from(4) == "from 4 comments")
        #expect(JiraImportWords.keptLine == "Context from Jira comments · kept")
        #expect(JiraImportWords.proposalNote == "Kept, it ends the description as “Context from Jira comments”. Edit it first if you like.")
    }

    @Test func theDueChipReadsTheAccountsDay() {
        // 2026-11-04 23:59:59 in São Paulo.
        let due = Date(timeIntervalSince1970: 1_793_847_599)
        let zone = "America/Sao_Paulo"
        func at(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }
        #expect(JiraImportWords.due(due, now: at("2026-11-04T12:00:00-03:00"), timeZone: zone) == JiraDue(text: "Due today 23:59", tone: .today))
        #expect(JiraImportWords.due(due, now: at("2026-11-05T01:00:00-03:00"), timeZone: zone) == JiraDue(text: "Due yesterday 23:59", tone: .overdue))
        #expect(JiraImportWords.due(due, now: at("2026-11-03T09:00:00-03:00"), timeZone: zone).text == "Due tomorrow 23:59")
        #expect(JiraImportWords.due(due, now: at("2026-11-01T09:00:00-03:00"), timeZone: zone).text == "Due Wed 23:59")
        #expect(JiraImportWords.due(due, now: at("2026-10-01T09:00:00-03:00"), timeZone: zone).text == "Due Nov 4")
        #expect(JiraImportWords.due(due, now: at("2026-11-20T09:00:00-03:00"), timeZone: zone) == JiraDue(text: "Due Nov 4", tone: .overdue))
        #expect(JiraImportWords.due(nil, now: Date(), timeZone: nil).text == "Due")
        #expect(JiraImportWords.dueRow(due, timeZone: zone) == "2026-11-04" && JiraImportWords.dueRow(nil, timeZone: zone) == "none")
    }
}
