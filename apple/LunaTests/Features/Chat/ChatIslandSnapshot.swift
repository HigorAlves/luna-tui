import Testing
import SwiftUI
import AppKit
@testable import Luna
import LunaCore
import LunaDesign
import LunaRuntime
@testable import BuddyEngine

/// Renders the Chat tab to PNGs for a person to compare with the Chat study
/// (docs/design/island/island-redesign.html, "Chat"; the canvas's NotchChat
/// board): a fresh chat, the engine menu, an answer about Luna as the
/// Inbox's rows, a read window with work and a DO line, tickets shown before
/// they are kept, Do, and nothing to answer with. Everything is handed in;
/// no model runs and nothing is read or sent. Opt-in:
/// `TEST_RUNNER_LUNA_SNAPSHOT_DIR=/some/dir xcodebuild test -only-testing:LunaTests/ChatIslandSnapshot`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"] != nil), .tags(.snapshot))
struct ChatIslandSnapshot {
    private func write(_ view: some View, _ name: String) throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"]!)
        NSAppearance.current = NSAppearance(named: .darkAqua)
        let renderer = ImageRenderer(content: view.environment(\.colorScheme, .dark).lunaEnvironment())
        renderer.scale = 2
        let image = try #require(renderer.nsImage)
        let png = try #require(image.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0) }?.representation(using: .png, properties: [:]))
        try png.write(to: dir.appendingPathComponent("\(name).png"))
    }

    /// The island as it opens, with the chat's view given its route, menu and other engine.
    private func island(_ state: IslandState, route: AssistantRoute, engines: [NotchChat.Engine], other: AssistantEngine?) -> some View {
        let height = IslandConst.viewLayouts[state.view]!.height
        return ZStack(alignment: .topLeading) {
            IslandShape(width: IslandConst.expandedWidth, height: height, cornerRadius: IslandConst.expandedCorner, topRadius: 0).fill(Color.black)
            VStack(spacing: 0) {
                IslandHeader(state: state).frame(height: IslandContentView.headerHeight)
                PromptView(state: state, route: route, engines: engines, other: .some(other), still: true)
                    .frame(height: IslandViewStack.height(of: state.view))
                    .padding(.horizontal, IslandContentView.sideInset)
            }
            .padding(.top, IslandContentView.topInset)
            .foregroundColor(Color(hex: "#F3F7FC"))
            .frame(width: IslandConst.expandedWidth, height: height, alignment: .top)
            BotPlacement(state: state, islandW: IslandConst.expandedWidth, islandH: height)
        }
        .frame(width: IslandConst.expandedWidth, height: height, alignment: .topLeading)
        .padding(20)
        .background(Color(hex: "#5B5A82"))
    }

    private func ago(_ s: TimeInterval) -> Date { Date().addingTimeInterval(-s) }

    private func sources(_ now: Date) -> InboxQueue.Sources {
        var s = InboxQueue.Sources(now: now)
        s.approvals = [ApprovalInfo(sessionId: "codex-1", tool: "Bash", command: "xcodebuild test", since: ago(40))]
        let plan = UUID()
        s.board = [Inbox.Item(kind: .waiting, taskId: plan, since: ago(3120), ticket: "LUNA-48", text: "waits on you: Board: fixed stages")]
        s.tickets[plan] = InboxQueue.Ticket(display: "LUNA-48", title: "Board: fixed stages", project: "luna-notch", stage: "Triage",
                                            estimateMinutes: 180)
        var review = GitHubPullRequest(repository: "acme/pandacode", number: 212, title: "Warm agents keep their MCP host between turns",
                                       url: URL(string: "https://github.com/acme/pandacode/pull/212")!, author: "mkato", branch: "warm",
                                       isDraft: false, updatedAt: ago(12 * 60), checks: .passing, review: .required, hasConflicts: false)
        review.createdAt = ago(12 * 60)
        s.reviews = [review]
        s.askers["codex-1"] = InboxQueue.Asker(who: "Codex assistant", project: "luna-notch")
        return s
    }

    @Test func render() throws {
        let state = IslandState.shared, inbox = InboxDeck.shared, deck = ChatDeck.shared, store = BoardStore.shared
        let saved = (state.mode, state.view, inbox.source, state.chatHistory, state.promptContext, state.tasks,
                     state.assistantEngine, state.chatMode, state.chatError)
        defer {
            inbox.source = saved.2
            state.chatEngineMenu = false
            deck.dropTickets()
            (state.chatHistory, state.promptContext, state.tasks, state.assistantEngine, state.chatMode, state.chatError) =
                (saved.3, saved.4, saved.5, saved.6, saved.7, saved.8)
            state.setMode(saved.0); state.setView(saved.1)
        }
        let fixed = sources(Date())
        inbox.source = { now in var s = fixed; s.now = now; return s }
        var hook = AgentTask(id: "claude_hook", name: "Hook state hardening", color: IslandConst.colorForProject("luna-notch"),
                             state: .working, stepIndex: 0, steps: ["Edit HookServer.swift"], source: .claudeCode)
        hook.sessionCwd = "/Users/me/Developer/luna-notch"
        state.tasks = [hook]
        state.assistantEngine = .auto
        state.chatMode = .ask
        state.chatError = nil
        state.setMode(.expanded)
        let onMac = AssistantRoute.engine(.onDevice, notice: nil)
        let engines = NotchChat.engines(apple: .available, privateCloudSupported: true, privateCloudOn: true, ready: [.claude, .codex],
                                        accounts: AssistantAccounts(claude: .apiKey, codex: .subscription), chosen: .auto)

        // 1 · A fresh chat: what "this" would read, three suggestions, the composer.
        state.chatHistory = []
        state.promptContext = .window(appName: "Xcode", title: "luna-notch — HookServer.swift", url: nil)
        state.setView(.prompt)
        try write(island(state, route: onMac, engines: engines, other: .claude), "chat-1-fresh")

        // 2 · Who answers: the engine menu, open.
        state.chatEngineMenu = true
        try write(island(state, route: onMac, engines: engines, other: .claude), "chat-2-engines")
        state.chatEngineMenu = false

        // 3 · An answer about Luna: the Inbox's rows.
        state.promptContext = nil
        var reply = ChatMessage(role: .assistant, content: "Three things. The command is quickest; the plan has waited longest.",
                                engine: .onDevice)
        reply.about = .everything
        reply.seconds = 0.8
        state.chatHistory = [ChatMessage(role: .user, content: "What's waiting on me?"), reply]
        state.setView(.prompt)
        try write(island(state, route: onMac, engines: engines, other: .claude), "chat-3-answer")

        // 4 · With a window read: work from the answer, and a DO line.
        let project = store.addProject(named: "luna-notch")
        defer { store.update { $0.projects.removeAll { $0.id == project.id } }; ProjectFolders.shared.set(nil, for: project.id) }
        ProjectFolders.shared.set(URL(fileURLWithPath: "/tmp/luna-notch"), for: project.id)
        let page = WindowText(appName: "Safari", bundleId: "com.apple.Safari", kind: .page, text: "…")
        state.promptContext = .window(appName: "Safari", title: "Swift concurrency migration guide", url: "https://swift.org/migration", text: page)
        var read = ChatMessage(role: .assistant, content: "Two things apply to Luna: mark the poller's callbacks @Sendable, and move LineProcess's buffer behind an actor. The rest is done already.",
                               engine: .privateCloud)
        read.saw = .whole(.page)
        read.seconds = 2.1
        let offer = NotchChat.Offer(words: "put Safari left and Xcode right", phrase: "that's moving windows")
        state.chatHistory = [ChatMessage(role: .user, content: "what in this do we still need to do for Swift 6?"), read,
                             ChatMessage(role: .user, content: offer.words), ChatMessage(role: .assistant, content: "", offer: offer)]
        try write(island(state, route: .engine(.privateCloud, notice: nil), engines: engines, other: .claude), "chat-4-read")

        // 5 · The tickets, shown before any is made.
        deck.proposeTickets(reply: read, question: "what in this do we still need to do for Swift 6?")
        state.chatHistory = Array(state.chatHistory.prefix(2))
        try write(island(state, route: .engine(.privateCloud, notice: nil), engines: engines, other: .claude), "chat-5-tickets")
        deck.dropTickets()

        // 6 · Do: the words go to Luna Actions.
        state.chatHistory = []
        state.promptContext = nil
        state.chatMode = .do
        state.setView(.prompt)
        try write(island(state, route: onMac, engines: engines, other: nil), "chat-6-do")
        state.chatMode = .ask

        // 7 · Nothing can answer: one row says why and where to fix it.
        try write(island(state, route: .unavailable(.apple(.appleIntelligenceNotEnabled)), engines: engines, other: nil),
                  "chat-7-unavailable")

        // 8 · A Claude reply in Auto: the footer says it saw the app and title only.
        var claude = ChatMessage(role: .assistant, content: "It returns nil: the guard on the first line exits before the loop runs.",
                                 engine: .claude)
        claude.saw = .nameOnly
        claude.seconds = 1.4
        state.promptContext = .window(appName: "Xcode", title: "luna-notch — HookServer.swift", url: nil)
        state.chatHistory = [ChatMessage(role: .user, content: "What does this function return when the list is empty?"), claude]
        try write(island(state, route: .engine(.claude, notice: nil), engines: engines, other: .codex), "chat-8-claude")
    }
}
