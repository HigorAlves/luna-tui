import AppKit
import LunaDesign
import LunaMachine
import SwiftUI
import Testing
@testable import Luna
import LunaCore
@testable import BuddyEngine

/// Renders Slack's machine screens to PNGs, light and dark, on a scripted machine.
/// Opt-in: `TEST_RUNNER_LUNA_SNAPSHOT_DIR=/some/dir xcodebuild … test -only-testing:LunaTests/MachineSlackSnapshot`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"] != nil), .tags(.snapshot))
struct MachineSlackSnapshot {
    private let machine = FakeMachine()
    private let fake = FakeHost()
    nonisolated private static let acme = #"{"teamId":"T1","teamName":"Acme","userId":"U1","userName":"higor"}"#

    private func draw(_ view: some View, _ name: String, width: CGFloat? = 500) throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"]!)
        for dark in [false, true] {
            let hosting = NSHostingView(rootView: view.frame(width: width, alignment: .leading).padding(width == nil ? 0 : 24).background(SettingsTheme.page).tint(SettingsTheme.accent).lunaEnvironment())
            hosting.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            hosting.frame = CGRect(origin: .zero, size: hosting.fittingSize)
            hosting.layoutSubtreeIfNeeded()
            let rep = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            try #require(rep.representation(using: .png, properties: [:])).write(to: dir.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
        }
    }

    private struct Rig { let connection: MachineConnection; let domain: MachineSlackDomain; let inbox: SlackInbox; let desk: CredentialDesk }

    private func rig(enabled: Bool) async -> Rig {
        machine.answer("GET /health", 200, #"{"ok":true,"instanceId":"i1"}"#)
        machine.answer("GET /tasks", 200, "[]")
        machine.settings(.slack, rev: 4, enabled: enabled, values: ["vips": ["mika"], "muted": ["random"], "p0Keywords": ["incident", "outage"],
                                                                    "replyClocks": ["P0": 600, "P1": 1800, "P2": 3600, "P3": .null],
                                                                    "quietHours": ["start": "20:00", "end": "08:00"], "scope": "all", "intervalSeconds": 60, "markRead": true])
        machine.answer("GET /slack/items", 200, #"{"items":[],"watches":[],"workspaces":[{"id":"T1","name":"Acme","credential":"a","polledAt":"2026-12-01T10:00:00Z","error":null,"socket":"connected"}]}"#)
        machine.credentials(FakeMachine.credential("a", kind: .slack, identity: Self.acme))
        let inbox = SlackInbox()
        let c = MachineConnection(client: MachineClient(transport: machine, tokens: fake.tokens), isTestHost: false, host: fake.host, running: { _ in [] },
                                  workspace: NotificationCenter(), pause: { _ in try await Task.sleep(for: .milliseconds(5)) })
        let d = MachineSlackDomain(link: c.link, inbox: { inbox })
        c.register(d)
        c.configurationChanged()
        await eventually("read") { d.status == .live && d.snapshot != nil }
        let desk = CredentialDesk(.slack) { c.client }
        await desk.load()
        return Rig(connection: c, domain: d, inbox: inbox, desk: desk)
    }

    private func pane(_ r: Rig) -> some View {
        MachineSlackSettings(domain: r.domain, desk: r.desk, place: "the Luna machine on this Mac")
    }

    @Test func settings() async throws {
        let on = await rig(enabled: true)
        try draw(pane(on), "slack-settings")
        machine.settings(.slack, rev: 9, enabled: false)
        machine.changed(.settings, #""area":"slack","rev":9"#)
        await eventually("off there") { on.domain.kept?.enabled == false }
        try draw(pane(on), "slack-settings-off-there")
    }

    nonisolated private static func item(_ id: String, _ team: String, _ split: String, _ who: String, _ text: String, _ priority: String = "P1", more: String = "") -> String {
        #"{"id":"\#(id)","workspace":"\#(team)","kind":"mention","channel":{"id":"C1","name":"incidents","kind":"channel"},"author":{"id":"\#(who)","name":"\#(who)","isBot":false},"text":"\#(text)","threadTs":"1.1","context":[],"permalink":"https://acme.slack.com/x","ts":"2026-12-01T10:00:00.000Z","matched":["me"],"count":2,"replies":1,"youReplied":false,"dueAt":"2026-12-01T10:30:00.000Z","triage":{"priority":"\#(priority)","category":"question","expectsReply":true,"summary":"s","why":"a VIP","by":"model","overridden":false},"split":"\#(split)","linked":{"pr":null,"taskId":null}\#(more)}"#
    }

    private func seeded() async -> Rig {
        let r = await rig(enabled: true)
        let items = [
            Self.item("T1:C1:1.1", "T1", "needs_reply", "Mika Kato", "beta.14 crashes on wake for two of us, can you look?", "P0", more: #","draft":{"id":"d","kind":"reply","text":"On it, I have the crash log.","hash":"h","expiresAt":"x"},"conversation":{"classification":{"kind":"bug","verdict":"ask"},"shortlist":[{"id":"t1","kind":"open","title":"Crash on wake"}],"relation":{"type":"ask","target":null}}"#),
            Self.item("T2:C1:2.1", "T2", "needs_reply", "Rafa Souza", "Can you review the rollout plan today?"),
            Self.item("T1:C1:3.1", "T1", "waiting_on_them", "Tomás Lima", "Which build is this on?", "P2"),
            Self.item("T1:C1:4.1", "T1", "done", "Ana Dias", "Thanks!", "P3")].joined(separator: ",")
        machine.answer("GET /slack/items", 200, #"{"items":[\#(items)],"watches":[{"id":"w0","workspace":"T1","kind":"broadcast","value":"here","label":"@here","channels":[],"enabled":true,"builtin":true,"priority":null},{"id":"w1","workspace":"T1","kind":"usergroup","value":"S1","label":"@platform-team","channels":[],"enabled":true,"builtin":false,"priority":"P1"},{"id":"w2","workspace":"T2","kind":"keyword","value":"luna","label":"luna","channels":["C1","C2"],"enabled":false,"builtin":false,"priority":null}],"workspaces":[{"id":"T1","name":"Acme","credential":"a","polledAt":"2026-12-01T10:00:00Z","error":null,"socket":"connected","scope":"all"},{"id":"T2","name":"Globex","credential":"b","polledAt":"2026-12-01T09:48:00Z","error":"ratelimited","socket":"off","scope":"all"}]}"#)
        machine.changed(.slack)
        await eventually("seeded") { r.inbox.items.count == 4 }
        r.inbox.previewThreads = ["T1:C1:1.1": [
            SlackMessage(ts: "1796119200.0", author: SlackAuthor(id: "U2", name: "Mika Kato", isBot: false), text: "beta.14 crashes on wake for two of us, can you look?"),
            SlackMessage(ts: "1796119260.0", author: SlackAuthor(id: "U3", name: "Tomás Lima", isBot: false), text: "Same here", files: ["Luna.ips"])]]
        return r
    }

    @Test func tab() async throws {
        let r = await seeded()
        let shared = InboxSlackPane.shared, was = shared.slack
        shared.slack = r.inbox
        defer { shared.slack = was; shared.pick(nil); shared.drafts = [:]; shared.openGroups = [] }
        shared.pick("T1:C1:1.1")
        await shared.loadThread("T1:C1:1.1")
        try draw(InboxSlackView(board: Board(), onOpen: { _ in }).frame(width: 1100, height: 640).background(WindowChrome.raised), "slack-tab", width: nil)
        machine.refuse("POST /slack/items/T1:C1:1.1/reply", 502, "slack_unknown", message: "Slack didn't answer in time")
        machine.answer("GET /slack/items/T1:C1:1.1/thread", 200, #"{"messages":[],"truncated":false,"error":null}"#)
        r.inbox.previewThreads = [:]
        await shared.send("T1:C1:1.1")
        try draw(InboxSlackView(board: Board(), onOpen: { _ in }).frame(width: 1100, height: 640).background(WindowChrome.raised), "slack-may-have-been-sent", width: nil)
        try draw(SlackWatchesSheet(slack: r.inbox, close: {}, picked: "w1"), "slack-watches", width: nil)
        try draw(SlackWatchAddSheet(slack: r.inbox, teams: [("T1", "Acme"), ("T2", "Globex")], close: {}), "slack-watch-add", width: nil)
        try draw(SlackTicketSheet(item: r.inbox.items["T1:C1:1.1"]!, slack: r.inbox, close: {}), "slack-ticket", width: nil)
        // The footers' keys are there in a window alone.
        for dark in [false, true] {
            for (view, name, size) in [(AnyView(InboxSlackView(board: Board(), onOpen: { _ in })), "slack-tab-keys", (1100, 640)),
                                       (AnyView(SlackWatchesSheet(slack: r.inbox, close: {}, picked: "w1")), "slack-watches-keys", (480, 330))] as [(AnyView, String, (CGFloat, CGFloat))] {
                let window = KeyWindow(view.frame(maxWidth: .infinity, maxHeight: .infinity).background(SettingsTheme.page).environment(\.colorScheme, dark ? .dark : .light), width: size.0, height: size.1)
                let appearance = try #require(NSAppearance(named: dark ? .darkAqua : .aqua))
                window.window.appearance = appearance
                window.host.appearance = appearance
                await window.rest(400)
                let rep = try #require(window.host.bitmapImageRepForCachingDisplay(in: window.host.bounds))
                appearance.performAsCurrentDrawingAppearance { window.host.cacheDisplay(in: window.host.bounds, to: rep) }
                let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"]!)
                try #require(rep.representation(using: .png, properties: [:])).write(to: dir.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
                window.close()
            }
        }
        machine.fail("GET /health", .cannotConnectToHost)
        machine.drop()
        await eventually("down") { r.domain.problem != nil }
        try draw(InboxSlackView(board: Board(), onOpen: { _ in }).frame(width: 1100, height: 640).background(WindowChrome.raised), "slack-tab-offline", width: nil)
        try draw(pane(r), "slack-settings-unreachable")
    }
}
