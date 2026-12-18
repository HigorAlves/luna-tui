import Testing
import LunaDesign
import SwiftUI
import AppKit
@testable import Luna
import LunaCore
@testable import BuddyEngine

/// Renders a prompt that mentioned a ticket, a pull request, a Jira issue and
/// a Slack thread, with their cards under it, light and dark, to compare by eye.
/// Opt-in: `TEST_RUNNER_LUNA_SNAPSHOT_DIR=/some/dir xcodebuild test …`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"] != nil), .tags(.snapshot))
struct MentionCardsSnapshot {
    private var dir: URL { URL(fileURLWithPath: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"]!) }

    @Test func renderAPromptWithItsCards() throws {
        let task = SessionMention(token: "LUNA-14", ref: .task(UUID()))
        let pull = SessionMention(token: "luna#29", ref: .pull("HigorAlves/luna#29"))
        let issue = SessionMention(token: "PLAT-412", ref: .jira("PLAT-412"))
        let thread = SessionMention(token: "slack:incidents", ref: .slack("C1:1"))
        typealias M = MentionCardModel
        let cards: [MentionRef: MentionCardModel] = [
            task.ref: M(symbol: MentionSource.task.symbol, kicker: "LUNA-14 · Ticket · Luna", priority: .high,
                        badges: [.init(text: "Build", tone: .plain), .init(text: "Agent working", tone: .working)],
                        title: "Hook state hardening",
                        excerpt: "Keep the hook's state across relaunches so a restart never drops a pending approval or a question the notch was showing.",
                        progress: .init(done: 2, total: 5, label: "criteria"),
                        facts: [.init(symbol: "arrow.triangle.branch", text: "feat/hook-state"),
                                .init(symbol: "arrow.triangle.pull", text: "PR #29 · checks failing", tone: .alarm)]),
            pull.ref: M(symbol: MentionSource.pull.symbol, kicker: "luna#29 · Pull request",
                        badges: [.init(text: "Checks failing", tone: .alarm), .init(text: "Changes requested", tone: .waiting)],
                        title: "Session redesign", excerpt: "redesign → main · by @mkato · Failing: test, lint",
                        facts: [.init(symbol: "exclamationmark.triangle", text: "Conflicts", tone: .alarm),
                                .init(symbol: "text.bubble", text: "2 open threads", tone: .waiting)]),
            thread.ref: M(symbol: MentionSource.slack.symbol, kicker: "#incidents · Slack",
                          badges: [.init(text: "P0", tone: .alarm), .init(text: "Needs a reply", tone: .waiting)],
                          title: "Mika Kato", excerpt: "Is the hook fix going out today? Support has three tickets about lost approvals.",
                          facts: [.init(symbol: "arrowshape.turn.up.left", text: "4 replies")]),
        ]
        let text = "Pick up @LUNA-14: the failing check on @luna#29 is the same bug as @PLAT-412. Mika asked in @slack:incidents."
        for (look, name) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let view = VStack(alignment: .trailing, spacing: 8) {
                PromptBubble(text: text, mentions: [task, pull, issue, thread])
                MentionCards(mentions: [task, pull, issue, thread], resolve: { cards[$0] })
                    .frame(maxWidth: 490, alignment: .trailing)
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .trailing)
            try render(view, width: 760, height: 520, name: "mention-cards-\(look)", appearance: name)
        }
    }

    @Test func renderThePinnedTicket() throws {
        let now = Date()
        var b = Board()
        let p = BoardProject(name: "Luna", prefix: "LUNA")
        b.projects = [p]
        let session = UUID()
        var t = BoardTask(number: 47, title: "Session window redesign", columnId: BoardStage.build.rawValue, order: 1)
        t.projectId = p.id
        t.priority = .high
        t.stageSince = now.addingTimeInterval(-3 * 3600 - 20 * 60)
        t.acceptance = [BoardCheck(text: "The ticket is pinned under the header", done: true),
                        BoardCheck(text: "Phases show as stops", done: true),
                        BoardCheck(text: "Clocks turn amber at 80 %"),
                        BoardCheck(text: "Looks right appears in Evidence")]
        t.checklist = [BoardCheck(text: "Write SessionTicket", done: true), BoardCheck(text: "Snapshot it")]
        t.branch = "feat/session-pin"
        var run = BoardRun(id: session, agentSessionId: "abc", kind: .claudeCode, startedAt: now.addingTimeInterval(-3600))
        run.phase = "Implementing"; run.phaseIndex = 1; run.totalPhases = 5; run.state = .working
        run.spend = [BoardSpend(at: now, usd: 4.2)]
        t.runs = [run]
        b.tasks = [t]
        let pin = SessionTicket.make(task: t, board: b, session: session, now: now)
        for (look, name) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            try render(SessionTicketCard(pin: pin, onOpen: {}), width: 900, height: 230, name: "ticket-pin-\(look)", appearance: name)
        }
    }

    private func render(_ content: some View, width: CGFloat, height: CGFloat, name: String, appearance: NSAppearance.Name) throws {
        let host = NSHostingView(rootView: content.frame(width: width, height: height, alignment: .top).background(SettingsTheme.page).lunaEnvironment())
        host.appearance = NSAppearance(named: appearance)
        host.frame = NSRect(x: 0, y: 0, width: width, height: height)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = host.appearance
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let png = try #require(rep.representation(using: .png, properties: [:]))
        try png.write(to: dir.appendingPathComponent("\(name).png"))
    }
}
