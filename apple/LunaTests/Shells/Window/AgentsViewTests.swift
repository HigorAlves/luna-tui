import Testing
import SwiftUI
import AppKit
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The Agents window's decisions: what the chips say, when Send is live,
/// how the sidebar filters.
struct AgentsViewTests {
    @Test func everyStatusHasAWordAndABuddyState() {
        for status in [AgentStatus.starting, .idle, .working, .approval, .question, .ended, .failed("x")] {
            #expect(!status.label.isEmpty)
            #expect(status.hex == status.botState.hex)
        }
        #expect(AgentStatus.approval.botState == .approval)
        #expect(AgentStatus.question.botState == .question)
        #expect(AgentStatus.failed("boom").botState == .error)
    }

    /// Xcode's navigator bar: a glyph per mode, Sessions first, each saying its name and key.
    @Test func theModeSwitchIsGlyphsWithTheirNamesAndKeys() {
        let modes = AgentsView.modes(gitBadge: 0)
        #expect(modes.map(\.mode) == [.sessions, .board, .inbox, .git, .jira, .machine], "Sessions first, then the board and the Inbox beside it")
        #expect(modes.map(\.mode.symbol) == ["bubble.left.and.text.bubble.right", "rectangle.split.3x1", "tray", "arrow.triangle.branch", "ticket", "server.rack"])
        #expect(modes.map(\.mode.help) == ["Sessions ⌘1", "Board ⌘2", "Inbox ⌘3", "Git ⌘4", "Jira ⌘5", "Harness ⌘6"])
        #expect(Set(AgentsView.Mode.ordered) == Set(AgentsView.Mode.allCases), "every mode has a place and a key")
        for mode in AgentsView.Mode.ordered { #expect(NSImage(systemSymbolName: mode.symbol, accessibilityDescription: nil) != nil, "\(mode.symbol) is an SF Symbol") }
    }

    @Test func thePickedGlyphIsTheAccentAndTheRestSecondary() {
        for mode in AgentsView.Mode.ordered {
            #expect(WindowModeSwitch.ink(mode, selection: .jira) == (mode == .jira ? .accent : .secondary))
        }
    }

    @Test func gitCarriesTheCountOfPullRequestsThatNeedYouOnItsCorner() {
        #expect(AgentsView.modes(gitBadge: 5).map(\.badge) == [nil, nil, nil, 5, nil, nil])
        #expect(AgentsView.modes(gitBadge: 0, inboxBadge: 4).map(\.badge) == [nil, nil, 4, nil, nil, nil], "the Inbox counts what needs you on its corner")
        #expect(AgentsView.modes(gitBadge: 5).first { $0.mode == .git }?.said == "5 pull requests need you", "VoiceOver says what the count is")
        #expect(AgentsView.modes(gitBadge: 1).first { $0.mode == .git }?.said == "1 pull request needs you")
        #expect(AgentsView.modes(gitBadge: 0).allSatisfy { $0.badge == nil && $0.said == nil })
        #expect(WindowModeSwitch.badgeText(nil) == nil && WindowModeSwitch.badgeText(0) == nil)
        #expect(WindowModeSwitch.badgeText(7) == "7" && WindowModeSwitch.badgeText(120) == "99+")
    }

    /// The row sits just under the traffic lights, not under the hidden toolbar's height; in full screen (no lights) near the top.
    @Test func theRowSitsJustUnderTheTrafficLights() {
        // The lights' middle, half a light, then 10 pt.
        #expect(WindowModeSwitch.top(lights: TrafficLightsMetrics(trailing: 68, centerY: 14)) == 31)
        #expect(WindowModeSwitch.top(lights: TrafficLightsMetrics(trailing: 68, centerY: 26)) == 43, "follows the lights where macOS puts them")
        #expect(WindowModeSwitch.top(lights: nil) == 10)
    }

    /// One row at the sidebar's narrowest, never wrapping: six 28 pt targets in its 200 pt.
    @Test func theRowFitsTheNarrowestSidebar() {
        #expect(CGFloat(AgentsView.Mode.ordered.count) * WindowModeSwitch.target <= AgentsView.sidebarWidth.min - 20)
    }

    @Test func theWindowOpensRoomyWithAReadableSidebar() {
        #expect(AgentsView.openSize.width >= AgentsView.minSize.width && AgentsView.openSize.height >= AgentsView.minSize.height)
        #expect(AgentsView.sidebarWidth.ideal >= 260, "a folder, a branch and a title fit on first open")
        #expect(AgentsView.sidebarWidth.min <= AgentsView.sidebarWidth.ideal && AgentsView.sidebarWidth.ideal <= AgentsView.sidebarWidth.max)
        #expect(AgentsView.inspectorWidth.ideal >= 440, "a card's brief, properties and runs read without a sideways scroll")
        #expect(AgentsView.inspectorWidth.min <= AgentsView.inspectorWidth.ideal && AgentsView.inspectorWidth.ideal <= AgentsView.inspectorWidth.max)
        #expect(AgentsView.openSize.width >= AgentsView.sidebarWidth.ideal + AgentsView.inspectorWidth.ideal + 600, "sidebar, inspector and a board still fit")
    }

    @Test func sendingNeedsAWordAndASessionThatListens() {
        #expect(AgentsView.canSend(draft: "hi", status: .idle))
        #expect(!AgentsView.canSend(draft: "  ", status: .idle))
        for status in [AgentStatus.working, .approval, .question] {
            #expect(AgentsView.canSend(draft: "hi", status: status), "it steers the turn, or waits for the next")
        }
        #expect(AgentsView.canSend(draft: "hi", status: .failed("x")), "a failed turn is no dead end: the next message starts one")
        for status in [AgentStatus.starting, .ended] {
            #expect(!AgentsView.canSend(draft: "hi", status: status))
        }
    }

    /// A turn waiting on the user is still busy: Stop is offered (it denies what
    /// waits), and the branch menu writes nothing (never while the agent works).
    @Test func aTurnWaitingOnTheUserIsBusy() {
        for status in [AgentStatus.working, .approval, .question] { #expect(AgentComposer.isBusy(status)) }
        for status in [AgentStatus.idle, .starting, .ended, .failed("x")] { #expect(!AgentComposer.isBusy(status)) }
        #expect(!AgentComposer.isBusy(nil))
    }

    /// Esc closes the @ palette when it is open; only then does it stop the turn.
    @Test func escClosesThePaletteBeforeItStops() {
        #expect(AgentComposer.stopShortcut(paletteOpen: true) == nil)
        #expect(AgentComposer.stopShortcut(paletteOpen: false) == SwiftUI.KeyboardShortcut(.escape, modifiers: []))
    }

    /// The thread follows a streaming reply only from its end; scrolled up, it stays.
    @Test func theThreadFollowsOnlyFromItsEnd() {
        typealias P = AgentThreadView.ScrollPlace
        let atEnd = P(offset: 600, visible: 400, content: 1000)
        let grown = P(offset: 600, visible: 400, content: 1300)
        #expect(AgentThreadView.pinned(was: true, from: atEnd, to: grown), "the reply grew under a view at the end: still following")
        let up = P(offset: 200, visible: 400, content: 1300)
        #expect(!AgentThreadView.pinned(was: true, from: grown, to: up), "the user scrolled up to read")
        #expect(!AgentThreadView.pinned(was: false, from: up, to: P(offset: 200, visible: 400, content: 1600)), "growing does not pull them down")
        #expect(AgentThreadView.pinned(was: false, from: up, to: P(offset: 1180, visible: 400, content: 1600)), "back near the end: following again")
    }

    /// The agent's thinking is part of its turn, before the reply; a marker ends the turn it fell in.
    @Test func aThoughtIsPartOfItsTurnBeforeTheReply() {
        let model = AgentMessage(marker: .model("Sonnet"))
        let prompt = AgentMessage(role: .user, text: "one")
        let thought = AgentMessage(role: .thought, text: "The held request\nneeds the tool id.")
        let answer = AgentMessage(role: .assistant, text: "Done.")
        let stopped = AgentMessage(marker: .stopped)
        let turns = Turn.split([model, prompt, thought, answer, stopped, AgentMessage(role: .user, text: "two")])
        #expect(turns.count == 2, "a marker before the first prompt opens no turn of its own")
        #expect(turns[0].leading.map(\.id) == [model.id])
        #expect(turns[0].thoughts.map(\.id) == [thought.id] && turns[0].answer?.id == answer.id && turns[0].notes.isEmpty)
        #expect(turns[0].markers.map(\.id) == [stopped.id])
        #expect(Turn.split([model]).first?.leading.map(\.id) == [model.id], "a marker alone still shows")
    }

    @Test func aThoughtSaysHowLongItTook() {
        var prompt = AgentMessage(role: .user, text: "one")
        prompt.sentAt = Date(timeIntervalSinceReferenceDate: 1000)
        var thought = AgentMessage(role: .thought, text: "  The held request\nneeds the tool id.")
        thought.sentAt = Date(timeIntervalSinceReferenceDate: 1012.4)
        #expect(ThoughtRow.seconds(of: thought, in: [prompt, thought]) == 12)
        #expect(ThoughtRow.title(seconds: 12) == "Thought for 12s")
        #expect(ThoughtRow.title(seconds: 0) == "Thought")
        #expect(ThoughtRow.title(seconds: nil) == "Thought")
        #expect(ThoughtRow.seconds(of: thought, in: [thought]) == nil, "nothing before it to count from")
        #expect(ThoughtRow.firstLine(thought.text) == "The held request")
    }

    /// Send now is offered for a line held after Stop or a failure, once the agent rests.
    @Test func sendNowIsOfferedForAHeldLine() {
        #expect(AgentThreadView.canSendNow(waiting: .queued, status: .idle, held: true))
        #expect(AgentThreadView.canSendNow(waiting: .queued, status: .failed("x"), held: true))
        #expect(!AgentThreadView.canSendNow(waiting: .queued, status: .idle, held: false), "not held: it goes by itself")
        #expect(!AgentThreadView.canSendNow(waiting: .queued, status: .working, held: true), "busy: Steer now instead")
        #expect(!AgentThreadView.canSendNow(waiting: .steering, status: .idle, held: true))
    }

    /// "No project" names its folder; the folder is made only with the first message.
    @Test func aChatsFolderIsMadeOnlyWhenItsFirstMessageGoes() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("luna-chats-\(UUID().uuidString)").appendingPathComponent("Luna")
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let folder = ProjectPicker.newChatFolder(root: root)
        #expect(ProjectPicker.isChatFolder(folder))
        #expect(!FileManager.default.fileExists(atPath: folder.path), "clicking No project makes nothing")
        try ProjectPicker.prepare(folder)
        #expect(FileManager.default.fileExists(atPath: folder.path))
        let elsewhere = root.deletingLastPathComponent().appendingPathComponent("mine")
        try ProjectPicker.prepare(elsewhere)
        #expect(!FileManager.default.fileExists(atPath: elsewhere.path), "the user's own folder is never made")
    }

    @Test func theChipsSayWhatWillAnswerAndHow() {
        let models = AgentKind.claudeCode.builtInModels
        #expect(AgentComposer.modelChip(chosen: nil, reported: nil, models: models) == "Default")
        #expect(AgentComposer.modelChip(chosen: "sonnet", reported: nil, models: models) == "Sonnet")
        #expect(AgentComposer.modelChip(chosen: nil, reported: "claude-fable-5-1", models: models) == "Default · claude-fable-5-1")
        #expect(AgentComposer.modelChip(chosen: "gpt-6-luna", reported: nil, models: []) == "gpt-6-luna")
        #expect(AgentComposer.modeChip(.claudeCode, mode: "default") == "Standard")
        #expect(AgentComposer.modeChip(.claudeCode, mode: "acceptEdits") == "Accept edits")
        #expect(AgentComposer.modeChip(.claudeCode, mode: "plan") == "Plan mode")
        #expect(AgentComposer.modeChip(.claudeCode, mode: "bypassPermissions") == "Full access")
        #expect(AgentComposer.modeChip(.codex, mode: "workspace-write") == "Standard")
        #expect(AgentComposer.modeChip(.codex, mode: "read-only") == "Read only")
        #expect(AgentComposer.modes(.claudeCode).first?.id == "default" && AgentComposer.modes(.codex).first?.id == "workspace-write",
                "a session starts on Standard, never on Full access")
        #expect(AgentComposer.modeSymbol("bypassPermissions") == "lock.open" && AgentComposer.modeSymbol("acceptEdits") == "pencil")
        #expect(AgentComposer.modes(.codex).allSatisfy { !$0.detail.isEmpty }, "every row describes itself")
    }

    @Test func theSidebarSearchKeepsMatchingRowsAndTheirGroup() {
        let a = AgentSession(id: UUID(), kind: .claudeCode, cwd: URL(fileURLWithPath: "/w/luna-notch"), title: "Fix idle cost test")
        let b = AgentSession(id: UUID(), kind: .codex, cwd: URL(fileURLWithPath: "/w/site"), title: "Port island css")
        let groups = SessionGroups.make(own: [a, b], terminal: [])
        #expect(AgentSidebar.filter(groups: groups, query: "idle").flatMap(\.rows).map(\.title) == ["Fix idle cost test"])
        #expect(AgentSidebar.filter(groups: groups, query: "SITE").map(\.title) == ["site"])
        #expect(AgentSidebar.filter(groups: groups, query: "  ").count == 2)
        #expect(AgentSidebar.filter(groups: groups, query: "zzz").isEmpty)
    }

    /// One setting sizes the thread: everything else follows it.
    @Test func theTextSizeDrivesEveryOtherSize() {
        let t = AgentTypography(base: 14)
        #expect(t.body == 14 && t.small == 12 && t.code == 13 && t.heading == 15)
        #expect(AgentTypography(base: 20).small == 18)
        #expect(AgentTypography(base: 9).body == AgentTypography.range.lowerBound, "clamped to the range Settings offers")
        #expect(AgentTypography(base: 40).body == AgentTypography.range.upperBound)
    }

    @Test func theHeroGreetsByTheHourAndName() {
        #expect(HeroGreeting.line(name: "Higor", hour: 9) == "Good morning, Higor.")
        #expect(HeroGreeting.line(name: "Higor", hour: 15) == "Good afternoon, Higor.")
        #expect(HeroGreeting.line(name: "", hour: 20) == "Good evening.")
        #expect(HeroGreeting.line(name: "Higor", hour: 2) == "Still up, Higor.")
        #expect(HeroGreeting.prompt(buddy: "Luna", agent: "Codex") == "Luna is listening. What should Codex work on?")
        #expect(HeroGreeting.suggestions(for: nil).count == 3)
        #expect(HeroGreeting.suggestions(for: URL(fileURLWithPath: "/w/luna-notch")).first == "Explain luna-notch to me")
    }

    /// A terminal session's inspector says what the mod knows, names only.
    @Test func theTerminalInspectorReadsTheTask() {
        let task = AgentTask(id: "claude_abc", name: "luna", color: "#000", state: .working,
                             steps: ["Read · a.swift", "Run · ls", "Edit · a.swift", "Write · b.swift", "Edit · a.swift", "Run · npm test"],
                             source: .claudeCode, sessionCwd: "/w/luna", terminalBundleId: "com.mitchellh.ghostty",
                             context: ContextUsage(tokens: 1, window: 10, percent: 10), costUSD: 2, model: "claude-sonnet-5-5", permissionMode: "plan")
        #expect(TerminalFacts.commands(from: task.steps) == ["ls", "npm test"])
        #expect(TerminalFacts.files(from: task.steps) == ["a.swift", "b.swift"])
        let rows = TerminalFacts.rows(for: task)
        #expect(rows.map(\.label) == ["Agent", "Model", "Mode", "Context", "Cost", "Session id", "Folder", "Terminal"])
        #expect(rows[2].value == "Plan mode" && rows[3].value == "10 %" && rows[5].value == "abc" && rows[7].value == "Ghostty")
    }

    @Test func attachmentsAreNamedListedAndSentAsAFooter() {
        let a = URL(fileURLWithPath: "/w/shot.png"), b = URL(fileURLWithPath: "/x/shot.png"), c = URL(fileURLWithPath: "/w/notes.md")
        #expect(Attachments.names([a, b, c]) == ["shot.png", "shot-2.png", "notes.md"])
        #expect(Attachments.commands([a]).first == AgentCommand(name: "shot.png", description: "/w", isSkill: false, path: "/w/shot.png", symbol: "paperclip"))
        #expect(Attachments.compose(text: "fix @shot.png", attachments: [a, c]) == "fix @shot.png\n\nAttached files (read them as needed):\n- @shot.png: /w/shot.png\n- @notes.md: /w/notes.md")
        #expect(Attachments.compose(text: "plain", attachments: []) == "plain")
    }

    @Test func effortAndTerminalChipsSpeakClaudeCodesCommands() {
        #expect(AgentComposer.efforts(.claudeCode).map(\.id) == ["default", "low", "medium", "high", "xhigh", "max"])
        #expect(AgentComposer.efforts(.codex).map(\.id) == ["default", "low", "medium", "high"])
        #expect(AgentComposer.effortChip(.claudeCode, effort: nil) == "Default effort")
        #expect(AgentComposer.effortChip(.claudeCode, effort: "xhigh") == "Extra high")
        #expect(AgentComposer.modes(.claudeCode).map(\.id) == ["default", "acceptEdits", "auto", "plan", "bypassPermissions"])
        #expect(AgentComposer.terminalCommand(model: "sonnet") == "/model sonnet")
        #expect(AgentComposer.terminalCommand(effort: "high") == "/effort high")
    }

    /// A session's own list keeps its order and takes the catalog's descriptions.
    @Test func reportedCommandsBorrowTheCatalogsDescriptions() {
        let reported = [AgentCommand(name: "orc:plan", description: "", isSkill: true), AgentCommand(name: "mine", description: "", isSkill: false)]
        let catalog = [AgentCommand(name: "orc:plan", description: "Plan a feature", isSkill: true, path: "/p")]
        let merged = AgentSessionStore.commands(reported: reported, catalog: catalog)
        #expect(merged.map(\.description) == ["Plan a feature", ""])
        #expect(AgentSessionStore.commands(reported: [], catalog: catalog) == catalog)
    }

    /// The first message starts the session: the hero needs a folder and a word.
    @Test func theHeroSendsOnlyWithAFolderAndAWord() {
        #expect(!AgentComposer.heroCanSend(draft: "do it", folder: nil))
        #expect(!AgentComposer.heroCanSend(draft: " ", folder: URL(fileURLWithPath: "/w")))
        #expect(AgentComposer.heroCanSend(draft: "do it", folder: URL(fileURLWithPath: "/w")))
    }
}
