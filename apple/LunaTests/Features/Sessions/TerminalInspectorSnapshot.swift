import Testing
import LunaDesign
import SwiftUI
import AppKit
@testable import Luna
import LunaCore
@testable import BuddyEngine

/// Renders a terminal session's inspector, each tab, light and dark, hosted in
/// a window like AgentInspectorSnapshot. Opt-in: `TEST_RUNNER_LUNA_SNAPSHOT_DIR=…`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"] != nil), .tags(.snapshot))
struct TerminalInspectorSnapshot {
    @Test func renderEveryTab() throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"]!)
        var task = AgentTask(id: "claude_8f2c41d0-5a7e", name: "itafest", color: "#000", state: .working,
                             steps: ["Read · README.md", "Edit · README.md", "Run · git status", "Run · gh pr create --fill", "Write · notes.md"],
                             source: .claudeCode, context: ContextUsage(tokens: 76_000, window: 200_000, percent: 38),
                             permissionMode: "acceptEdits")
        task.terminalBundleId = "com.mitchellh.ghostty"; task.model = "Opus"; task.costUSD = 0.42
        task.sessionCwd = NSHomeDirectory() + "/Developer/projects/itafest"
        IslandState.shared.rateLimits = [RateLimitWindow(kind: "five_hour", percentUsed: 84, resetsAt: Date().addingTimeInterval(3600))]
        defer { IslandState.shared.rateLimits = [] }
        for (tab, name) in [(InspectorTab.session, "session"), (.changes, "changes"), (.shell, "shell")] {
            for (look, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                let host = NSHostingView(rootView: TerminalInspectorPreview(task: task, tab: tab)
                    .frame(width: 400, height: 640).background(SettingsTheme.page).lunaEnvironment())
                host.appearance = NSAppearance(named: appearance)
                host.frame = NSRect(x: 0, y: 0, width: 400, height: 640)
                let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                window.appearance = host.appearance
                window.contentView = host
                host.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.3))
                let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: rep)
                try #require(rep.representation(using: .png, properties: [:])).write(to: dir.appendingPathComponent("terminal-\(name)-\(look).png"))
            }
        }
    }
}

/// The inspector opened on a given tab, for the snapshot.
private struct TerminalInspectorPreview: View {
    let task: AgentTask
    let tab: InspectorTab
    var body: some View { TerminalInspector(task: task, initialTab: tab) }
}
