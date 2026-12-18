import AppKit
import LunaDesign
import LunaMachine
import SwiftUI
import Testing
@testable import Luna
import LunaCore
@testable import BuddyEngine

/// Renders the machine's board and a ticket nothing answered for to PNGs, light and dark. Opt-in:
/// `TEST_RUNNER_LUNA_SNAPSHOT_DIR=/some/dir xcodebuild test -only-testing:LunaTests/MachineBoardSnapshot`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"] != nil), .tags(.snapshot))
struct MachineBoardSnapshot {
    /// Made again for each appearance: a question is asked once, and a window has its own root.
    private func write(_ name: String, width: CGFloat, height: CGFloat, _ view: @MainActor () async throws -> some View) async throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"]!)
        for dark in [false, true] {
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
            // Awaited: a surface comes into its window a turn later, and what it opens after that.
            try await Task.sleep(for: .milliseconds(450))
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            window.close()
            try rep.representation(using: .png, properties: [:])?.write(to: dir.appending(path: "\(name)-\(dark ? "dark" : "light").png"))
        }
    }

    private func gate(_ state: String, _ requested: WireValue) -> [String: WireValue] {
        ["state": .string(state), "waitingOnYou": true, "gate": ["id": "g1", "state": .string(state), "requested": requested],
         "actions": [TicketJSON.action("approve", nil, confirm: state == "awaiting_ship" ? "This merges the pull request." : nil), TicketJSON.action("request_changes"), TicketJSON.action("reject"), TicketJSON.action("answer"),
                     TicketJSON.action("hold"), TicketJSON.action("archive"), TicketJSON.action("delete", confirm: "This deletes the ticket and its history.")]]
    }

    private func id(_ n: Int) -> String { "0f8c1d1e-0000-4000-8000-0000000000" + String(format: "%02d", n) }

    private var tickets: [WireValue] {
        let plan = gate("awaiting_approval", self.plan)
        return [
            TicketJSON.wire(["title": "Resume a session by its id", "actions": [TicketJSON.action("start"), TicketJSON.action("delete")]]),
            TicketJSON.wire(["id": .string(id(20)), "number": 20, "title": "Sort the pulls by what they need", "state": "triage", "actions": [], "column": "Triage", "running": true, "order": 1]),
            TicketJSON.wire(plan.merging(["id": .string(id(21)), "number": 21, "title": "Keep the row when the window closes", "column": "Plan", "order": 1, "manualPriority": "urgent"]) { $1 }),
            TicketJSON.wire(["id": .string(id(22)), "number": 22, "title": "Read the day's meetings once", "state": "implementing", "actions": [], "column": "Build", "running": true, "order": 1, "spentUsd": 1.25]),
            TicketJSON.wire(["id": .string(id(23)), "number": 23, "title": "A timeout for the read of the list", "state": "escalated", "actions": [], "column": "Build", "waitingOnYou": true, "reason": "Two tests fail.", "order": 2]),
            TicketJSON.wire(["id": .string(id(24)), "number": 24, "title": "The notice says who asked", "state": "in_session", "actions": [], "column": "Build", "execution": "session", "order": 3,
                             "session": ["sessionId": "s", "agent": "codex", "status": "working", "costUsd": 0.4, "summary": "Writing the test"]]),
            TicketJSON.wire(["id": .string(id(25)), "number": 25, "title": "Draw the empty state", "state": "evidence", "actions": [], "column": "Evidence", "running": true, "order": 1]),
            TicketJSON.wire(gate("awaiting_ship", ["gate": "ship_approval", "question": "Safe to release now?", "risk": "high"]).merging(["id": .string(id(26)), "number": 26, "title": "Upgrade the store's schema", "column": "Ship", "order": 1]) { $1 }),
            TicketJSON.wire(["id": .string(id(27)), "number": 27, "title": "Fix the flaky clock test", "state": "closed", "column": "Done", "order": 1]),
        ]
    }

    private let plan: WireValue = [
        "brief": "Keep the row where it was when the window is closed and opened again.", "criteria": ["The row comes back", "It is quick"],
        "plan": ["acceptance_criteria": [["id": "C1", "text": "The row comes back"], ["id": "C2", "text": "It takes under 50 ms"]],
                 "steps": [["description": "Store the row's id with the window's state", "est_loc": 40, "files": ["WindowState.swift", "RowStore.swift", "RowView.swift"]], ["description": "Read it as the window opens", "est_loc": 25, "files": ["RowView.swift"]]],
                 "out_of_scope": ["The iOS app"], "rollback": "Revert the commit; the key is ignored by older builds."],
        "coverageReport": ["gaps": ["C2"], "untestable": []], "risk": ["level": "medium", "scores": ["blast_radius": 2, "reversibility": 1.5]],
        "verdicts": ["coverage": "flag", "plan": "proceed", "risk": "skipped"], "flagged": ["coverage"], "planIssues": ["step 1 names no test"],
        "assumptions": ["One window at a time"], "cases": [["id": "S1", "title": "The row is there after a reopen", "criterion_ref": "C1", "type": "happy", "layer": "unit", "approach": "Close and open the window in a test host"]],
    ]

    private func rig() async throws -> MachineBoardRig {
        let rig = MachineBoardRig(tickets: tickets)
        try await rig.live()
        return rig
    }

    private func board(_ rig: MachineBoardRig, inbox: Bool = false) -> some View {
        BoardView(selectedTask: .constant(nil), filter: .constant(.init()), onOpenSession: { _ in }, inboxMode: inbox).environment(rig.store).keyRoot(KeyRouter())
    }

    @Test func renderTheBoard() async throws {
        let nav = BoardNavigator.shared, was = nav.band
        nav.band = .board
        defer { nav.band = was }
        let live = try await rig()
        try await write("board", width: 1440, height: 820) { board(live) }
        let refused = try await rig()
        refused.store.place(TicketJSON.id, to: .build)
        try await write("board-refused", width: 1440, height: 820) { board(refused) }
        let asks = try await rig()
        try await write("board-asks", width: 1440, height: 820) { asks.store.ask(BoardAsk(title: "Move LUNA-26 to Done?", message: "This merges the pull request.", verb: "Merge", destructive: true) { _ in }); return board(asks) }
        let reason = try await rig()
        try await write("board-asks-why", width: 1440, height: 820) { reason.store.ask(BoardAsk(title: "Send LUNA-21 back?", message: "What is to change", verb: "Send back", wantsReason: true) { _ in }); return board(reason) }
        try await write("inbox", width: 1440, height: 420) { board(live, inbox: true) }
        let away = try await rig()
        away.down()
        try await write("board-away", width: 1440, height: 820) { board(away) }
    }

    @Test func renderWhatWasntMade() async throws {
        let nav = BoardNavigator.shared, was = nav.band
        nav.band = .board
        defer { nav.band = was }
        let rig = try await rig()
        rig.machine.fail("POST /tasks", .timedOut)
        let made = rig.store.addTask(title: "Ask before the list is cleared", brief: "It is lost otherwise.", project: UUID(uuidString: TicketJSON.project))
        await eventually("unmade") { rig.store.task(made.id)?.machine?.unmade != nil }
        rig.store.clearRefusal()
        try await write("board-unmade", width: 1440, height: 520) { board(rig) }
        let store = rig.store
        try await write("ticket-unmade", width: 1180, height: 620) {
            let workspace = TicketWorkspace(id: made.id, source: rig.domain, verbs: TicketVerbs(source: rig.domain, store: { store }, approver: { nil }))
            return TicketPage(workspace: workspace, task: store.task(made.id)!, order: [made.id], onOpenSession: { _ in }, onBack: {}, onOpen: { _ in }).environment(store).keyRoot(KeyRouter())
        }
    }
}
