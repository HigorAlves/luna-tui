import AppKit
import LunaDesign
import LunaMachine
import SwiftUI
import Testing
@testable import Luna
import LunaCore

/// Renders Machine mode to PNGs, light and dark, as the window draws it: the mode bar's five segments at
/// the sidebar's widths, each view with its inspector, its states, its sheets and the log. Everything is
/// held in memory, from a scripted machine. Opt-in:
/// `TEST_RUNNER_LUNA_SNAPSHOT_DIR=/some/dir xcodebuild … test -only-testing:LunaTests/MachineOpsSnapshot`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"] != nil), .tags(.snapshot))
struct MachineOpsSnapshot {
    private let set = MachineWindowTests()
    private static let now = Date(timeIntervalSince1970: 1_764_590_400)

    /// Three tickets a stage runs on: Build on its third slice, Verify near its ceiling, a Ship watch that waits.
    private static let running: [MachineTicket] = [
        #"{"id":"t1","identifier":"API-212","title":"Retry the webhook when it times out","state":"implementing","column":"Build","route":"feature","running":true,"waitingOnYou":false,"updatedAt":"x","runningSince":"2025-12-01T11:18:00Z","activity":{"label":"Writing the retry with a capped backoff","at":"2025-12-01T11:52:00Z"},"buildPhase":{"n":2,"of":5,"name":"Retry with a capped backoff"},"spentUsd":1.42,"budget":{"ceilingUsd":6},"projectRef":{"id":"p1","name":"acme/api","prefix":"API","hue":210}}"#,
        #"{"id":"t2","identifier":"WEB-88","title":"Refunds fail for cards past their date","state":"verifying","column":"Verify","route":"feature","running":true,"waitingOnYou":false,"updatedAt":"x","runningSince":"2025-12-01T11:46:00Z","activity":{"label":"Running the checkout scenarios in the browser","at":"2025-12-01T11:58:00Z"},"spentUsd":4.1,"budget":{"ceilingUsd":5},"projectRef":{"id":"p2","name":"acme/web","prefix":"WEB","hue":30}}"#,
        #"{"id":"t3","identifier":"API-207","title":"Paginate the invoices list","state":"awaiting_ship","column":"Ship","route":"feature","running":true,"waitingOnYou":false,"updatedAt":"x","runningSince":"2025-12-01T09:40:00Z","shipWait":{"ready":false,"why":"CI is pending: unit (api)","at":"2025-12-01T11:50:00Z"},"spentUsd":2.3,"projectRef":{"id":"p1","name":"acme/api","prefix":"API","hue":210}}"#,
    ].map { try! JSONDecoder().decode(MachineTicket.self, from: Data($0.utf8)) }

    private func write(_ view: some View, _ name: String, width: CGFloat, height: CGFloat) async throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"]!)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for dark in [false, true] {
            NSAppearance.current = NSAppearance(named: dark ? .darkAqua : .aqua)
            let host = NSHostingView(rootView: view.frame(width: width, height: height).background(SettingsTheme.page).environment(\.colorScheme, dark ? .dark : .light).tint(SettingsTheme.accent).lunaEnvironment())
            host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            host.frame = CGRect(x: 0, y: 0, width: width, height: height)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.animationBehavior = .none
            window.appearance = host.appearance
            window.contentView = host
            window.setFrameOrigin(NSPoint(x: -9000, y: -9000))
            window.orderFrontRegardless()
            host.layoutSubtreeIfNeeded()
            // Awaited, not run: the keys' views attach on the main queue's next turn.
            for _ in 0..<6 { try await Task.sleep(for: .milliseconds(60)) }
            host.layoutSubtreeIfNeeded()
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            window.close()
            try #require(rep.representation(using: .png, properties: [:])).write(to: dir.appending(path: "ops-\(name)-\(dark ? "dark" : "light").png"))
        }
    }

    private func frame(_ w: MachineWindow, sidebar: CGFloat = 260, segments: Int = 5) -> some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                WindowModeSwitch(modes: AgentsView.modes(gitBadge: 3), selection: .constant(AgentsView.Mode.machine))
                    .padding(.horizontal, 10).padding(.top, 34).padding(.bottom, 8)
                MachineSidebar(window: w, address: "127.0.0.1:4318")
            }
            .frame(width: sidebar).background(SidebarGround())
            MachineModeView(window: w).background(SettingsTheme.page)
        }
    }

    // MARK: The machine

    private func seeded(_ more: (FakeMachine) -> Void = { _ in }) async -> (MachineConnection, MachineWindow) {
        set.fake.now = Self.now
        return await set.up(running: Self.running) { m in
            m.answer("GET /health", 200, #"{"ok":false,"instanceId":"i1","problems":["no git identity"],"slots":{"max":4,"active":3,"draining":false,"latched":[{"owner":"claude","until":"2025-12-01T15:30:00Z"}]},"notInForce":["bash_sandbox"]}"#)
            m.answer("GET /tasks", 200, #"[{"id":"t1","title":"Retry the webhook when it times out","state":"implementing","route":"build","updatedAt":"x","running":true,"spentUsd":1.42,"seq":1},{"id":"t2","title":"Refunds fail for cards past their date","state":"verifying","route":"build","updatedAt":"x","running":true,"spentUsd":0.38,"seq":2}]"#)
            m.answer("GET /backlog", 200, Self.backlog)
            m.answer("GET /tickets", 200, Self.tickets)
            m.answer("GET /compliance/drafts", 200, Self.drafts)
            m.answer("GET /repos", 200, Self.repos)
            m.answer("GET /engines", 200, Self.engines)
            m.answer("GET /metrics", 200, Self.metrics)
            m.answer("GET /economy", 200, Self.economy)
            m.answer("GET /metrics/series", 200, Self.series)
            m.answer("GET /runs/recent", 200, Self.runs)
            m.answer("GET /economy/series", 200, Self.economySeries)
            more(m)
        }
    }

    /// Read whole, on a view.
    private func shown(_ view: MachineView, _ more: (FakeMachine) -> Void = { _ in }) async -> (MachineConnection, MachineWindow) {
        let (c, w) = await seeded(more)
        w.view = view
        await eventually("read") { w.ops.backlog.value != nil && w.ops.drafts.value != nil && w.ops.tickets.value != nil && w.ops.repos.value != nil }
        if view == .floor || view == .running { await eventually("floor") { w.ops.floor.value != nil } }
        if view == .economy { await eventually("economy") { w.ops.economy.value != nil } }
        return (c, w)
    }

    // MARK: Pictures

    /// The plan's question: whether five modes fit the sidebar at its widths, each picked.
    @Test func theModeBar() async throws {
        for (width, name) in [(AgentsView.sidebarWidth.min, "min"), (AgentsView.sidebarWidth.ideal, "ideal"), (AgentsView.sidebarWidth.max, "max")] {
            let all = AgentsView.modes(gitBadge: 12)
            try await write(VStack(spacing: 8) {
                ForEach(all) { one in
                    WindowModeSwitch(modes: all, selection: .constant(one.id))
                }
            }
            .padding(10).frame(width: width).background(SidebarGround()), "modebar-\(name)", width: width, height: 190)
        }
    }

    @Test func theFloor() async throws {
        let (c, w) = await shown(.floor)
        try await write(frame(w), "floor", width: 1440, height: 2700)
        w.focusFloor("github.com/acme/api")
        await eventually("focused") { w.floorPick != nil && w.ops.floor.isReading == false }
        try await write(frame(w), "floor-repo", width: 1440, height: 1100)
        try await write(frame(w, sidebar: 220), "floor-narrow", width: 1100, height: 2900)
        set.stop(c)
    }

    /// An older Harness sends no scoreboard.
    @Test func theFloorOfAnOlderHarness() async throws {
        let (older, o) = await shown(.floor) { $0.answer("GET /metrics", 200, Self.olderMetrics) }
        try await write(frame(o), "floor-older", width: 1440, height: 1100)
        set.stop(older)
    }

    /// A quiet Harness sends an empty scoreboard. A test of its own: a stopped machine's token stays taken away.
    @Test func theFloorOfAQuietHarness() async throws {
        let quiet = String(Self.olderMetrics.trimmingCharacters(in: .whitespacesAndNewlines).dropLast()) + #","scoreboard":{"timeToPr":{"open":0,"bySize":[]},"passRate":[],"failures":[]}}"#
        let (empty, e) = await shown(.floor) { $0.answer("GET /metrics", 200, quiet) }
        try await write(frame(e), "floor-quiet", width: 1440, height: 1100)
        set.stop(empty)
    }

    // MARK: Hovered charts

    private static let hoverDays: [Date] = (1...7).map { OpsSeries.date("2026-03-0\($0)")! }

    private func hoverStacked() -> OpsCharts.Stacked {
        let values: [[Double]] = [[4, 2], [1, 1], [2, 1], [3, 5], [2, 1], [0, 0], [6, 2]]
        var out = OpsCharts.Stacked(names: ["acme/api", "acme/shop"])
        for (i, day) in Self.hoverDays.enumerated() {
            out.rows.append(.init(date: day, day: "2026-03-0\(i + 1)", series: "acme/api", value: values[i][0]))
            out.rows.append(.init(date: day, day: "2026-03-0\(i + 1)", series: "acme/shop", value: values[i][1]))
        }
        return out
    }

    private func hoverQuality() -> [FloorCharts.QualityDay] {
        let rates: [Double?] = [0.6, 0.8, 0.7, 0.9, 0.85, nil, 0.8]
        return Self.hoverDays.enumerated().map { .init(day: "2026-03-0\($0.offset + 1)", date: $0.element, firstPass: rates[$0.offset], escalated: [0, 1, 0, 0, 2, 0, 1][$0.offset]) }
    }

    private func hoverSheet(_ title: String, @ViewBuilder _ content: @escaping () -> some View) -> some View {
        MachineCardBox(title: title) { content() }
    }

    /// The day charts hovered on the first, a middle and the last day, in a zone behind UTC: the band must sit on its column.
    @Test func theHoveredDayCharts() async throws {
        let saved = NSTimeZone.default
        NSTimeZone.default = TimeZone(identifier: "America/Sao_Paulo")!
        defer { NSTimeZone.default = saved }
        let stacked = hoverStacked(), quality = hoverQuality()
        for (name, day) in [("none", nil), ("first", Self.hoverDays[0]), ("middle", Self.hoverDays[3]), ("last", Self.hoverDays[6])] as [(String, Date?)] {
            let sheet = VStack(spacing: 12) {
                hoverSheet("Closed a day") {
                    OpsStackedDays(stacked: stacked, format: { "\(Int($0.rounded()))" }, limit: 9, limitLabel: "Limit", average: FloorCharts.dailyMean(stacked), label: "Closed", startHovered: day)
                }
                hoverSheet("Quality a day") { OpsQualityChart(days: quality, mean: 0.77, startHovered: day) }
            }
            .padding(16)
            try await write(sheet, "hover-days-\(name)", width: 760, height: 560)
        }
    }

    /// The charts that are rows, points or cells, each with one hovered.
    @Test func theHoveredRowsAndPoints() async throws {
        let spreads: [FloorCharts.Spread] = [.init(id: "implementing", label: "Build", median: 1_860_000, p90: 5_400_000, runs: 31, costUsd: 38.6),
                                             .init(id: "verifying", label: "Verify", median: 540_000, p90: 1_500_000, runs: 38, costUsd: 12.2),
                                             .init(id: "e2e", label: "E2E", median: 780_000, p90: 1_980_000, runs: 22, costUsd: 15.1)]
        let rates: [FloorCharts.Rate] = [.init(id: "implementing", label: "Build", value: 0.83), .init(id: "verifying", label: "Verify", value: 0.79), .init(id: "ci_watch", label: "CI", value: 0.9)]
        let board = try JSONDecoder().decode(OpsScoreboard.self, from: Data(Self.scoreboard.utf8))
        var heat = OpsCharts.Heat()
        for d in 0..<5 { for h in 8..<19 { heat.cells[d][h] = (d + h) % 5 + 1; heat.busiest = max(heat.busiest, heat.cells[d][h]) } }
        let base = Self.hoverDays[0].addingTimeInterval(9 * 3600)
        let runs: [FloorCharts.RunPoint] = (0..<14).map { i in
            .init(id: "r\(i)", date: base.addingTimeInterval(Double(i) * 9_000 + Double(i % 3) * 1_200), minutes: Double(8 + (i * 7) % 40), costUsd: Double(i % 4),
                  outcome: [.passed, .passed, .failed, .needsYou][i % 4], stage: "Build")
        }
        let facts: [EconomyBoard.FactBar] = [.init(id: "f1", text: "Build starts with pnpm", state: "active", confirmed: 9, contradicted: 0), .init(id: "f2", text: "Tests live in LunaTests", state: "candidate", confirmed: 7, contradicted: 2)]
        let marks: [EconomyBoard.GuardMark] = (0..<5).map { i in
            .init(id: "m\(i)", action: ["stop", "redirect", "judge", "stop", "redirect"][i], date: base.addingTimeInterval(Double(i) * 20_000), pack: "Build", calls: 20 + i, cause: i == 0 ? "the same edit 6 times" : nil)
        }
        let bars: [RunningBoard.Bar] = [.init(id: "a", label: "API-212", start: base, end: base.addingTimeInterval(3000), stage: "Build"),
                                        .init(id: "b", label: "WEB-88", start: base.addingTimeInterval(1800), end: base.addingTimeInterval(3000), stage: "Verify"),
                                        .init(id: "c", label: "API-230", start: base.addingTimeInterval(2400), end: base.addingTimeInterval(3000), stage: "Ship")]
        let moreSpreads = spreads + [.init(id: "ci_watch", label: "CI", median: 300_000, p90: 900_000, runs: 18, costUsd: 3)]
        // One list hovered at a time, as with a pointer: the first, a middle and the last row of each.
        for (list, rows) in [("stages", 4), ("guard", 5), ("running", 3)] {
            for (name, row) in [("first", 0), ("middle", rows / 2), ("last", rows - 1)] {
                let sheet = VStack(spacing: 12) {
                    hoverSheet("Time in each stage") { OpsRangeBars(spreads: moreSpreads, label: "Time", startHovered: list == "stages" ? moreSpreads[row].id : nil) }
                    hoverSheet("Loop guard") { EconomyGuardLanes(marks: marks, startHovered: list == "guard" ? "m\(row)" : nil) }
                    hoverSheet("Running") { RunningTimeline(bars: bars, now: base.addingTimeInterval(3600), picked: nil, pick: { _ in }, startHovered: list == "running" ? bars[row].id : nil) }
                }
                .padding(16)
                .hoverCardHost()
                try await write(sheet, "hover-\(list)-\(name)", width: 760, height: 620)
            }
        }
        let sheet = VStack(spacing: 12) {
            hoverSheet("Time in each stage") { OpsRangeBars(spreads: spreads, label: "Time", startHovered: "verifying") }
            hoverSheet("First pass") { OpsRateBars(rates: rates, label: "First pass", startHovered: "verifying") }
            hoverSheet("Pass rate by stage") { OpsPassRateRows(rows: FloorScoreboard.stageRows(board), startHovered: "verifying") }
            hoverSheet("When work runs") { OpsHeatmap(heat: heat, startHovered: (day: 2, hour: 12)) }
            hoverSheet("Recent runs") { OpsRunScatter(points: runs, startHovered: "r5") }
            hoverSheet("Facts") { EconomyFactBars(bars: facts, startHovered: "f2") }
        }
        .padding(16)
        .hoverCardHost()
        try await write(sheet, "hover-rows", width: 760, height: 1200)
    }

    @Test func theRunning() async throws {
        let (c, w) = await shown(.running)
        try await write(frame(w), "running", width: 1440, height: 1000)
        w.pick("t2")
        try await write(frame(w), "running-picked", width: 1440, height: 1000)
        try await write(frame(w, sidebar: 220), "running-narrow", width: 1100, height: 900)
        set.stop(c)
    }

    @Test func theRepos() async throws {
        let (c, w) = await shown(.repos)
        w.pick("github.com/acme/api")
        try await write(frame(w), "repos-cards", width: 1440, height: 900)
        set.stop(c)
    }

    @Test func theCompliance() async throws {
        let (c, w) = await shown(.compliance)
        try await write(frame(w), "compliance-overview", width: 1440, height: 1000)
        set.stop(c)
    }

    @Test func theEconomyCharts() async throws {
        let (c, w) = await shown(.economy)
        try await write(frame(w), "economy-charts", width: 1440, height: 1500)
        set.stop(c)
    }

    @Test func theLists() async throws {
        for view in [MachineView.backlog, .tickets, .compliance, .economy, .repos] {
            let (c, w) = await shown(view)
            if view == .economy { w.pick("proposal:implementing:agent") }
            if view == .repos { w.pick("github.com/acme/api") }
            try await write(frame(w), view.rawValue, width: 1440, height: 900)
            try await write(frame(w, sidebar: 220), "\(view.rawValue)-narrow", width: 1100, height: 680)
            set.stop(c)
        }
    }

    @Test func theStates() async throws {
        let (empty, e) = await shown(.backlog) { $0.answer("GET /backlog", 200, "[]") }
        try await write(frame(e), "empty", width: 1100, height: 680)
        set.stop(empty)
        let (refused, r) = await seeded { $0.refuse("GET /compliance/drafts", 503, "compliance_off", message: "Compliance is off on this machine.") }
        r.view = .compliance
        await eventually("refused") { r.ops.drafts.problem != nil && r.ops.repos.value != nil }
        try await write(frame(r), "error", width: 1100, height: 680)
        set.stop(refused)
        let (loading, l) = await seeded { m in ["GET /backlog", "GET /tickets", "GET /compliance/drafts", "GET /repos"].forEach(m.hold) }
        l.view = .tickets
        try await write(frame(l), "loading", width: 1100, height: 680)
        ["GET /backlog", "GET /tickets", "GET /compliance/drafts", "GET /repos"].forEach(set.machine.release)
        set.stop(loading)
        let (down, d) = await shown(.tickets)
        set.machine.fail("GET /health", .cannotConnectToHost)
        set.machine.drop()
        await eventually("down") { d.ops.away != nil }
        set.fake.now += 7200
        try await write(frame(d), "offline", width: 1100, height: 900)
        set.machine.fail("GET /health", nil)
        set.stop(down)
    }

    @Test func theDesignReport() async throws {
        let (c, w) = await shown(.design)
        try await write(frame(w), "design-empty", width: 1100, height: 680)
        set.machine.hold("POST /design/audit")
        set.machine.answer("POST /design/spec", 200, Self.spec)
        _ = await w.ops.start(.designSpec, input: ["link": "https://www.figma.com/design/x"], repo: OpsRepo("github.com/acme/web"), about: "https://www.figma.com/design/x")
        _ = await w.ops.start(.designAudit, input: ["target": "staging"], repo: OpsRepo("github.com/acme/web"), about: "staging")
        await eventually("report") { w.ops.reports.count == 1 }
        try await write(frame(w), "design", width: 1440, height: 900)
        set.machine.release("POST /design/audit")
        set.stop(c)
    }

    @Test func thePrompts() async throws {
        let (c, w) = await shown(.tickets)
        func prompt(_ name: String, _ prompt: KeyPrompt?) async throws {
            let desk = KeyDesk(), prompt = try #require(prompt)
            try await write(KeyConfirm(desk: desk, prompt: prompt).padding(20), "prompt-\(name)", width: 400, height: 420)
        }
        try await prompt("ticket-split", w.ticketPrompt)
        w.pick("PAY-9")
        try await prompt("ticket-post", w.ticketPrompt)
        w.view = .compliance
        try await prompt("compliance", w.compliancePrompt)
        w.view = .backlog
        try await prompt("decline", w.declinePrompt)
        w.view = .floor
        try await prompt("base", w.ops.repos.value?.first { $0.pending != nil }.flatMap(w.basePrompt))
        await eventually("floor") { w.ops.floor.value != nil }
        try await prompt("drain", w.drainPrompt)
        try await prompt("slots", w.slotsPrompt(5))
        set.stop(c)
    }

    @Test func theSheets() async throws {
        let (c, w) = await shown(.tickets)
        let post = try #require(w.ops.tickets.value?.first { $0.key == "PAY-9" })
        try await write(MachineSheetView(window: w, sheet: .editTicket(post, post.waiting[0])), "sheet-edit", width: 640, height: 480)
        try await write(MachineSheetView(window: w, sheet: .check), "sheet-check", width: 560, height: 420)
        try await write(MachineSheetView(window: w, sheet: .propose(OpsRepo("github.com/acme/api"))), "sheet-propose", width: 560, height: 380)
        try await write(MachineSheetView(window: w, sheet: .job(.init(kind: .designSpec, text: "https://www.figma.com/design/x", repo: OpsRepo("github.com/acme/web")))), "sheet-design", width: 480, height: 260)
        try await write(MachineSheetView(window: w, sheet: .job(.init(kind: .changeEvidence, repo: OpsRepo("github.com/acme/web")))), "sheet-draft", width: 480, height: 220)
        set.stop(c)
    }

    @Test func theLog() async throws {
        let run = try JSONDecoder().decode(TaskRun.self, from: Data(#"{"id":"r1","stage":"implementing","engine":"claude:opus"}"#.utf8))
        let m = FakeMachine()
        m.holdReady = true
        let client = MachineClient(transport: m, tokens: { _ in "t" })
        let model = RunLogModel(task: "t1", run: run, client: { client })
        model.open()
        await eventually("open") { m.streams == 1 }
        let words = ["> pnpm test", "✓ webhook retries after a timeout (12 ms)", "✗ error: refund of an expired card", "    expected 200, got 422", "Editing src/webhook.ts", "token=[redacted]", "> pnpm typecheck"]
        for n in 1...140 { m.send("line", #"{"n":\#(n),"at":null,"text":"\#(words[n % words.count])"}"#) }
        await eventually("lines") { model.buffer.last == 140 }
        try await write(RunLogView(model: model, onClose: {}), "log", width: 900, height: 560)
        model.query = "error"
        try await write(RunLogView(model: model, onClose: {}), "log-found", width: 900, height: 560)
        model.togglePause()
        try await write(RunLogView(model: model, onClose: {}), "log-paused", width: 900, height: 400)
        let none = RunLogModel(task: "t1", run: run, client: { MachineClient(transport: RefusingLogs(), tokens: { _ in "t" }) })
        none.open()
        await eventually("none") { none.state == .none("The machine keeps no log of this run.") }
        try await write(RunLogView(model: none, onClose: {}), "log-none", width: 900, height: 320)
        model.close()
    }

    private struct RefusingLogs: MachineTransport {
        func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) { throw URLError(.badURL) }
        func lines(for request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<String, Error>) {
            (HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!, AsyncThrowingStream { $0.finish() })
        }
    }

    // MARK: What it answers

    private static let backlog = #"""
    [{"id":"b1","title":"Retry the webhook when the provider times out","text":"Three customers lost an event last week. The provider answers after 30 s under load and we give up at 10.","repo":"github.com/acme/api","size":"M","demand":4,"score":1.86,"stale":false,"addedAt":"2025-11-27T06:00:00Z","sources":[{"kind":"github","repo":"acme/api","number":212,"url":"https://github.com/acme/api/issues/212"},{"kind":"jira","key":"PAY-41","url":"https://acme.atlassian.net/browse/PAY-41"},{"kind":"slack","permalink":"https://acme.slack.com/x"}],"schedulable":false,"blockedBy":[{"id":"LUNA-88","kind":"card","state":"Build"},{"id":"b4","kind":"item","state":"in the backlog"}]},
     {"id":"b2","title":"Say which field failed when a refund is refused","repo":"github.com/acme/api","size":"S","demand":2,"score":1.2,"stale":false,"addedAt":"2025-11-29T06:00:00Z","schedulable":true},
     {"id":"b3","title":"Dark mode for the receipts","repo":"github.com/acme/web","size":"L","demand":1,"score":0.6,"stale":true,"addedAt":"2025-10-02T06:00:00Z","schedulable":true},
     {"id":"b4","title":"One place for provider limits","repo":null,"size":"S","demand":1,"score":0.4,"stale":false,"addedAt":"2025-11-30T06:00:00Z","schedulable":true}]
    """#

    private static let tickets = #"""
    [{"key":"acme/shop#4","canonical":{"tool":"github","title":"Refunds fail for cards past their date","description":"When the card expired since the order, the refund answers 422 and nothing tells the customer.","reporter":{"id":"u","name":"Ana Ruiz"},"links":{"blocks":["PAY-2"],"duplicates":[]},"permalink":"https://github.com/acme/shop/issues/4"},"status":"split_proposed","assessments":[{"outcome":"workable","priority":"P1","size":"L","blastRadius":"medium","score":0.82,"subScores":{"impact":{"value":3,"confidence":0.9},"effort":{"value":2,"confidence":0.6},"reach":{"value":1,"confidence":0.7}},"recommendation":{"action":"split","reason":"two changes that ship apart"}}],
      "drafts":[{"id":"d1","kind":"split","status":"waiting","text":"t","hash":"h1","children":[{"title":"Refund to the account when the card expired","goal":"The money goes back without the card.","acceptance_criteria":["A refund of an expired card answers 200","The ledger has one row"],"est_loc":140,"depends_on":[]},{"title":"Tell the customer why it took longer","goal":"A mail when it goes to the account.","acceptance_criteria":["The mail names the order"],"est_loc":60,"depends_on":[1]}]}],"cardId":null,"clocks":{"overdue":["acknowledge"]},"splitTarget":"acme/shop","repo":"github.com/acme/shop"},
     {"key":"PAY-9","canonical":{"tool":"jira","title":"Export is slow","description":"The export takes 4 minutes.","reporter":{"name":"Lee"},"permalink":"https://acme.atlassian.net/browse/PAY-9"},"status":"needs_info","drafts":[{"id":"d2","kind":"needs_info","status":"waiting","text":"Thanks for the report. Two things would let us look into it:\n\n1. Which account exported, and about when?\n2. Was it the CSV or the PDF?","hash":"h2"}],"clocks":{},"repo":"github.com/acme/api"},
     {"key":"PAY-12","canonical":{"tool":"jira","title":"Invoices show last year's address"},"status":"scheduled","assessments":[{"outcome":"workable","priority":"P2","size":"S","blastRadius":"low","score":0.55}],"cardId":"t9","repo":"github.com/acme/api"},
     {"key":"PAY-13","canonical":{"tool":"jira","title":"Duplicate of the address one"},"status":"duplicate"}]
    """#

    private static let drafts = #"""
    {"drafts":[{"id":"change_evidence:acme/api:2025-11","kind":"change_evidence","repo":"acme/api","title":"Change management, November 2025","period":"2025-11","summary":"3 exceptions in 41 pull requests","text":"## Change management\n\n41 pull requests merged in November 2025.\n\n- 38 had an independent approval\n- **3 had none**: #212, #219, #230\n\n### Exceptions\n\n| PR | Why |\n|---|---|\n| #212 | hotfix, approved after |\n| #219 | the bot's own bump |","original":"The machine's words","status":"edited","hash":"h1","targets":[{"kind":"wiki","repo":"acme/api","path":"Compliance/Change-Management/2025-11.md"},{"kind":"slack_channel","channel":"#compliance"}],"history":[{"at":"2025-12-01T08:00:00Z","did":"edited","from":"notch"},{"at":"2025-11-30T18:00:00Z","did":"failed","from":"notch"}],"error":"the wiki refused the push: it has another commit","createdAt":"a","updatedAt":"2025-12-01T08:00:00Z"},
     {"id":"change_evidence:acme/web:2025-10","kind":"change_evidence","repo":"acme/web","title":"Change management, October 2025","period":"2025-10","summary":"No exception","text":"x","status":"posted","hash":"h2","targets":[],"updatedAt":"2025-11-02T08:00:00Z"},
     {"id":"questionnaire:acme/api:vendor","kind":"questionnaire","repo":"acme/api","title":"Vendor questionnaire, Northwind","period":null,"summary":"2 answers not found","text":"x","status":"waiting","hash":"h3","targets":[{"kind":"answer_bank","repo":"acme/api"}],"updatedAt":"2025-11-30T08:00:00Z"},
     {"id":"release_notes:acme/web:v2.4.0","kind":"release_notes","repo":"acme/web","title":"acme/web v2.4.0","period":"v2.4.0","summary":"6 changes","text":"x","status":"posting","hash":"h4","targets":[],"updatedAt":"2025-12-01T11:00:00Z"}]}
    """#

    private static let series: String = {
        let days = (0..<14).map { i -> String in
            let d = String(format: "2025-%02d-%02d", i < 13 ? 11 : 12, i < 13 ? 18 + i : 1)
            let closed = [2, 3, 1, 0, 0, 4, 3, 5, 2, 2, 4, 3, 0, 4][i]
            return #"{"day":"\#(d)","closed":\#(closed),"waitingOnYou":\#(i % 4),"escalated":\#(i % 3 == 0 ? 1 : 0),"firstPassRate":\#([0.8, 0.75, 1, 0.66, 0.9, 0.7, 0.85, 0.6, 0.95, 0.8, 0.72, 0.88, 0.9, 0.78][i]),"costUsd":\#(Double(closed) * 1.6),"byRepo":[{"repo":"github.com/acme/api","closed":\#(closed / 2 + closed % 2),"costUsd":1},{"repo":"github.com/acme/shop","closed":\#(closed / 2),"costUsd":1}],"byEngine":[{"engine":"claude:opus","stageRuns":\#(closed),"costUsd":\#(Double(closed) * 1.2)},{"engine":"codex:gpt","stageRuns":1,"costUsd":\#(Double(closed) * 0.4)}]}"#
        }
        let hours = (0..<5).flatMap { w in (9..<18).map { h in #"{"weekday":\#(w),"hour":\#(h),"runs":\#((w + h) % 5 + 1)}"# } }
        return #"{"days":[\#(days.joined(separator: ","))],"hours":[\#(hours.joined(separator: ","))]}"#
    }()
    private static let runs: String = {
        let runs = (0..<30).map { i -> String in
            let start = ISO8601DateFormatter().string(from: now.addingTimeInterval(-Double(30 - i) * 5400))
            let stage = ["implementing", "verifying", "planning", "ci_watch"][i % 4]
            let outcome = i % 11 == 3 ? "failed" : i % 7 == 5 ? "needs_you" : "passed"
            return #"{"id":"r\#(i)","stage":"\#(stage)","outcome":"\#(outcome)","startedAt":"\#(start)","durationMs":\#((i * 37 % 40 + 2) * 60000),"costUsd":\#(Double(i * 13 % 9) * 0.35)}"#
        }
        return #"{"runs":[\#(runs.joined(separator: ","))]}"#
    }()
    private static let economySeries = #"{"days":[\#((0..<14).map { #"{"day":"2025-\#($0 < 13 ? 11 : 12)-\#(String(format: "%02d", $0 < 13 ? 18 + $0 : 1))","tokensSaved":\#(40_000 + $0 * 9_000),"confirmed":\#($0 % 3),"contradicted":\#($0 % 5 == 0 ? 1 : 0)}"# }.joined(separator: ","))]}"#
    private static let repos = #"""
    [{"repo":"github.com/acme/api","image":{"inUse":"own","base":"ghcr.io/acme/base:1","builtAt":"2025-11-28T10:00:00Z","lastFailure":null,"pendingDockerfile":{"path":".devcontainer/Dockerfile","key":"dockerfile=sha256:4f1c9b2e07aa5d31","changed":true}},"graph":{"on":true,"commit":"9f2ab41c","behind":4,"graphify":"1.2","builtAt":"2025-11-29T10:00:00Z","building":false},"activity":{"status":"needs_you","queued":3,"recent":["passed","passed","failed","passed","needs_you","passed","passed","passed","failed","passed","passed","needs_you"],"week":{"runs":14,"firstPassRate":0.64,"escalationRate":0.24,"costUsd":31.4}},"notes":["the app's port 3000 is its own"],"bounds":["memory 16 GB became 8 GB"]},
     {"repo":"github.com/acme/shop","image":{"inUse":"m"},"graph":{"on":false},"activity":{"status":"ready","queued":1,"recent":["passed","passed","passed","passed","needs_you","passed","passed"],"week":{"runs":22,"firstPassRate":0.78,"escalationRate":0.11,"costUsd":46.2}}},
     {"repo":"github.com/acme/web","image":{"inUse":"own","base":"node:24","builtAt":"2025-11-20T10:00:00Z","lastFailure":"no space left on device"},"graph":{"on":true,"commit":"77aa01bb","building":true},"activity":{"status":"failing","queued":0,"recent":["passed","failed","failed","passed","failed"],"week":{"runs":5,"firstPassRate":0.4,"escalationRate":0.5,"costUsd":1.9}}}]
    """#

    private static let engines = #"""
    [{"id":"claude:opus","available":true,"spentThisMonthUsd":164.2,"budgetUsd":200},{"id":"codex:sol","available":true,"spentThisMonthUsd":21.4,"budgetUsd":null},{"id":"openai:sol","available":true,"spentThisMonthUsd":50,"budgetUsd":50},{"id":"jev","available":false,"reason":"no gateway key","spentThisMonthUsd":0,"budgetUsd":null}]
    """#

    /// What an older Harness sends: no scoreboard.
    private static let olderMetrics = #"""
    {"since":"2025-11-24T00:00:00Z","until":"x","tasks":{"created":31,"closed":24,"open":13,"waitingOnYou":2,"running":2,"queued":3},
     "byRepo":[{"repo":"github.com/acme/api","tasks":{"created":12,"closed":14,"open":6,"waitingOnYou":1,"running":1,"queued":1},"escalationRate":0.07,"firstPassVerifying":0.86,"costUsd":41.2},{"repo":"github.com/acme/web","tasks":{"created":9,"closed":10,"open":7,"waitingOnYou":1,"running":1,"queued":2},"escalationRate":0.1,"firstPassVerifying":0.7,"costUsd":33.8}],
     "byEngine":[{"engine":"claude:opus","stageRuns":64,"firstPassRate":0.84,"escalations":3,"rateLimited":1,"meanTurns":18.2,"costUsd":58.1},{"engine":"codex:sol","stageRuns":21,"firstPassRate":0.76,"escalations":1,"rateLimited":0,"meanTurns":11,"costUsd":12.6}],
     "cycleTimeMs":{"task":{"median":15120000,"p90":86400000},"perStage":{"planning":{"median":420000,"p90":1260000,"runs":26},"implementing":{"median":1860000,"p90":5400000,"runs":31},"verifying":{"median":540000,"p90":1500000,"runs":38},"e2e":{"median":780000,"p90":1980000,"runs":22}}},
     "gates":{"withinSla":0.75,"answered":28,"waitMs":{"awaiting_plan_approval":{"median":2400000,"p90":9000000},"awaiting_ship":{"median":5400000,"p90":14400000},"awaiting_answers":{"median":84000,"p90":600000}}},
     "firstPassRate":{"verifying":0.79,"ci_watch":0.9,"implementing":0.83},"escalations":{"rate":0.08,"topReasons":[{"reason":"over budget","count":2},{"reason":"tests never went green","count":1}]},
     "retries":{"perTask":{"median":1,"p90":3}},"cost":{"totalUsd":75.0,"perTaskUsd":{"median":2.1,"p90":6},"byStage":{"plan":9.1,"implementing":38.6,"verifying":12.2,"e2e":15.1}},
     "queue":{"depth":3,"slots":{"max":4,"active":3},"utilisation":0.62}}
    """#

    private static let metrics = String(olderMetrics.trimmingCharacters(in: .whitespacesAndNewlines).dropLast()) + ",\"scoreboard\":" + scoreboard + "}"

    private static let scoreboard = #"""
    {"timeToPr":{"open":1,"bySize":[
       {"size":"S","tasks":2,"wallMinutes":{"median":1210,"p90":1500},"machineMinutes":{"median":475,"p90":520},"targetMinutes":30,"metTarget":0,"helperCalls":4,"helperCostUsd":0.38},
       {"size":"M","tasks":4,"wallMinutes":{"median":260,"p90":410},"machineMinutes":{"median":119,"p90":190},"targetMinutes":120,"metTarget":2,"helperCalls":3,"helperCostUsd":0.21},
       {"size":"L","tasks":3,"wallMinutes":{"median":330,"p90":480},"machineMinutes":{"median":171,"p90":260},"targetMinutes":240,"metTarget":2,"helperCalls":6,"helperCostUsd":0.52},
       {"size":"XL","tasks":0,"wallMinutes":{"median":null,"p90":null},"machineMinutes":{"median":null,"p90":null},"targetMinutes":null,"metTarget":null}]},
     "passRate":[
       {"stage":"implementing","runs":117,"passed":44,"failed":57,"aborted":16,"passRate":0.38,"medianRunsPerTask":13,"passedMinutes":450,"notPassedMinutes":1152},
       {"stage":"verifying","runs":64,"passed":14,"failed":25,"aborted":25,"passRate":0.22,"medianRunsPerTask":6,"passedMinutes":342,"notPassedMinutes":1272},
       {"stage":"test_design","runs":33,"passed":29,"failed":4,"aborted":0,"passRate":0.88,"medianRunsPerTask":2,"passedMinutes":210,"notPassedMinutes":48},
       {"stage":"reviewing","runs":34,"passed":33,"failed":1,"aborted":0,"passRate":0.97,"medianRunsPerTask":1,"passedMinutes":180,"notPassedMinutes":7},
       {"stage":"triage","runs":22,"passed":20,"failed":2,"aborted":0,"passRate":0.91,"medianRunsPerTask":1,"passedMinutes":40,"notPassedMinutes":3},
       {"stage":"ci_watch","runs":18,"passed":14,"failed":4,"aborted":0,"passRate":0.78,"medianRunsPerTask":2,"passedMinutes":95,"notPassedMinutes":30},
       {"stage":"delivering","runs":21,"passed":14,"failed":7,"aborted":0,"passRate":0.67,"medianRunsPerTask":2,"passedMinutes":60,"notPassedMinutes":35},
       {"stage":"shipping","runs":30,"passed":22,"failed":8,"aborted":0,"passRate":0.73,"medianRunsPerTask":1,"passedMinutes":70,"notPassedMinutes":42},
       {"stage":"e2e","runs":15,"passed":15,"failed":0,"aborted":0,"passRate":1,"medianRunsPerTask":1,"passedMinutes":88,"notPassedMinutes":0}],
     "failures":[
       {"stage":"implementing","causes":[{"cause":"sweep","count":20,"minutes":238},{"cause":"aborted","count":16,"minutes":219},{"cause":"scope","count":15,"minutes":633},{"cause":"escalated","count":14,"minutes":27},{"cause":"uncommitted","count":4,"minutes":18},{"cause":"git","count":3,"minutes":2},{"cause":"other","count":1,"minutes":11}]},
       {"stage":"verifying","causes":[{"cause":"aborted","count":25,"minutes":246},{"cause":"check_command","count":11,"minutes":824},{"cause":"review_findings","count":8,"minutes":112},{"cause":"other","count":2,"minutes":24},{"cause":"escalated","count":2,"minutes":53},{"cause":"model_call","count":1,"minutes":4},{"cause":"schema","count":1,"minutes":10}]}],
     "helpers":[{"client":"implementing","calls":14,"failed":1,"minutes":22,"costUsd":1.84},{"client":"verifying","calls":9,"failed":0,"minutes":11,"costUsd":0.9},{"client":null,"calls":2,"failed":0,"minutes":1,"costUsd":0.05}]}
    """#

    private static let economy = #"""
    {"envelopes":{"implementing":{"samples":31,"envelope":140},"plan":{"samples":3,"envelope":null},"verifying":{"samples":40,"envelope":64}},
     "guard":[{"action":"stop","calls":40,"cause":"the same edit 6 times","at":"2025-12-01T10:00:00Z","runId":"run-91","pack":"implementing"},{"action":"redirect","calls":18,"cause":"reading one file again and again","at":"2025-11-30T10:00:00Z","runId":"run-88","pack":"verifying"}],
     "cost":{"exec":9400000,"overhead":760000,"overheadShare":0.075,"overheadUnpriced":3},
     "facts":[{"id":"f1","family":"test","source":"free","state":"active","text":"pnpm test runs vitest once, without watch","confirmations":14,"contradictions":0,"exercised":14,"fired":14},{"id":"f2","family":"env","source":"proposed","state":"candidate","text":"The e2e suite needs DATABASE_URL","confirmations":2,"contradictions":1,"exercised":3,"fired":2},{"id":"f3","family":"env","source":"proposed","state":"dropped","text":"Node 20 is required","confirmations":0,"contradictions":4}],
     "tools":{"implementing":{"mask":["web"],"proposal":[{"unit":"agent","unusedRuns":22,"cards":11}]},"plan":{"mask":["luna:notify"],"proposal":[]}}}
    """#

    private static let spec = #"""
    {"kind":"spec","ref":{"refs":[]},"spec":{"frames":[{"id":"12:4","name":"Receipt","viewport":{"width":390,"height":844},"states":[{"state":"default","nodeId":"12:5","suggestion":null},{"state":"loading","nodeId":null,"suggestion":{"note":"a skeleton of three lines"}},{"state":"error","nodeId":null,"suggestion":null}]}],"tokens":{"color":[{"name":"ink","value":"#1D1D22"},{"name":"accent","value":"#677492"}],"type":[{"name":"title","value":"22 bold"}],"spacing":[],"radius":[{"name":"card","value":"12"}]},"components":[{"name":"Button"},{"name":"Amount"}],"a11yNotes":[{"frame":"Receipt","note":"The total needs a label"}],"missing":["No hover for the button"]}}
    """#
}
