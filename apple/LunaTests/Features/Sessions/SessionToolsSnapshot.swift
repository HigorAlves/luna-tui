import AppKit
import LunaDesign
import LunaMachine
import SwiftUI
import Testing
@testable import Luna
import LunaCore

/// Renders the proposal cards, the bind chip and the notch's Inbox entry to PNGs, light and dark.
/// Opt-in: `TEST_RUNNER_LUNA_SNAPSHOT_DIR=/some/dir xcodebuild … test -only-testing:LunaTests/SessionToolsSnapshot`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"] != nil), .tags(.snapshot))
struct SessionToolsSnapshot {
    private var dir: URL { URL(fileURLWithPath: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"]!) }

    private func draw(_ view: some View, _ name: String, width: CGFloat = 620) throws {
        for dark in [false, true] {
            let hosting = NSHostingView(rootView: view.frame(width: width, alignment: .leading).padding(24).background(SettingsTheme.page).tint(SettingsTheme.accent).lunaEnvironment())
            hosting.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            hosting.frame = CGRect(origin: .zero, size: hosting.fittingSize)
            hosting.layoutSubtreeIfNeeded()
            let rep = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            try #require(rep.representation(using: .png, properties: [:])).write(to: dir.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
        }
    }

    private let names = ProposalNames(projects: [.init(id: "p", name: "Luna", prefix: "LUNA", repo: "github.com/acme/app")], labels: ["agents": "l", "notch": "n"], own: "p")
    private func tickets() throws -> ProposalContent {
        let json = #"""
        {"tickets":[
        {"ref":"a","title":"The session list keeps its place after a resume","priority":"high","estimateMinutes":45,"labels":["agents"],"description":"Selecting a row, quitting and coming back starts at the top. Keep the row and the scroll.","criteria":["The same row is picked after a relaunch","A row that is gone picks the next one"]},
        {"ref":"b","title":"Previous sessions page in fifties","estimateMinutes":90,"dependsOn":["a"]},
        {"title":"Search reads the previous ones too","priority":"low","labels":["notch"],"due":"2026-12-18","start":true}]}
        """#
        return ProposalContent(.tickets(try ProposalReader.tickets(JSONDecoder().decode(WireValue.self, from: Data(json.utf8)), names: names).get()), destination: "The Luna machine · Luna")
    }

    private func desk(_ made: [ProposalContent], _ after: (inout ProposalBook) -> Void = { _ in }) throws -> ProposalDesk {
        var book = ProposalBook()
        for content in made { _ = try book.propose(content, session: session.id, who: "Claude Code in Tighten the list", at: Date()).get() }
        after(&book)
        let desk = ProposalDesk(isOn: { true }, port: { ProposalPort() }, tell: { _, _ in }, working: { _ in true }, name: { _, _, id in id })
        desk.show(book)
        return desk
    }
    private let session = AgentSession(id: UUID(), kind: .claudeCode, cwd: FileManager.default.temporaryDirectory, title: "Tighten the list")

    private func column(_ desk: ProposalDesk) -> some View { VStack(spacing: 12) { ProposalCards(session: session, desk: desk) } }

    @Test func cards() throws {
        try draw(column(desk([tickets()])), "proposal-tickets")
        try draw(column(desk([tickets()]) { book in
            let card = book.cards[0], keys = card.content.keys
            _ = book.accept(card.id, shown: card.content, rows: Set(keys))
            book.landed(card.id, [keys[0]: .done("LUNA-61"), keys[1]: .done("LUNA-62"), keys[2]: .failed("LUNA-63 is made but didn't start: No checkout of acme/app on the machine.", retry: true)])
        }), "proposal-tickets-partly")
        try draw(column(desk([tickets()]) { book in
            let card = book.cards[0]
            _ = book.accept(card.id, shown: card.content, rows: Set(card.content.keys))
        }), "proposal-tickets-sending")
        try draw(column(desk([tickets()]) { book in
            let card = book.cards[0], keys = card.content.keys
            _ = book.accept(card.id, shown: card.content, rows: Set(keys.prefix(2)))
            book.landed(card.id, [keys[0]: .done("LUNA-61"), keys[1]: .done("LUNA-62")])
        }), "proposal-tickets-done")
        try draw(column(desk([
            ProposalContent(.slackReply(item: "s", text: "It is out: 4.2.1 went to production at 14:05.\n\nThe queue drained by 14:20, and nothing was lost. I'll post the cause here once the trace is read."),
                            destination: "Slack · Acme (T02ACME) · #incidents (C0412), shared outside Acme · in Mika (U0231)'s thread, as you", answers: .init(from: "Slack", text: "Is the fix out? Support has eleven people waiting.")),
            ProposalContent(.githubReply(repo: "acme/app", number: 212, thread: "t", body: "Done in 4f1c2aa: the host is stopped with its run."), destination: "GitHub · acme/app#212 · Sources/Host.swift:41, as higor",
                            answers: .init(from: "GitHub", text: "mkato: Doesn't this leak the listener?")),
            ProposalContent(.handOff(.init(ticket: "t", branch: "luna/luna-14-resume", note: "The list keeps its row; the paging is left.",
                                           text: .init(title: "Resume sessions", description: "Use --resume, and keep the list's place.", criteria: ["The row comes back", "The scroll too"]),
                                           changed: [.init(field: "criteria", before: "The row comes back")], seq: 1)), destination: "LUNA-14 · the machine's pipeline starts on it, as below"),
        ])), "proposal-sends")
        try draw(column(desk([
            ProposalContent(.jiraComment(JiraRef(site: "acme.atlassian.net", key: "PLAT-412"), body: "Fixed in 4.2.1."), destination: "Jira · acme.atlassian.net · PLAT-412 · Queue stalls under load"),
            ProposalContent(.startWork(ticket: "t"), destination: "LUNA-14 · Resume sessions · held by this session until it is handed off or released"),
            ProposalContent(.githubPull(GitHubOpenPR(repo: "github.com/acme/app", branch: "luna/luna-14-resume", title: "Keep the session list's place", body: "Closes LUNA-14.", base: "main")),
                            destination: "GitHub · acme/app · luna/luna-14-resume into main, as higor"),
        ])), "proposal-sends-2")
        let relayed = try desk([tickets()])
        try draw(ProposalCard(card: relayed.book.cards[0], relayedFrom: "Mod side", desk: relayed), "proposal-relayed")
    }

    @Test func chip() throws { try draw(BindChip(name: "LUNA-14") {}, "bind-chip", width: 200) }

    @Test func inbox() throws {
        var s = InboxQueue.Sources()
        s.proposals = [.init(id: UUID(), session: session.id, title: "Create 3 tickets", destination: "The Luna machine · Luna", who: "Claude Code in Tighten the list", since: Date().addingTimeInterval(-70))]
        let entry = InboxQueue.entries(s)[0]
        for dark in [false, true] {
            let view = VStack(spacing: 14) {
                NotchInboxCard(entry: entry, place: .queue(index: 0, count: 1)).frame(width: 560, height: 200)
                NotchInboxRow(entry: entry).frame(width: 560)
            }.padding(20).background(Color.black)
            NSAppearance.current = NSAppearance(named: dark ? .darkAqua : .aqua)
            let renderer = ImageRenderer(content: view.environment(\.colorScheme, dark ? .dark : .light).lunaEnvironment())
            renderer.scale = 2
            let png = try #require(renderer.nsImage?.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0) }?.representation(using: .png, properties: [:]))
            try png.write(to: dir.appendingPathComponent("inbox-proposal-\(dark ? "dark" : "light").png"))
        }
    }
}
