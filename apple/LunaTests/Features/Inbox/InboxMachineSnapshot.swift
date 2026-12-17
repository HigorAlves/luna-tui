import AppKit
import LunaDesign
import LunaMachine
import SwiftUI
import Testing
@testable import Luna
import LunaCore
@testable import BuddyEngine

/// Renders the machine's Inbox (the window's, its digest, its settings, the
/// notch's and Home) to PNGs, light and dark, for a person to compare with the
/// study's InboxView, DigestView, NotchInbox and NotchHome. Nothing is read or
/// sent. Opt-in: `TEST_RUNNER_LUNA_SNAPSHOT_DIR=/some/dir xcodebuild test -only-testing:LunaTests/InboxMachineSnapshot`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"] != nil), .tags(.snapshot))
struct InboxMachineSnapshot {
    private var dir: URL { URL(fileURLWithPath: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"]!) }

    private func write(_ name: String, width: CGFloat, height: CGFloat, dark: [Bool] = [false, true], _ view: @MainActor () async throws -> some View, then: @MainActor () -> Void = {}) async throws {
        for dark in dark {
            NSAppearance.current = NSAppearance(named: dark ? .darkAqua : .aqua)
            let host = NSHostingView(rootView: try await view().frame(width: width, height: height).background(SettingsTheme.page).tint(SettingsTheme.accent).environment(\.colorScheme, dark ? .dark : .light).lunaEnvironment())
            host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            host.frame = CGRect(x: 0, y: 0, width: width, height: height)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.setFrameOrigin(NSPoint(x: -9000, y: -9000))
            window.orderFrontRegardless()
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(450))
            then()
            try await Task.sleep(for: .milliseconds(450))
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            window.close()
            try rep.representation(using: .png, properties: [:])?.write(to: dir.appending(path: "\(name)-\(dark ? "dark" : "light").png"))
        }
    }

    private func id(_ n: Int) -> String { "0f8c1d1e-0000-4000-8000-0000000000" + String(format: "%02d", n) }
    private func ago(_ m: Double) -> String { Date().addingTimeInterval(-m * 60).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)) }

    private var tickets: [WireValue] {
        [InboxMachineViewTests.gate(id(48), 48, "Board: fixed stages", state: "awaiting_approval", gate: "g48"),
         InboxMachineViewTests.gate(id(42), 42, "Multi-select question cards", state: "awaiting_design", gate: "g42", reason: "Two people approve this one."),
         InboxMachineViewTests.gate(id(40), 40, "Claude control protocol", state: "awaiting_ship", gate: "g40", confirm: "This merges the pull request."),
         InboxMachineViewTests.gate(id(44), 44, "API key path", state: "awaiting_answers", gate: "g44"),
         InboxMachineViewTests.gate(id(43), 43, "Usage tracker", state: "escalated", gate: "g43"),
         TicketJSON.wire(["id": .string(id(50)), "number": 50, "title": "Read the day's meetings once", "state": "implementing", "actions": [], "column": "Build", "running": true])]
    }

    private var items: [WireValue] {
        func t(_ n: Int, _ split: String, _ title: String, _ why: String, _ since: Double, gate: Bool = true, together: Bool = true, overdue: Bool = false, actions: [WireValue] = [TicketJSON.action("approve")], seen: Bool = false) -> WireValue {
            InboxJSON.item("task:\(id(n))", split: split, task: id(n), title: title, why: why, since: ago(since), gate: gate ? "g\(n)" : nil, together: together, overdue: overdue, actions: actions, seen: seen ? ago(1) : nil)
        }
        return [t(40, "approve", "Claude control protocol", "choose ship", 130, overdue: true, actions: [TicketJSON.action("approve", confirm: "This merges the pull request.")]),
                t(43, "failed", "Usage tracker", "lint failed 3 times on UsageTracker.swift", 240, together: false, seen: true),
                InboxJSON.item("slack:T1:C1:1.2", kind: "slack", split: "reply", task: nil, title: "#incidents @mika", why: "beta.14 crashes on wake for two of us", since: ago(12), gate: nil, priority: "P0", overdue: true, actions: []),
                t(48, "approve", "Board: fixed stages", "approve plan", 52),
                InboxJSON.item("pr:acme/pandacode#212", kind: "pr", split: "pr", task: nil, title: "acme/pandacode#212 Warm agents keep their MCP host", why: "Review requested", since: ago(3 * 1440), gate: nil, actions: [], seen: ago(1)),
                t(44, "review", "API key path", "answer questions", 60, together: false),
                t(42, "approve", "Multi-select question cards", "sign off design", 18, actions: [TicketJSON.action("approve", "Two people approve this one.")], seen: true),
                t(50, "stale", "Read the day's meetings once", "implementing: nothing heard from it", 25, gate: false),
                InboxJSON.item("ticket_draft:d1", kind: "ticket_draft", split: "review", task: nil, title: "PLAT-399 Split the import", why: "split proposal draft", since: ago(90), gate: nil, actions: []),
                InboxJSON.item("base:acme/app:base", kind: "base", split: "machine", task: nil, title: "acme/app", why: "node:22-bookworm waits for approval", since: ago(300), gate: nil, actions: []),
                InboxJSON.item("mcp:linear", kind: "mcp", split: "machine", task: nil, title: "linear", why: "not logged in", since: ago(400), gate: nil, actions: [])]
    }

    private var digest: MachineDigest {
        try! JSONDecoder().decode(MachineDigest.self, from: Data(#"{"since":"\#(ago(15 * 60))","groups":[{"group":"shipped","taskIds":["\#(id(40))","\#(id(50))"]},{"group":"escalated","taskIds":["\#(id(43))"]},{"group":"needs_you","taskIds":["\#(id(48))","\#(id(42))","\#(id(44))"]}]}"#.utf8))
    }

    private func with(_ body: (MachineBoardRig, FakeInboxSource) async throws -> Void) async throws {
        let nav = BoardNavigator.shared, inbox = InboxMachine.shared, was = (nav.band, nav.inboxTab, nav.ritual, inbox.readsNow)
        defer { nav.band = was.0; nav.inboxTab = was.1; nav.ritual = was.2; nav.inboxDigest = false; inbox.take(nil); inbox.readsNow = was.3 }
        let rig = MachineBoardRig(tickets: tickets)
        try await rig.live()
        inbox.readsNow = { .init(tickets: true, github: true, slack: true) }
        let source = FakeInboxSource(items)
        source.items.sort { ($0.since ?? .distantPast) < ($1.since ?? .distantPast) }
        source.digest = digest
        inbox.take(source)
        nav.ritual = nil
        nav.inboxTab = "all"
        await eventually("needs") { InboxNeeds.shared.snapshot.machine?.count == source.items.count }
        try await body(rig, source)
    }

    private func window(_ rig: MachineBoardRig, _ router: KeyRouter) -> some View {
        BoardView(selectedTask: .constant(nil), filter: .constant(.init()), onOpenSession: { _ in }, inboxMode: true).environment(rig.store).keyRoot(router)
    }

    @Test func renderTheWindow() async throws {
        let nav = BoardNavigator.shared
        try await with { rig, source in
            for tab in ["all", "tickets", "pulls", "setup"] {
                nav.inboxTab = tab
                try await write("inbox-A-\(tab)", width: 1440, height: 820) { window(rig, KeyRouter()) }
            }
            nav.inboxTab = "all"
            try await write("inbox-wide-1950", width: 1950, height: 1100) { window(rig, KeyRouter()) }
            try await write("inbox-wide-1300", width: 1300, height: 820) { window(rig, KeyRouter()) }
            try await write("inbox-wide-narrow", width: 860, height: 620) { window(rig, KeyRouter()) }
            try await write("inbox-A-narrow", width: 900, height: 620) { window(rig, KeyRouter()) }
            var router = KeyRouter()
            try await write("inbox-A-prompt-approve-all", width: 1440, height: 820, { router = KeyRouter(); return window(rig, router) }, then: {
                let verbs = InboxMachineVerbs(inbox: .shared, refuse: { _ in })
                if let prompt = verbs.approveAll(source.items, board: rig.store.board) { router.front?.ask(prompt) }
            })
            try await write("inbox-A-prompt-snooze", width: 1440, height: 820, { router = KeyRouter(); return window(rig, router) }, then: {
                router.front?.ask(InboxMachineVerbs(inbox: .shared, refuse: { _ in }).snooze(source.items[0], name: "LUNA-40"))
            })
            InboxMachine.shared.show([.init(id: "a", name: "LUNA-48", why: nil), .init(id: "b", name: "LUNA-40", why: "the gate is not the open one")])
            try await write("inbox-A-results", width: 1440, height: 820) { window(rig, KeyRouter()) }
            InboxMachine.shared.show([])
            nav.inboxDigest = true
            // The view lets go of it as it leaves: set again for each appearance.
            try await write("inbox-A-digest", width: 1440, height: 820) { nav.inboxDigest = true; return window(rig, KeyRouter()) }
            nav.inboxDigest = false
            source.refusal = "The Luna machine isn't running at 127.0.0.1:4318."
            rig.down()
            try await write("inbox-A-away", width: 1440, height: 820) { window(rig, KeyRouter()) }
            source.refusal = nil
            source.items = []
            source.digest = nil
        }
        try await with { rig, source in
            source.items = []
            source.digest = nil
            await eventually("empty") { InboxNeeds.shared.snapshot.machine?.isEmpty == true }
            try await write("inbox-wide-empty", width: 1950, height: 820) { window(rig, KeyRouter()) }
            try await write("inbox-A-empty", width: 1440, height: 820) { window(rig, KeyRouter()) }
        }
    }

    /// The pane's five states at three pane widths (the list takes 720 pt beside it): a plan gate, a run that gave up, a pull request, a setup.
    @Test func renderTheOptionOnePane() async throws {
        let states: [(String, String)] = [("plan", "Board: fixed stages"), ("failed", "Usage tracker"), ("pr", "Warm agents keep"), ("setup", "linear")]
        try await with { rig, source in
            let all = source.items
            for (name, match) in states {
                source.items = all.filter { $0.title.contains(match) }
                await eventually("one") { InboxNeeds.shared.snapshot.machine?.count == source.items.count }
                for (suffix, width) in [("1950", 2710.0), ("1300", 2060), ("900", 1660)] {
                    try await write("inbox-opt1-\(name)-\(suffix)", width: width, height: 1000) { window(rig, KeyRouter()) }
                }
            }
        }
    }

    @Test func renderTheNotch() async throws {
        let state = IslandState.shared, deck = InboxDeck.shared
        let saved = (state.mode, state.view, deck.source)
        defer { deck.source = saved.2; deck.preview(InboxVisit()); state.setMode(saved.0); state.setView(saved.1) }
        try await with { rig, source in
            var s = InboxQueue.Sources(now: Date())
            let all = source.items
            s.machine = all.filter { $0.kind != .slack }.map { item in
                var card = InboxQueue.MachineCard(item: item)
                if let id = item.taskId.flatMap(UUID.init(uuidString:)), let t = rig.store.task(id) {
                    card.ticket = InboxDeck.ticket(t, board: rig.store.board)
                    card.state = t.machine?.state
                }
                return card
            }
            s.messages = InboxDeck.machineMessages(all)
            let fixed = s
            deck.source = { now in var s = fixed; s.now = now; return s }
            state.setMode(.expanded)
            state.setView(.inbox)
            let es = deck.entries()
            for (name, key) in [("ship", "task:\(id(40))"), ("plan", "task:\(id(48))"), ("off", "task:\(id(42))"), ("failed", "task:\(id(43))"), ("pr", "pr:acme/pandacode#212"), ("base", "base:acme/app:base")] {
                var v = InboxVisit()
                v.sync(es)
                v.show("machine-" + key, es)
                deck.preview(v)
                try await island("notch-inbox-\(name)", state, height: IslandConst.viewLayouts[.inbox]!.height)
            }
            state.setView(.overview)
            try await island("notch-home", state, height: IslandConst.viewLayouts[.overview]!.height)
        }
    }

    private func island(_ name: String, _ state: IslandState, height: CGFloat) async throws {
        let w = IslandConst.expandedWidth
        for dark in [false, true] {
            NSAppearance.current = NSAppearance(named: dark ? .darkAqua : .aqua)
            let view = ZStack(alignment: .topLeading) {
                IslandShape(width: w, height: height, cornerRadius: IslandConst.expandedCorner, topRadius: 0).fill(Color.black)
                IslandContentView(state: state).frame(width: w, height: height)
                BotPlacement(state: state, islandW: w, islandH: height)
            }
            .frame(width: w, height: height, alignment: .topLeading).padding(20).background(Color(hex: dark ? "#2B2A40" : "#5B5A82")).environment(\.colorScheme, .dark)
            let renderer = ImageRenderer(content: view.lunaEnvironment())
            renderer.scale = 2
            let image = try #require(renderer.nsImage)
            let png = try #require(image.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0) }?.representation(using: .png, properties: [:]))
            try png.write(to: dir.appending(path: "\(name)-\(dark ? "dark" : "light").png"))
        }
    }

    #if !APPSTORE
    @Test func renderTheSettings() async throws {
        let machine = FakeMachine(), switches = FeatureFlags(defaults: nil)
        for enabled in [true, false] {
            machine.answer("GET /settings/inbox", 200, #"{"area":"inbox","rev":2,"enabled":\#(enabled),"values":{"muted":["jira_moved"]}}"#)
            machine.answer("GET /inbox", 200, InboxJSON.view([]))
            machine.answer("GET /digest", 200, #"{"since":null,"groups":[]}"#)
            machine.answer("GET /notices", 200, InboxJSON.notices([]))
            let link = MachineLink(client: MachineClient(transport: machine, tokens: { _ in "t" }), isTestHost: false)
            let domain = MachineInboxDomain(link: link, ledgers: .init(defaults: nil), inbox: { nil }, say: { _ in [] })
            domain.statusChanged(.live)
            try await domain.readAfterReady(nil)
            try await write("settings-inbox-\(enabled ? "on" : "off")", width: 640, height: enabled ? 620 : 260) { ScrollView { MachineInboxSettings(domain: domain).padding(20) } }
            if !enabled {
                domain.statusChanged(.down("The Luna machine isn't running at 127.0.0.1:4318."))
                try await write("settings-inbox-away", width: 640, height: 300) { ScrollView { MachineInboxSettings(domain: domain).padding(20) } }
            }
        }
    }
    #endif

    /// Inbox → Teams (Teams stays Luna's own): Rafa's post with its replies, then the tab failing.
    @Test func theTeamsTab() async throws {
        let now = Date()
        let teams = TeamsInbox.shared
        defer {
            teams.previewThreads = [:]
            teams.signOut()
            InboxTeamsPane.shared.pick(nil)
        }
        teams.adopt(TeamsTokens(access: "AT", refresh: "RT", expiresAt: now.addingTimeInterval(3600),
                                scopes: TeamsSettings.baseScopes + ["ChannelMessage.Read.All"], tenantId: "TEN-1"),
                    account: TeamsInboxTests.account)
        teams.previewThreads = [TeamsStudy.postId: TeamsStudy.thread(now)]
        teams.preview(state: .connected, signedIn: true, items: TeamsStudy.items(now), presence: TeamsPresence(availability: "Busy"),
                      lastRead: now.addingTimeInterval(-40))
        InboxTeamsPane.shared.pick(TeamsStudy.postId)
        try await write("inbox-teams-tab", width: 1100, height: 640) { InboxTeamsView(board: Board(), onOpen: { _ in }).background(WindowChrome.raised) }
        teams.preview(state: .failed("Microsoft refused the sign-in (401)."), signedIn: true, items: [], lastRead: now.addingTimeInterval(-3_600))
        try await write("inbox-teams-tab-failed", width: 1100, height: 420) { InboxTeamsView(board: Board(), onOpen: { _ in }).background(WindowChrome.raised) }
    }
}
