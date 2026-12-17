import Testing
import LunaDesign
import SwiftUI
import AppKit
@testable import Luna
import LunaCore
@testable import BuddyEngine

/// Renders the session inspector's three tabs to PNGs for a person to compare
/// with the session study, light and dark. Hosted in a window and cached by
/// AppKit, since its scroll views are AppKit's and `ImageRenderer` leaves them
/// out. Opt-in: `TEST_RUNNER_LUNA_SNAPSHOT_DIR=/some/dir xcodebuild test …`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"] != nil), .tags(.snapshot))
struct AgentInspectorSnapshot {
    private func session() -> AgentSession {
        let t0 = Date(timeIntervalSince1970: 0)
        var s = AgentSession(id: UUID(), kind: .claudeCode, cwd: URL(fileURLWithPath: "/w/luna-notch"), title: "Tighten the hook state")
        s.agentSessionId = "8f2c41d0-5a7e-4b1f-9c33-0e6d2a19b7c4"; s.status = .working; s.effort = "high"
        s.models = AgentKind.claudeCode.builtInModels; s.chosenModel = "opus"
        s.saver = TokenSaver.State(packs: [.caveman, .leanCode])
        s.contextUsed = 76_000; s.contextWindow = 200_000; s.costUSD = 1.42
        func tool(_ r: ToolRecord, _ seconds: Double) -> AgentMessage {
            var r = r; r.startedAt = t0; r.endedAt = t0.addingTimeInterval(seconds)
            return AgentMessage(role: .tool, text: r.label, tool: r)
        }
        var failed = ToolRecord(id: "c2", kind: .command, label: "Run · xcodebuild", detail: "xcodebuild -scheme Luna test -only-testing:HookRoutingTests",
                                output: "Testing started\nHookRoutingTests.cancelHeld failed\n** TEST FAILED **", isError: true, finished: true)
        failed.exitCode = 65
        failed.output = (1...42).map { "Test Case 'case\($0)' passed" }.joined(separator: "\n")
            + "\nTest Case 'stopWithBackgroundTasksPauses' started\nHookRoutingTests.swift:212: Expectation failed:\n  (state → .finished) == .waiting(2)\nTest Suite 'HookRoutingTests' failed\n** TEST FAILED **"
        let unified = "@@ -409,9 +409,11 @@\n" + (400...408).map { " line \($0)" }.joined(separator: "\n")
            + "\n func cancelHeld(_ id: String) {\n-    held[id]?.resume(nil)\n+    guard let h = held.removeValue(forKey: id)\n+    else { return }\n+    h.resume(nil)\n }"
        s.messages = [
            AgentMessage(role: .user, text: "Make the hook let go once the prompt is settled."),
            tool(ToolRecord(id: "e1", kind: .edit, label: "Edit · HookServer.swift", detail: "/w/luna-notch/apple/Luna/Services/HookServer.swift",
                            diff: Diff.lines(unified: unified), finished: true), 0.1),
            tool(ToolRecord(id: "e2", kind: .edit, label: "Write · ModBridge.swift", detail: "/w/luna-notch/apple/Luna/Services/ModBridge.swift",
                            diff: Diff.lines(old: "", new: "import Foundation\n\nenum ModBridge {}"), finished: true), 0.1),
            tool(ToolRecord(id: "e3", kind: .edit, label: "Edit · register.js", detail: "/w/luna-notch/plugin/luna/hooks/register.js",
                            diff: Diff.lines(old: "a\nb", new: "a\nc\nd"), finished: true), 0.1),
            tool(ToolRecord(id: "c1", kind: .command, label: "Run · claude plugin test", detail: "claude plugin test plugin/luna",
                            output: (1...14).map { "ok \($0)" }.joined(separator: "\n"), finished: true), 4.2),
            AgentMessage(role: .user, text: "Run the routing tests again."),
            tool(failed, 72),
            AgentMessage(role: .tool, text: "Run · xcodebuild",
                         tool: { var r = ToolRecord(id: "c3", kind: .command, label: "Run · xcodebuild",
                                                    detail: "xcodebuild -only-testing:LunaTests/HookRoutingTests",
                                                    output: "Test Case 'heldRequestLetsGoOnPostToolUse' passed (0.004 s)")
                                 r.startedAt = Date().addingTimeInterval(-24); return r }()),
        ]
        return s
    }

    @Test func renderEveryTab() throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"]!)
        let selection = InspectorSelection()
        selection.path = "/w/luna-notch/apple/Luna/Services/HookServer.swift"
        IslandState.shared.rateLimits = [RateLimitWindow(kind: "five_hour", percentUsed: 84, resetsAt: Date().addingTimeInterval(3600)),
                                      RateLimitWindow(kind: "seven_day", percentUsed: 31, resetsAt: nil)]
        defer { IslandState.shared.rateLimits = [] }
        let shared = session()
        ReviewTray.shared.add(ReviewComment(path: "/w/luna-notch/apple/Luna/Services/HookServer.swift", lines: 411...413,
                                            excerpt: "guard let h", kind: .fix, text: "What clears the pause if a background task never reports back?",
                                            anchor: .init(edit: "e1", indices: 10...11)), for: shared.id)
        ReviewTray.shared.add(ReviewComment(path: "/w/luna-notch/apple/Luna/Services/HookServer.swift", lines: 412...412,
                                            excerpt: "else", kind: .nit, text: "One line: guard let h = … else { return }"), for: shared.id)
        ReviewTray.shared.add(ReviewComment(path: "/w/luna-notch/plugin/luna/hooks/register.js", lines: 2...2,
                                            excerpt: "c", kind: .question, text: "Why not reuse within()?"), for: shared.id)
        defer { ReviewTray.shared.clear(shared.id) }
        let hook = shared.messages.compactMap(\.tool).first { $0.id == "e1" }!
        var shots: [(String, AnyView)] = InspectorTab.allCases.map { tab in
            ("inspector-\(tab)", AnyView(AgentInspector(session: shared, tab: tab,
                                                        pullRequest: SessionPullRequest.parse(Data(SessionPullRequestTests.json.utf8)))
                .environment(selection)))
        }
        // The comment box open on three lines, with a note already in the review.
        shots.append(("inspector-diff-commenting", AnyView(
            FileDiff(path: hook.detail, root: shared.cwd, edits: [hook], turns: [1],
                     notes: ReviewTray.shared.comments[shared.id] ?? [], onComment: { _, _ in },
                     selecting: (0, 12...14), draft: "What clears the pause if a background task never reports back?"))))
        for (name, shot) in shots {
            for (look, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                let view = shot
                    .frame(width: 460, height: 900)
                    .background(SettingsTheme.page)
                let host = NSHostingView(rootView: view.lunaEnvironment())
                host.appearance = NSAppearance(named: appearance)
                host.frame = NSRect(x: 0, y: 0, width: 460, height: 900)
                let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                window.appearance = host.appearance
                window.contentView = host
                host.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.3))
                let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: rep)
                let png = try #require(rep.representation(using: .png, properties: [:]))
                try png.write(to: dir.appendingPathComponent("\(name)-\(look).png"))
            }
        }
    }
}
