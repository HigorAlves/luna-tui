import AppKit
import LunaDesign
import LunaMachine
import SwiftUI
import Testing
@testable import Luna
import LunaCore
@testable import BuddyEngine

/// Renders the task's full page (each lane of the demo database, the Timeline tab, each extra tab) and its inspector to PNGs, light and
/// dark, from the machine's real answers over the demo database (`Packages/LunaMachine/Tests/LunaMachineTests/Fixtures/task-view`).
/// Opt-in: `TEST_RUNNER_LUNA_SNAPSHOT_DIR=/some/dir xcodebuild test -only-testing:LunaTests/TaskSnapshot`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"] != nil), .tags(.snapshot))
struct TaskSnapshot {
    private static let fixtures = LunaSources.appRoot
        .appending(path: "Packages/LunaMachine/Tests/LunaMachineTests/Fixtures/task-view")

    private func data(_ name: String) throws -> Data { try Data(contentsOf: Self.fixtures.appending(path: "\(name).json")) }
    private func list() throws -> [WireValue] { try JSONDecoder().decode([WireValue].self, from: data("tasks")) }
    private func detail(_ key: String) throws -> TicketDetail { try JSONDecoder().decode(TicketDetail.self, from: data("detail-\(key)")) }
    private func timeline(_ key: String, stages: Bool = false) throws -> TaskTimeline { try JSONDecoder().decode(TaskTimeline.self, from: data("timeline-\(stages ? "stages-" : "")\(key)")) }

    private func write(_ name: String, width: CGFloat, height: CGFloat, folder: String? = nil, _ view: @MainActor () async throws -> some View) async throws {
        let base = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"]!)
        let dir = folder.map { base.deletingLastPathComponent().appending(path: $0) } ?? base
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
            try await Task.sleep(for: .milliseconds(450))
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            window.close()
            try rep.representation(using: .png, properties: [:])?.write(to: dir.appending(path: "\(name)-\(dark ? "dark" : "light").png"))
        }
    }

    /// The demo's tickets on a board, and a page for one of them in a tab.
    /// The demo's list with an open suggestion of triage's on one ticket: hours and the planner's one label.
    private func tasks(suggesting key: String?) throws -> Data {
        let raw = try data("tasks")
        guard let key, var rows = try JSONSerialization.jsonObject(with: raw) as? [[String: Any]], let i = rows.firstIndex(where: { $0["identifier"] as? String == key }) else { return raw }
        var record = rows[i]["record"] as? [String: Any] ?? ["kind": "feature", "size": "M", "version": 1]
        record["suggestion"] = ["estimateMinutes": 240, "labels": [TicketJSON.label], "at": "2026-12-02T10:00:00.000Z", "model": "claude-opus", "version": 1]
        rows[i]["record"] = record
        rows[i]["estimateMinutes"] = NSNull()
        return try JSONSerialization.data(withJSONObject: rows)
    }

    private func page(_ key: String, _ section: TicketSection? = nil, compact: Bool = false, mode: TaskTimelineMode? = nil, pr: TaskPrRead? = nil, diff: TicketDiff? = nil, suggesting: Bool = false) async throws -> some View {
        let shown = try tasks(suggesting: suggesting ? key : nil)
        let all = try JSONDecoder().decode([WireValue].self, from: shown)
        let rig = MachineBoardRig(tickets: all)
        try await rig.live()
        let listed = try JSONDecoder().decode([MachineTicket].self, from: shown)
        let ticket = try #require(listed.first { $0.identifier == key || (key == "NOID" && $0.identifier == nil) })
        let id = try #require(UUID(uuidString: ticket.id))
        for comment in try JSONDecoder().decode(MachineList<TicketComment>.self, from: data("comments-\(key)")).items { rig.domain.keep(comment) }
        for subtask in try JSONDecoder().decode(MachineList<TicketSubtask>.self, from: data("subtasks-\(key)")).items { rig.domain.keep(subtask) }
        let store = rig.store
        let packs: [TicketPack] = try ([["id": "triage", "kind": "agent", "engines": ["default": "claude:opus", "allowed": ["claude:opus", "claude:haiku", "codex:sol"]], "states": ["triage"]],
                                        ["id": "test_design", "engines": ["default": "claude:sonnet", "allowed": ["claude:sonnet", "claude:opus"]], "states": ["test_design"]],
                                        ["id": "implementing", "engines": ["default": "claude:sonnet", "allowed": ["claude:sonnet", "claude:opus"]], "states": ["implementing"]]] as WireValue).decoded()
        let workspace = TicketWorkspace(id: id, source: rig.domain, verbs: TicketVerbs(source: rig.domain, store: { store }), detail: try detail(key), diff: diff, packs: packs, drawsJourney: !compact,
                                        stages: try timeline(key), everything: try timeline(key), pr: pr)
        if compact { workspace.timelineMode = mode ?? .stages } else if let mode { workspace.timelineMode = mode }
        if let section { workspace.pick(section) }
        let order = listed.compactMap { UUID(uuidString: $0.id) }
        return TicketPage(workspace: workspace, task: try #require(store.task(id)), order: order, onOpenSession: { _ in }, onBack: {}, onOpen: { _ in }, compact: compact, onOpenPage: compact ? {} : nil).environment(store)
            .keyRoot(KeyRouter())
    }

    /// Each lane of the demo data on its page, opening where the ticket asks.
    @Test func renderEachLane() async throws {
        for (key, lane) in [("ATL-1", "intake"), ("REL-1", "triage"), ("LED-1", "plan"), ("ATL-3", "build"), ("REL-3", "verify"), ("ATL-4", "evidence"), ("LED-3", "ship"), ("ATL-5", "done"), ("LED-4", "cancelled"), ("REL-2", "session")] {
            try await write("task-page-\(lane)-\(key)", width: 1200, height: 1000) { try await page(key) }
        }
    }

    /// The Timeline tab, Everything and Stages only.
    @Test func renderTheTimeline() async throws {
        for key in ["REL-3", "ATL-3", "LED-1", "ATL-5"] {
            try await write("task-timeline-\(key)", width: 1200, height: 1100) { try await page(key, .timeline) }
        }
        try await write("task-timeline-stages-REL-3", width: 1200, height: 900) { try await page("REL-3", .timeline, mode: .stages) }
    }

    /// Who did it, as the history draws it: Activity, the Timeline (page and inspector) and the comments, and every mark at every size.
    @Test func renderTheActorMarks() async throws {
        for key in ["REL-3", "LED-1"] {
            try await write("actors-activity-\(key)", width: 1200, height: 1000) { try await page(key, .activity) }
            try await write("actors-timeline-\(key)", width: 1200, height: 1100) { try await page(key, .timeline, mode: .everything) }
            try await write("actors-timeline-stages-\(key)", width: 1200, height: 900) { try await page(key, .timeline, mode: .stages) }
            try await write("actors-inspector-activity-\(key)", width: 480, height: 900) { try await page(key, .activity, compact: true) }
            try await write("actors-inspector-timeline-\(key)", width: 480, height: 1100) { try await page(key, .timeline, compact: true, mode: .everything) }
        }
        try await write("actors-comments-REL-2", width: 1200, height: 1000) { try await page("REL-2", .detail) }
        let actors: [TaskTimeline.Actor] = [.init(kind: .agent, name: "Claude Code", engine: "claude:opus"), .init(kind: .agent, name: "Codex", engine: "codex:sol"),
                                            .init(kind: .agent, name: "Apple Intelligence"), .init(kind: .agent, name: "OpenCode"), .init(kind: .system, name: "Luna"),
                                            .init(kind: .system, name: "GitHub"), .init(kind: .system, name: "Jira"), .init(kind: .system, name: "Slack"),
                                            .init(kind: .person, name: "you"), .init(kind: .agent, name: "A session")]
        try await write("actors-marks", width: 420, height: 130) {
            VStack(alignment: .leading, spacing: 10) {
                ForEach([14.0, 16, 18, 20], id: \.self) { size in
                    HStack(spacing: 12) { ForEach(Array(actors.enumerated()), id: \.offset) { TaskAvatar(actor: $0.element, size: size) } }
                }
            }
            .padding(12)
        }
    }

    /// Triage's suggestion on a ticket, in the inspector's Details and on the page.
    @Test func renderTheSuggestion() async throws {
        try await write("suggestion-inspector-ATL-1", width: 480, height: 900) { try await page("ATL-1", compact: true, suggesting: true) }
        try await write("suggestion-page-ATL-1", width: 1200, height: 1000) { try await page("ATL-1", suggesting: true) }
        try await write("suggestion-wide-ATL-1", width: 1800, height: 1000, folder: "ui") { try await page("ATL-1", suggesting: true) }
    }

    /// Each tab the machine has data for beyond the design's five, once.
    @Test func renderTheExtraTabs() async throws {
        let live = try JSONDecoder().decode(TaskPrRead.self, from: Data("""
        {"pr":{"repo":"acme/ledger","number":214,"url":"https://github.com/acme/ledger/pull/214","state":"open","draft":false,"headRef":"luna/led-charge-idempotency","baseRef":"main",
        "checks":{"state":"failing","passed":11,"total":12,"failed":["unit (macos)"]},"reviewDecision":"review_required","mergeable":"mergeable","unresolvedThreads":2,"autoMerge":false,"fixRounds":1},
        "at":"2026-12-02T17:20:00.000Z","problems":[{"code":"pr_stale","message":"The checks were read 4 minutes ago: GitHub didn't answer in time."}]}
        """.utf8))
        for (key, section, name) in [("LED-1", TicketSection.review, "review"), ("ATL-3", .plan, "plan"), ("REL-3", .tests, "tests"), ("ATL-3", .engines, "engines"), ("ATL-4", .evidence, "evidence"),
                                     ("REL-1", .question, "question"), ("ATL-3", .stopped, "stopped"), ("LED-3", .result, "result"), ("ATL-3", .runs, "runs"), ("ATL-1", .detail, "detail")] {
            try await write("task-tab-\(name)-\(key)", width: 1200, height: 1000) { try await page(key, section) }
        }
        try await write("task-tab-pr-LED-3", width: 1200, height: 1000) { try await page("LED-3", .pr, pr: live) }
        try await write("task-tab-pr-LED-3-unread", width: 1200, height: 800) { try await page("LED-3", .pr) }
    }

    /// The inspector beside the board: Details and Timeline, for three tickets.
    @Test func renderTheInspector() async throws {
        for key in ["ATL-3", "LED-1", "REL-3", "ATL-1"] {
            try await write("task-inspector-details-\(key)", width: 480, height: 900) { try await page(key, compact: true) }
            try await write("task-inspector-timeline-\(key)", width: 480, height: 900) { try await page(key, .timeline, compact: true) }
        }
        try await write("task-inspector-timeline-everything-REL-3", width: 480, height: 1100) { try await page("REL-3", .timeline, compact: true, mode: .everything) }
    }

    /// The wide page: three zones from 1500 pt, the five views at 1800.
    @Test func renderTheWidePage() async throws {
        for width in [1440.0, 1800, 2400] {
            for (key, lane) in [("ATL-4", "evidence"), ("REL-3", "verify"), ("LED-1", "plan"), ("ATL-5", "done")] {
                try await write("wide-\(Int(width))-\(lane)-\(key)", width: width, height: 1300, folder: "task-wide") { try await page(key) }
            }
        }
        let diff: TicketDiff? = try? ([ "base": "a1b2c3d4e5", "head": "f6a7b8c9d0", "files": [["path": "src/theme/tokens.ts", "status": "M", "added": 148, "removed": 12], ["path": "src/theme/dark.css", "status": "A", "added": 120, "removed": 0],
                                                  ["path": "src/checkout/PaymentForm.tsx", "status": "M", "added": 44, "removed": 27]], "truncated": false] as WireValue).decoded()
        for (key, section, name) in [("ATL-3", TicketSection.plan, "plan"), ("REL-3", .tests, "tests"), ("ATL-3", .engines, "engines"), ("ATL-4", .evidence, "evidence"), ("ATL-5", .result, "result")] {
            try await write("wide-1800-view-\(name)-\(key)", width: 1800, height: 1400, folder: "task-wide") { try await page(key, section, diff: name == "result" ? diff : nil) }
        }
    }

    /// The New task sheet with the title's tokens read as chips and a template to fill it from.
    @Test func renderNewTask() async throws {
        let rig = MachineBoardRig(tickets: try list())
        try await rig.live()
        var board = rig.store.board
        board.templates = [BoardTemplate(title: "Bug report", estimateMinutes: 60, priority: .high)]
        board.settings.templates = true
        board.labels.append(BoardLabel(name: "hooks", hue: 1, excludedFromCapacity: false))
        var draft = NewTaskDraft(title: "Notch keeps asking after a terminal answer #hooks !1 =3h")
        draft.brief = "When the user answers a permission prompt in the terminal, the notch card stays until clicked."
        let b = board
        try await write("task-new-task", width: 680, height: 760) { NewTaskSheet(board: b, draft: draft, onCreate: { _, _ in }) }
    }

    /// Both right-side panels at the window's shortest (680) and two taller heights.
    @Test func renderShortWindows() async throws {
        for height in [680.0, 800, 1000] {
            try await write("task-short-\(Int(height))-page-ATL-3", width: 1200, height: height - 56) { try await page("ATL-3") }
            try await write("task-short-\(Int(height))-wide-ATL-3", width: 1800, height: height - 56) { try await page("ATL-3") }
            try await write("task-short-\(Int(height))-inspector-ATL-3", width: 480, height: height - 56) { try await page("ATL-3", compact: true) }
        }
    }
}
