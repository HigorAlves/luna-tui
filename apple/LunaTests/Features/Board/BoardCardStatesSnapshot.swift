import AppKit
import LunaDesign
import LunaMachine
import SwiftUI
import Testing
@testable import Luna
import LunaCore
@testable import BuddyEngine

/// BoardCards.dc.html and Board.dc.html size the card slightly differently; Board (the real board) wins, so the card follows it.
/// The study's "card, in each state" page (BoardCards.dc.html) as Luna draws it from machine-shaped tickets: a gate, a
/// session with its pull request and checks, a plan. Light and dark, in the artboard's 720 x 760 grid. Opt-in:
/// `TEST_RUNNER_LUNA_SNAPSHOT_DIR=/some/dir xcodebuild test -only-testing:LunaTests/BoardCardStatesSnapshot`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"] != nil), .tags(.snapshot))
struct BoardCardStatesSnapshot {
    private func id(_ n: Int) -> String { "0f8c1d1e-0000-4000-8000-0000000000" + String(format: "%02d", n) }

    private func ticket(_ n: Int, _ title: String, _ changes: [String: WireValue] = [:]) -> WireValue {
        TicketJSON.wire(["id": .string(id(n)), "number": .int(n), "title": .string(title), "manualPriority": "medium", "estimateMinutes": nil, "day": nil, "dayOrder": nil,
                         "startMinute": nil, "actions": []].merging(changes) { $1 })
    }

    private func criteria(_ n: Int) -> WireValue { .array((1...n).map { .string("Criterion \($0)") }) }

    private let session = { (status: String, summary: String?, pr: Int?, checks: WireValue) -> WireValue in
        var s: [String: WireValue] = ["sessionId": "s", "agent": "claude-code", "status": .string(status), "summary": summary.map(WireValue.string) ?? .null, "checks": checks]
        if let pr { s["pr"] = ["repo": "github.com/acme/app", "number": .int(pr), "state": "open"] }
        return .object(s)
    }

    private var tickets: [WireValue] {
        let plan: WireValue = ["plan": ["acceptance_criteria": [["id": "C1", "text": "A"]], "steps": []], "criteria": ["A"]]
        return [
            ticket(47, "Session window redesign", ["criteria": criteria(6), "estimateMinutes": 480, "actions": [TicketJSON.action("start")]]),
            ticket(45, "Hook state hardening", ["state": "implementing", "column": "Build", "running": true, "execution": "session",
                                                "session": session("working", "Edit HookServer.swift", nil, nil)]),
            ticket(44, "Codex in the assistant", ["state": "awaiting_answers", "column": "Build", "waitingOnYou": true,
                                                  "gate": ["id": "g1", "state": "awaiting_answers", "requested": ["questions": [["id": "q", "text": "Run xcodebuild test?"]]]]]),
            ticket(48, "Board: fixed stages", ["state": "awaiting_approval", "column": "Plan", "waitingOnYou": true, "criteria": criteria(4), "estimateMinutes": 180,
                                               "gate": ["id": "g2", "state": "awaiting_approval", "requested": plan],
                                               "actions": [TicketJSON.action("approve")]]),
            ticket(43, "Usage: realpath for gone transcripts", ["state": "pr_watch", "column": "Ship", "execution": "session",
                                                               "session": session("working", nil, 28, ["state": "failing", "passed": 5, "total": 7])]),
            ticket(42, "Multi-select question cards", ["state": "evidence", "column": "Evidence", "criteria": criteria(4), "waitingOnYou": true, "evidenceSummary": ["count": 4, "seen": false]]),
            ticket(41, "A timeout for the read of the list", ["state": "escalated", "column": "Build", "waitingOnYou": true, "criteria": criteria(1)]),
            ticket(49, "Reconcile the day close", ["state": "implementing", "column": "Build", "waitingOnYou": true, "criteria": criteria(1), "execution": "session",
                                                   "session": session("approval", nil, nil, nil)]),
            ticket(40, "Claude control protocol", ["state": "pr_watch", "column": "Ship", "execution": "session",
                                                  "session": session("done", nil, 27, ["state": "passing", "passed": 7, "total": 7])]),
        ]
    }

    /// The one live permission request: the session the card for 49 holds.
    private let asking = AgentSession(id: UUID(), kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp"), title: "Reconcile", mode: "default", agentSessionId: "s1")

    private func card(_ task: BoardTask, _ board: Board) -> some View {
        BoardCardView(task: task, context: .init(task, in: board), view: board.view, session: task.number == 49 ? asking : nil, runState: nil, focused: false,
                      onToggleDone: {}, onStart: {}, onOpenSession: {}, onOpenPullRequest: {}).frame(width: 150)
    }

    private func grid(_ board: Board) -> some View {
        let byNumber = Dictionary(uniqueKeysWithValues: board.tasks.map { ($0.number, $0) })
        let states: [(String, Int)] = [("Ready to start", 47), ("Agent working", 45), ("Waiting on you", 44), ("Ready for approval", 48),
                                       ("Checks failing", 43), ("Evidence in", 42), ("Ready to merge", 40), ("Stopped", 41), ("Permission", 49)]
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 20, alignment: .topLeading), count: 3), alignment: .leading, spacing: 24) {
            ForEach(states, id: \.0) { name, n in
                VStack(alignment: .leading, spacing: 8) {
                    Text(name).font(.system(size: 12, weight: .semibold))
                    if let t = byNumber[n] { card(t, board) }
                }
            }
        }
        .padding(.horizontal, 40).padding(.vertical, 36)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    @Test func renderTheCardStates() async throws {
        let rig = MachineBoardRig(tickets: tickets)
        try await rig.live()
        let board = rig.store.board
        IslandState.shared.pendingApproval = ApprovalInfo(sessionId: "s1", tool: "Bash", command: "xcodebuild test")
        defer { IslandState.shared.pendingApproval = nil }
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"]!)
        for dark in [false, true] {
            NSAppearance.current = NSAppearance(named: dark ? .darkAqua : .aqua)
            let host = NSHostingView(rootView: grid(board).frame(width: 720, height: 760).background(SettingsTheme.page).tint(SettingsTheme.accent).environment(\.colorScheme, dark ? .dark : .light).lunaEnvironment())
            host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            host.frame = CGRect(x: 0, y: 0, width: 720, height: 760)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.setFrameOrigin(NSPoint(x: -9000, y: -9000))
            window.orderFrontRegardless()
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(450))
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            window.close()
            try rep.representation(using: .png, properties: [:])?.write(to: dir.appending(path: "card-A-states-\(dark ? "dark" : "light").png"))
        }
    }
}
