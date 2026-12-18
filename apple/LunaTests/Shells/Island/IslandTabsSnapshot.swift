import Testing
import LunaCore
import LunaDesign
import SwiftUI
import AppKit
import SwiftData
@testable import BuddyEngine
@testable import Luna

/// Renders every island tab to a PNG for a person to compare with
/// docs/design/island/island-redesign.html. Opt-in:
/// `TEST_RUNNER_LUNA_SNAPSHOT_DIR=/some/dir xcodebuild … test -only-testing:LunaTests/IslandTabsSnapshot`.
///
/// It runs inside the test host, whose calendar service may replace the
/// sample events with the real ones while it renders; the PNGs stay local.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"] != nil), .tags(.snapshot))
struct IslandTabsSnapshot {

    private func write(_ view: some View, _ name: String) throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"]!)
        NSAppearance.current = NSAppearance(named: .darkAqua)
        let renderer = ImageRenderer(content: view.environment(\.colorScheme, .dark).lunaEnvironment())
        renderer.scale = 2
        let image = try #require(renderer.nsImage)
        let png = try #require(image.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0) }?
            .representation(using: .png, properties: [:]))
        try png.write(to: dir.appendingPathComponent("\(name).png"))
    }

    private func island(_ state: IslandState, height: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            IslandShape(width: IslandConst.expandedWidth, height: height, cornerRadius: IslandConst.expandedCorner, topRadius: 0).fill(Color.black)
            IslandContentView(state: state).frame(width: IslandConst.expandedWidth, height: height)
                .environment(\.sessionFeedStill, true)
            BotPlacement(state: state, islandW: IslandConst.expandedWidth, islandH: height)
        }
        .frame(width: IslandConst.expandedWidth, height: height, alignment: .topLeading)
        .padding(20)
        .background(Color(hex: "#3B4A5E"))
    }

    private func session(_ name: String, _ state: BotState, steps: [String], index: Int, cost: Double, ctx: Int) -> AgentTask {
        var t = AgentTask(id: "claude_\(name)", name: name, color: IslandConst.colorForProject(name), state: state,
                          stepIndex: index, steps: steps, source: .claudeCode)
        t.lastActivity = Date().addingTimeInterval(-90)
        t.context = ContextUsage(tokens: ctx * 2000, window: 200_000, percent: ctx)
        t.costUSD = cost
        t.model = "claude-opus-5-5"
        t.permissionMode = "acceptEdits"
        t.sessionCwd = "/Users/me/Developer/\(name)"
        return t
    }

    private func event(_ title: String, inMinutes m: Double, length: Double = 30, color: String) -> CalendarEventItem {
        let start = Date().addingTimeInterval(m * 60)
        return CalendarEventItem(id: title, title: title, startDate: start, endDate: start.addingTimeInterval(length * 60),
                                 isAllDay: false, colorHex: color)
    }

    private func pr(_ repo: String, _ n: Int, _ title: String, checks: GitHubPullRequest.Checks = .passing,
                    review: GitHubPullRequest.Review = .none, author: String = "HigorAlves", hoursAgo: Double = 3) -> GitHubPullRequest {
        GitHubPullRequest(repository: repo, number: n, title: title,
                          url: URL(string: "https://github.com/\(repo)/pull/\(n)")!, author: author, branch: "b\(n)",
                          isDraft: false, updatedAt: Date().addingTimeInterval(-hoursAgo * 3600),
                          checks: checks, review: review, hasConflicts: false)
    }

    /// The closed island's right side, one strip per rung.
    @Test func renderClosedRungs() throws {
        let at = Date().addingTimeInterval(5400)
        let rungs: [CompactRung] = [.needsYou(count: 3, lit: false), .needsYou(count: 1, lit: true), .error,
                                    .limited(resetsAt: at),
                                    .working(since: Date().addingTimeInterval(-134), count: 2, phase: nil),
                                    .working(since: Date().addingTimeInterval(-72), count: 1, phase: .init(index: 3, total: 5)),
                                    .meeting(minutes: 5, colorHex: "#3B82F6"),
                                    .timebox(title: "Session window redesign", minutesLeft: 48, progress: 0.47), .done,
                                    .nearLimit(percent: 84), .parked(count: 2), .rest(.nextEvent(at)), .rest(.planUsage(42))]
        let strips = VStack(spacing: 6) {
            ForEach(Array(rungs.enumerated()), id: \.offset) { _, rung in
                ZStack(alignment: .trailing) { Color.black; CompactNowSlot(rung: rung).padding(.trailing, IslandConst.earInset) }
                    .frame(width: IslandConst.earWidth, height: 32)
                    .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: 10, bottomTrailingRadius: 10))
            }
        }
        .padding(12)
        .background(Color(hex: "#3B4A5E"))
        try write(strips, "closed-rungs")
    }

    /// The closed island whole, as the boards draw it: the buddy in the left
    /// ear, the rung in the right, and the focus bubble beside it.
    @Test func renderClosedIslands() throws {
        let state = IslandState.shared
        let notch = CGSize(width: IslandConst.notchWidth, height: IslandConst.notchHeight)
        let (w, h) = islandSize(mode: .compact, view: .overview)
        func closed(_ rung: CompactRung, bubble: String? = nil, note: String? = nil) -> some View {
            HStack(spacing: FocusBubble.gap) {
                ZStack(alignment: .topLeading) {
                    IslandShape(width: w, height: h, cornerRadius: IslandConst.roundedCorner, topRadius: 0).fill(Color.black)
                    // The camera housing, outlined as the boards draw it.
                    RoundedRectangle(cornerRadius: 10).stroke(Color.white.opacity(0.14))
                        .frame(width: notch.width, height: notch.height).offset(x: (w - notch.width) / 2)
                    // The buddy in the left ear: a stand-in, as `ImageRenderer`
                    // cannot draw the live canvas's Core Animation ring.
                    RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color(hex: state.theme.island))
                        .frame(width: 20, height: 20)
                        .position(x: botPosition(mode: .compact, view: .overview, islandW: w, islandH: h, uploadProgress: 0).0, y: h / 2)
                    CompactNowSlot(rung: rung).padding(.trailing, IslandConst.earInset)
                        .frame(width: w, height: h, alignment: .trailing)
                }
                .frame(width: w, height: h)
                if let bubble { FocusBubbleView(display: bubble, phase: .focus, note: note) }
            }
            .frame(width: w + 140, height: h, alignment: .leading)
        }
        let picture = VStack(alignment: .leading, spacing: 10) {
            closed(.needsYou(count: 3, lit: false))
            closed(.working(since: Date().addingTimeInterval(-72), count: 1, phase: .init(index: 3, total: 5)))
            closed(.working(since: Date().addingTimeInterval(-30), count: 2, phase: nil))
            closed(.meeting(minutes: 5, colorHex: "#3B82F6"))
            closed(.timebox(title: "Session window redesign", minutesLeft: 48, progress: 0.47))
            closed(.needsYou(count: 3, lit: false), bubble: "18:42")
            closed(.meeting(minutes: 5, colorHex: "#3B82F6"), bubble: "18:42")
            closed(.rest(.nothing), bubble: "18:42", note: "3 held")
        }
        .padding(14)
        .background(LinearGradient(colors: [Color(hex: "#4B4F73"), Color(hex: "#A88FB0")], startPoint: .topLeading, endPoint: .bottomTrailing))
        try write(picture, "closed-islands")
    }

    /// The header with and without a camera, three need you.
    @Test func renderHeaders() throws {
        let state = IslandState.shared
        let saved = (state.pendingApprovalCount, state.pendingApproval, state.hasCamera, state.view, state.mode, state.tasks)
        defer {
            (state.pendingApprovalCount, state.pendingApproval, state.hasCamera) = (saved.0, saved.1, saved.2)
            state.tasks = saved.5
            state.setMode(saved.4); state.setView(saved.3)
        }
        state.pendingApproval = ApprovalInfo(sessionId: "claude_a", tool: "Bash", command: "xcodebuild test")
        state.pendingApprovalCount = 3
        state.tasks = [session("luna", .working, steps: ["Edit HookServer.swift"], index: 0, cost: 1.4, ctx: 38)]
        state.setMode(.expanded)
        state.setView(.overview)
        for camera in [true, false] {
            state.hasCamera = camera
            let header = ZStack(alignment: .top) {
                IslandShape(width: IslandConst.expandedWidth, height: 44, cornerRadius: 14, topRadius: 0).fill(Color.black)
                if camera {
                    RoundedRectangle(cornerRadius: 10).stroke(Color.white.opacity(0.2))
                        .frame(width: state.notchWidth, height: 32)
                }
                IslandHeader(state: state).frame(width: IslandConst.expandedWidth, height: IslandContentView.headerHeight)
                    .offset(y: IslandContentView.topInset - 3)
            }
            .frame(width: IslandConst.expandedWidth, height: 44)
            .padding(12).background(Color(hex: "#3B4A5E"))
            try write(header, camera ? "header-camera" : "header-no-camera")
        }
    }

    /// One integration card per state, drawn from values: no Keychain.
    @Test func renderIntegrationCards() throws {
        let now = Date()
        let rows = IntegrationFeed.rows(vercel: [
            VercelDeployment(id: "1", projectName: "luna-site", url: "luna.vercel.app", state: "BUILDING",
                             createdAt: now.addingTimeInterval(-60), commitMessage: "feat: new island study", branch: "main"),
            VercelDeployment(id: "2", projectName: "luna-docs", url: "docs.vercel.app", state: "READY",
                             createdAt: now.addingTimeInterval(-7200), commitMessage: "docs: privacy page", branch: "main"),
            VercelDeployment(id: "3", projectName: "gather-web", url: "g.vercel.app", state: "ERROR",
                             createdAt: now.addingTimeInterval(-18000), commitMessage: "fix billing types", branch: "dev"),
        ], now: now)
        let cards = VStack(spacing: 8) {
            ForEach(Array([IntegrationFeed.Content.rows(rows), .empty, .notConfigured, .error("Vercel: invalid token")].enumerated()),
                    id: \.offset) { _, content in
                IntegrationCard(integration: .vercel, kind: "Deployments", content: content, back: {}, setUp: {})
                    .frame(width: 524, height: 98)
            }
        }
        .padding(12)
        .background(Color.black)
        try write(cards, "integration-cards")
    }

    @Test func render() throws {
        let state = IslandState.shared
        let saved = (state.tasks, state.focusId, state.calendarEvents, state.calendarAccess, state.githubSnapshot,
                     state.rateLimits, state.chatHistory, state.pendingApproval, state.pendingQuestion, state.mode, state.view)
        defer {
            (state.tasks, state.focusId, state.calendarEvents, state.calendarAccess, state.githubSnapshot,
             state.rateLimits, state.chatHistory, state.pendingApproval, state.pendingQuestion) =
                (saved.0, saved.1, saved.2, saved.3, saved.4, saved.5, saved.6, saved.7, saved.8)
            state.setMode(saved.9); state.setView(saved.10)
        }

        let korus = session("korus", .approval, steps: ["Read schema.prisma", "Edit migrations/0042.sql", "Bash · npm run migrate"], index: 2, cost: 1.84, ctx: 61)
        let luna = session("luna", .working, steps: ["Read BuddyTheme.swift", "Edit IslandRootView.swift", "Run the test suite", "Edit SPEC.md"], index: 1, cost: 4.12, ctx: 38)
        let sbe = session("sbe hub", .finished, steps: ["Edit api/routes.ts", "Run tests"], index: 1, cost: 0.62, ctx: 22)
        state.tasks = [korus, luna, sbe]
        state.focusId = luna.id
        state.rateLimits = [RateLimitWindow(kind: "five_hour", percentUsed: 64, resetsAt: Date().addingTimeInterval(5400)),
                            RateLimitWindow(kind: "seven_day", percentUsed: 31, resetsAt: Date().addingTimeInterval(86400 * 3))]
        state.calendarAccess = .authorized
        state.calendarEvents = [event("Standup", inMinutes: 8, length: 15, color: "#F59E0B"),
                                event("Design review", inMinutes: 130, length: 60, color: "#60A5FA"),
                                event("1:1 with Ana", inMinutes: 250, color: "#34D399"),
                                event("Planning", inMinutes: 60 * 24 + 60, length: 60, color: "#A78BFA")]
        state.githubSnapshot = GitHubSnapshot(
            login: "HigorAlves", myPullRequests: [pr("HigorAlves/luna", 12, "feat(theme): each buddy brings its own light and dark theme", checks: .failing, hoursAgo: 0.3),
                             pr("HigorAlves/luna", 9, "Character design studies", review: .approved),
                             pr("Orchid/gatherapi", 879, "feat(billing): payout settlement", checks: .running)],
            myPullRequestCount: 3,
            reviewRequests: [pr("viapeople/Discover", 2187, "fix(cycles): keep self responses out of averages", review: .required, author: "ana-dev", hoursAgo: 1),
                             pr("HigorAlves/Foundry", 536, "build: bump axios from 1.19.0 to 1.20.0", author: "dependabot", hoursAgo: 20)],
            reviewRequestCount: 2)
        state.chatHistory = [ChatMessage(role: .user, content: "What does this function return when the list is empty?"),
                             ChatMessage(role: .assistant, content: "It returns nil: the guard on the first line exits before the loop runs.")]
        state.pendingApproval = ApprovalInfo(sessionId: korus.id, tool: "Bash", command: "npm run migrate")
        let savedUsage = state.usageDays
        defer { state.usageDays = savedUsage }
        state.usageDays = [3.2, 5.1, 0, 4.4, 6.8, 2.2, 0, 7.9, 5.5, 3.3, 8.1, 4.0, 5.9, 6.58].enumerated().map { i, cost in
            let d = Calendar.current.date(byAdding: .day, value: i - 13, to: Date())!
            var day = UsageDay(date: UsageTracker.dayString(from: d), byModel: [:])
            day.costByProject = cost > 0 ? ["luna": cost] : [:]
            return day
        }
        state.setMode(.expanded)

        let views: [IslandView] = [.overview, .empty, .inbox, .plan, .claude, .session, .pomodoro, .prompt,
                                   .upload, .settings, .error, .finished, .mail, .note]
        for v in views {
            if v == .empty { state.tasks = [] } else if state.tasks.isEmpty { state.tasks = [korus, luna, sbe] }
            // The Sessions tab reads the kept list, worked out a turn after a change: now, for the render.
            NotchSessionsLive.shared.refresh()
            if v == .plan {
                state.calendarEvents = [event("Standup", inMinutes: 8, length: 15, color: "#F59E0B"),
                                        event("Design review", inMinutes: 130, length: 60, color: "#60A5FA"),
                                        event("1:1 with Ana", inMinutes: 250, color: "#34D399")]
                state.calendarLoaded = true
            }
            state.setView(v)
            // The chat with its history is the conversation, at the session's height.
            let h = IslandConst.viewLayouts[state.view]!.height
            try write(island(state, height: h), "tab-\(state.view.rawValue)")
        }
    }

    /// Today in NotchToday's three states: a block under way, a meeting in
    /// five minutes over a running focus, and the day done.
    @Test func renderToday() throws {
        let state = IslandState.shared
        let store = BoardStore.shared
        let engine = PomodoroEngine.shared
        let saved = (state.tasks, state.calendarEvents, state.calendarAccess, state.planNudge, state.mode, state.view, store.board)
        defer {
            (state.tasks, state.calendarEvents, state.calendarAccess, state.planNudge) = (saved.0, saved.1, saved.2, saved.3)
            state.setMode(saved.4); state.setView(saved.5)
            store.update { $0 = saved.6 }
            engine.stop()
        }
        state.tasks = []
        state.planNudge = nil
        state.calendarAccess = .authorized
        let nowMinute = TodayPlan.minute(of: Date())
        func meeting(_ title: String, inMinutes m: Double, length: Double = 30, link: Bool = true) -> CalendarEventItem {
            var e = event(title, inMinutes: m, length: length, color: "#3B82F6")
            if link { e.joinURL = URL(string: "https://meet.google.com/abc-defg-hij") }
            e.calendarName = "Work"
            return e
        }
        func seed(blockStartsAgo: Int) {
            store.update { $0 = Board() }
            let block = store.addTask(title: "Session window redesign", column: BoardStage.build.rawValue, day: store.today,
                                      startMinute: nowMinute - blockStartsAgo, estimate: 90, priority: .medium)
            store.edit(block.id) { t in
                t.runs = [BoardRun(id: UUID(), agentSessionId: "s", kind: .claudeCode, startedAt: Date().addingTimeInterval(-1800))]
                t.runs[0].phaseIndex = 3; t.runs[0].totalPhases = 5
            }
            store.addTask(title: "Review PR #27", column: BoardStage.verify.rawValue, day: store.today, startMinute: nowMinute + 138, estimate: 60, labels: ["Ship"])
            let plan = store.addTask(title: "Board: fixed stages", column: BoardStage.triage.rawValue, day: store.today, startMinute: nowMinute + 198, estimate: 60)
            store.edit(plan.id) { $0.acceptance = [BoardCheck(text: "Eight stages, never renamed")] }
            store.addTask(title: "Usage: realpath fix", day: store.today, estimate: 45)
        }
        state.setMode(.expanded)
        state.setView(.plan)

        seed(blockStartsAgo: 42)
        state.calendarEvents = [meeting("Standup", inMinutes: 12), meeting("1:1 with design", inMinutes: 318)]
        try write(island(state, height: IslandConst.read), "tab-plan-block")

        seed(blockStartsAgo: 85)
        state.calendarEvents = [meeting("Standup", inMinutes: 5), meeting("1:1 with design", inMinutes: 318)]
        engine.startFocus(minutes: 25)
        try write(island(state, height: IslandConst.read), "tab-plan-meeting")
        engine.stop()

        store.update { $0 = Board() }
        for title in ["Release notes", "Review PR #25", "Plan spec", "Answer the accountant", "Session window redesign"] {
            let t = store.addTask(title: title, day: store.today, estimate: 30)
            store.setDone(t.id, true)
        }
        store.addTask(title: "Usage: realpath fix", day: BoardLogic.day(store.today, plus: 1), estimate: 45)
        let tomorrow9 = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: Date()))!.addingTimeInterval(9.5 * 3600)
        state.calendarEvents = [CalendarEventItem(id: "planning", title: "Planning", startDate: tomorrow9, endDate: tomorrow9.addingTimeInterval(3600),
                                                  isAllDay: false, colorHex: "#3B82F6")]
        try write(island(state, height: IslandConst.read), "tab-plan-day-done")
    }

    /// Home in NotchHome's three states — several sessions, one session's
    /// hero, nothing running — and the Digest line after an absence.
    @Test func renderHome() throws {
        let state = IslandState.shared
        let store = BoardStore.shared
        let saved = (state.tasks, state.focusId, state.calendarEvents, state.githubSnapshot, state.rateLimits,
                     state.pendingApproval, state.mode, state.view, store.board, state.digest, state.lastFinished, state.usageDays)
        defer {
            (state.tasks, state.focusId, state.calendarEvents, state.githubSnapshot, state.rateLimits, state.pendingApproval) =
                (saved.0, saved.1, saved.2, saved.3, saved.4, saved.5)
            state.setMode(saved.6); state.setView(saved.7)
            store.update { $0 = saved.8 }
            (state.digest, state.lastFinished, state.usageDays) = (saved.9, saved.10, saved.11)
        }
        var standup = event("Standup", inMinutes: 12, length: 30, color: "#3B82F6")
        standup.joinURL = URL(string: "https://meet.google.com/abc-defg-hij")
        state.calendarEvents = [standup]
        state.githubSnapshot = nil
        state.rateLimits = [RateLimitWindow(kind: "five_hour", percentUsed: 62, resetsAt: Date().addingTimeInterval(5 * 3600))]
        store.update { $0 = Board() }
        let hook = store.addTask(title: "Hook state hardening", column: BoardStage.build.rawValue, day: store.today)
        store.edit(hook.id) { t in
            var run = BoardRun(id: UUID(), agentSessionId: "hook", kind: .claudeCode, startedAt: Date().addingTimeInterval(-72))
            run.phase = "implement"; run.phaseIndex = 3; run.totalPhases = 5
            t.runs = [run]
        }
        var codex = session("Codex assistant", .approval, steps: ["xcodebuild test"], index: 0, cost: 0.4, ctx: 20)
        codex.id = "claude_codex"
        var hookSession = session("Hook state", .working, steps: ["Read Inbox.swift", "Edit HookServer.swift"], index: 1, cost: 1.42, ctx: 38)
        hookSession.id = "claude_hook"
        hookSession.turnStartedAt = Date().addingTimeInterval(-72)
        hookSession.sessionCwd = "/Users/me/Developer/luna-notch"
        var redesign = session("Session redesign", .working, steps: ["Read AgentComposer"], index: 0, cost: 0.9, ctx: 22)
        redesign.turnStartedAt = Date().addingTimeInterval(-24)
        state.setMode(.expanded)
        state.setView(.overview)

        state.tasks = [codex, hookSession, redesign]
        state.pendingApproval = ApprovalInfo(sessionId: "codex", tool: "Bash", command: "xcodebuild test")
        try write(island(state, height: IslandConst.glance), "tab-home-sessions")

        state.pendingApproval = nil
        state.tasks = [hookSession]
        try write(island(state, height: IslandConst.glance), "tab-home-hero")

        state.tasks = []
        state.lastFinished = .init(name: "Usage pane charts", at: Date().addingTimeInterval(-300))
        state.usageDays = [UsageDay(date: UsageTracker.dayString(from: Date()), byModel: [:], costByProject: ["luna": 8.4])]
        for title in ["Usage pane charts", "Hook state"] {
            let t = store.addTask(title: title, column: BoardStage.build.rawValue, day: store.today)
            store.edit(t.id) { $0.runs = [BoardRun(id: UUID(), agentSessionId: nil, kind: .claudeCode, startedAt: Date())] }
            store.setDone(t.id, true)
        }
        store.setDone(hook.id, true)
        try write(island(state, height: IslandConst.glance), "tab-home-quiet")

        // Home last seen an hour ago; the user opens the island onto it.
        var d = HomeDigest(seenAt: Date().addingTimeInterval(-3600))
        d.note(.finished("Usage pane charts"), at: Date().addingTimeInterval(-300))
        d.note(.pullRequest("#27 is ready to merge"), at: Date().addingTimeInterval(-900))
        d.note(.held, at: Date().addingTimeInterval(-600))
        d.island(open: true, home: true)
        d.looked()
        state.digest = d
        try write(island(state, height: IslandConst.glance), "tab-home-digest")
    }

    /// Home just after the Studio Display came back: Up next offers the
    /// Coding desk, below the reviews waiting and above the plan's limit.
    @Test func renderHomeWithADeskOffer() throws {
        let state = IslandState.shared
        let saved = (state.tasks, state.focusId, state.calendarEvents, state.githubSnapshot, state.rateLimits,
                     state.pendingApproval, state.mode, state.view)
        defer {
            (state.tasks, state.focusId, state.calendarEvents, state.githubSnapshot, state.rateLimits, state.pendingApproval) =
                (saved.0, saved.1, saved.2, saved.3, saved.4, saved.5)
            state.setMode(saved.6); state.setView(saved.7)
            SnapService.shared.attachDesks(nil)
        }
        let luna = session("luna", .working, steps: ["Read BuddyTheme.swift", "Edit IslandRootView.swift", "Run the test suite"],
                           index: 1, cost: 4.12, ctx: 38)
        let sbe = session("sbe hub", .finished, steps: ["Edit api/routes.ts", "Run tests"], index: 1, cost: 0.62, ctx: 22)
        state.tasks = [luna, sbe]
        state.focusId = luna.id
        state.pendingApproval = nil
        state.calendarEvents = []
        state.rateLimits = [RateLimitWindow(kind: "five_hour", percentUsed: 64, resetsAt: Date().addingTimeInterval(5400))]
        state.githubSnapshot = GitHubSnapshot(login: "HigorAlves", myPullRequests: [], myPullRequestCount: 0, reviewRequests: [],
                                              reviewRequestCount: 2)

        let builtIn = DeskScreen(frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
                                 usable: CGRect(x: 0, y: 25, width: 1512, height: 944), name: "Built-in Retina Display")
        let studio = DeskScreen(frame: CGRect(x: 1512, y: -458, width: 2560, height: 1440),
                                usable: CGRect(x: 1512, y: -433, width: 2560, height: 1400), name: "Studio Display")
        let store = try LunaStore(mode: .local(.testHost), inMemory: true)
        var screens = [builtIn, studio]
        let desks = DeskService(context: { store.mainContext },
                                windows: {
                                    [CandidateWindow(pid: 10, windowID: 100, bundleId: "com.apple.dt.Xcode", ownerName: "Xcode",
                                                     bounds: CGRect(x: 0, y: 25, width: 1008, height: 944), layer: 0)]
                                },
                                screens: { screens }, apply: { _, _ in .noWindow })
        let coding = try #require(desks.save(name: "Coding", slot: 1))
        desks.setOfferOnConnect(coding.id, true)
        screens = [builtIn]
        desks.screensChanged()
        screens = [builtIn, studio]
        desks.screensChanged()
        SnapService.shared.attachDesks(desks)

        state.setMode(.expanded)
        state.setView(.overview)
        try write(island(state, height: IslandConst.viewLayouts[.overview]!.height), "tab-overview-desk-offer")
    }

    /// Home after a focus that put the Coding desk out was stopped: Up next
    /// offers the windows back as they were.
    @Test func renderHomeWithTheWindowsBeforeFocus() throws {
        let state = IslandState.shared
        let saved = (state.tasks, state.focusId, state.calendarEvents, state.githubSnapshot, state.rateLimits,
                     state.pendingApproval, state.mode, state.view)
        defer {
            (state.tasks, state.focusId, state.calendarEvents, state.githubSnapshot, state.rateLimits, state.pendingApproval) =
                (saved.0, saved.1, saved.2, saved.3, saved.4, saved.5)
            state.setMode(saved.6); state.setView(saved.7)
            SnapService.shared.attachDesks(nil)
        }
        let luna = session("luna", .finished, steps: ["Edit FocusDesk.swift", "Run the test suite"], index: 1, cost: 2.40, ctx: 31)
        state.tasks = [luna]
        state.focusId = luna.id
        state.pendingApproval = nil
        state.calendarEvents = []
        state.githubSnapshot = nil
        state.rateLimits = [RateLimitWindow(kind: "five_hour", percentUsed: 41, resetsAt: Date().addingTimeInterval(5400))]

        let builtIn = DeskScreen(frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
                                 usable: CGRect(x: 0, y: 25, width: 1512, height: 944), name: "Built-in Retina Display")
        let store = try LunaStore(mode: .local(.testHost), inMemory: true)
        let desks = DeskService(context: { store.mainContext },
                                windows: {
                                    [CandidateWindow(pid: 10, windowID: 100, bundleId: "com.apple.Safari", ownerName: "Safari",
                                                     bounds: CGRect(x: 80, y: 60, width: 900, height: 700), layer: 0)]
                                },
                                screens: { [builtIn] }, apply: { _, _ in .noWindow })
        desks.offerRestore(desks.capture())
        SnapService.shared.attachDesks(desks)

        state.setMode(.expanded)
        state.setView(.overview)
        try write(island(state, height: IslandConst.viewLayouts[.overview]!.height), "tab-overview-before-focus")
    }

    // MARK: - Focus

    /// The Focus tab's three moments and the closed island in quiet focus,
    /// as docs/design/island/island-redesign.html "Focus" draws them: before,
    /// running in quiet focus with an agent beside you and three held, the
    /// end (BoardSnapshot renders the window's timeline with focus in its red).
    @Test func renderFocus() throws {
        let state = IslandState.shared
        let savedRules = state.focusRules, savedNote = state.focusBubbleNote
        defer { state.focusRules = savedRules; state.focusBubbleNote = savedNote }
        state.focusRules = FocusRules(quiet: true)

        let luna = try LunaStore(mode: .local(.testHost), inMemory: true)
        let store = BoardStore(folders: ProjectFolders(defaults: nil))
        let today = store.today
        let p1 = BoardProject(name: "luna-notch", prefix: "LUNA", hue: 0), p2 = BoardProject(name: "pandacode", prefix: "PC", hue: 2)
        store.update { b in
            b.projects = [p1, p2]
            var t47 = BoardTask(number: 47, title: "Session window redesign", columnId: BoardStage.plan.rawValue, priority: .high, order: 1)
            t47.projectId = p1.id; t47.day = today; t47.actualSeconds = 47 * 60
            t47.checklist = [BoardCheck(text: "Header", done: true), BoardCheck(text: "Feed"), BoardCheck(text: "Composer")]
            t47.focusLog = [today: 50 * 60]
            var t45 = BoardTask(number: 45, title: "Hook state", columnId: BoardStage.build.rawValue, priority: .medium, order: 2)
            t45.projectId = p1.id
            var run = BoardRun(id: UUID(), agentSessionId: nil, kind: .claudeCode, startedAt: Date())
            run.phase = "Build"; run.phaseIndex = 3; run.totalPhases = 5
            t45.runs = [run]
            var pc = BoardTask(number: 12, title: "Composer chips", columnId: BoardStage.done.rawValue, order: 3)
            pc.projectId = p2.id
            for back in 1...4 { pc.focusLog[FocusStore.day(today, offsetBy: -back)] = (20 + back * 5) * 60 }
            b.tasks = [t47, t45, pc]
        }
        let history = FocusHistory(context: ModelContext(luna.container), device: "snap")
        for (back, minutes) in [(4, 90.0), (3, 60), (2, 100), (1, 75), (0, 50)] {
            history.record(minutes: minutes, on: FocusStore.day(today, offsetBy: -back))
        }
        let engine = PomodoroEngine(config: state.pomodoroConfig, history: history)
        let session = FocusSession(engine: engine)
        let h = IslandConst.viewLayouts[.pomodoro]!.height

        func frame(_ content: some View) -> some View {
            ZStack(alignment: .topLeading) {
                IslandShape(width: IslandConst.expandedWidth, height: h, cornerRadius: IslandConst.expandedCorner, topRadius: 0).fill(Color.black)
                VStack(spacing: 0) {
                    IslandHeader(state: state).frame(height: IslandContentView.headerHeight)
                    content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).padding(.horizontal, IslandContentView.sideInset)
                }
                .padding(.top, IslandContentView.topInset).padding(.bottom, IslandContentView.bottomInset)
                .frame(width: IslandConst.expandedWidth, height: h)
                BotPlacement(state: state, islandW: IslandConst.expandedWidth, islandH: h)
            }
            .frame(width: IslandConst.expandedWidth, height: h, alignment: .topLeading)
            .padding(20)
            .background(Color(hex: "#3B4A5E"))
        }

        state.setMode(.expanded)
        state.setView(.pomodoro)
        try write(frame(PomodoroView(state: state, engine: engine, session: session, board: store)), "focus-before")

        session.startFocus(board: store.board, today: today)
        session.engineChanged(board: store.board)
        session.pairedTicket = store.board.tasks.first { $0.number == 45 }?.id
        // The board's three: an approval held six minutes and two GitHub lines.
        let queue = HookServer.HeldRequests()
        queue.approvals = [ApprovalInfo(sessionId: "codex", tool: "Bash", command: "pnpm test")]
        session.queue = { queue }
        let rules = IslandState.shared.focusRules
        IslandState.shared.focusRules.quiet = true
        session.queueChanged(now: Date().addingTimeInterval(-360))
        IslandState.shared.focusRules = rules
        session.heldMessage(id: "github:1", source: "GitHub", priority: "P2")
        session.heldMessage(id: "github:2", source: "GitHub", priority: "P3")
        try write(frame(PomodoroView(state: state, engine: engine, session: session, board: store)), "focus-running")

        let pair = FocusPairOutcome(ticket: "LUNA-45", agent: "Claude", state: .finished, stage: "Build", pullRequest: 29)
        let recap = FocusRecap.make(seconds: 1500, ticket: "LUNA-47", ticked: 2, completedFocus: 3, cycle: 4, pair: pair,
                                    held: session.heldNow(), breakMinutes: 5)
        try write(frame(FocusTabLayout {
            FocusRecapCard(recap: recap, session: session, state: state)
        } side: {
            BreakIdeaCard(idea: recap.idea, voice: Color(hex: state.theme.island))
        }), "focus-end")
        engine.stop()

        // The closed island in quiet focus: the timer's bubble with what it holds.
        let bubble = HStack(spacing: FocusBubble.gap) {
            ZStack { Color.black }.frame(width: IslandConst.earWidth * 2 + 180, height: 32)
                .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: 10, bottomTrailingRadius: 10))
            FocusBubbleView(display: "18:42", phase: .focus, note: FocusGate.note(held: 3))
        }
        .padding(20).background(Color(hex: "#3B4A5E"))
        try write(bubble, "focus-closed-quiet")

    }
}
