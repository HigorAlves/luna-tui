import Testing
import LunaDesign
import SwiftUI
import AppKit
@testable import Luna
import LunaCore
@testable import BuddyEngine

/// Renders the session window's pieces to PNGs for a person to compare with
/// the session study (Main.dc.html): the header band, a turn (its prompt, the
/// turn line, the rows on their rail, a failure's exit code), the changed-files
/// line and the thinking line. Hosted in a window and cached by AppKit, since
/// the header's menu and buddy are AppKit's and `ImageRenderer` leaves them out.
/// Opt-in: `TEST_RUNNER_LUNA_SNAPSHOT_DIR=/some/dir xcodebuild test …`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"] != nil), .tags(.snapshot))
struct ToolRowSnapshot {
    private var dir: URL { URL(fileURLWithPath: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"]!) }

    private func rows() -> [ToolRecord] {
        let t0 = Date(timeIntervalSince1970: 0)
        func timed(_ r: ToolRecord, _ seconds: Double) -> ToolRecord {
            var r = r; r.startedAt = t0; r.endedAt = t0.addingTimeInterval(seconds); return r
        }
        var failed = ToolRecord(id: "5", kind: .command, label: "Run · xcodebuild … -only-testing:HookRoutingTests",
                                detail: "xcodebuild …", output: "Exit code 65", isError: true, finished: true)
        failed.exitCode = 65
        return [
            timed(ToolRecord(id: "1", kind: .read, label: "Read · HookServer.swift", detail: "/a/HookServer.swift", finished: true), 0.2),
            timed(ToolRecord(id: "2", kind: .edit, label: "Edit · HookServer.swift", detail: "/a/HookServer.swift",
                             diff: Diff.lines(old: "a\nb\nc", new: "a\nB\nc\nd\ne"), finished: true), 0.1),
            timed(ToolRecord(id: "3", kind: .command, label: "Run · claude plugin test plugin/luna", detail: "claude plugin test plugin/luna",
                             output: (1...14).map { "line \($0)" }.joined(separator: "\n"), finished: true), 4.2),
            timed(failed, 72),
            ToolRecord(id: "6", kind: .command, label: "Run · swift build", detail: "swift build"),
        ]
    }

    private func session() -> AgentSession {
        var s = AgentSession(id: UUID(), kind: .claudeCode, cwd: URL(fileURLWithPath: "/w/luna-notch"), title: "Tighten the hook state")
        s.status = .working
        s.contextUsed = 380_000; s.contextWindow = 1_000_000
        s.linkedPullRequest = URL(string: "https://github.com/o/luna-notch/pull/29")
        return s
    }

    @Test func renderTheHeaderAndATurn() throws {
        let tools = rows()
        let files = [ChangedFiles.File(path: "/a/HookServer.swift", added: 32, removed: 8),
                     ChangedFiles.File(path: "/a/ModBridge.swift", added: 6, removed: 1),
                     ChangedFiles.File(path: "/b/register.js", added: 7, removed: 3)]
        var limited = session()
        limited.limited = true
        limited.limitedUntil = Date(timeIntervalSince1970: 15 * 3600)
        limited.status = .approval
        limited.contextUsed = 860_000
        for (look, name) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            try render(VStack(spacing: 0) {
                SessionHeader(session: session(), branch: "fix/hook-state", ticket: ("LUNA-42", "Tighten the hook state"),
                              inspector: .constant(true))
                SessionHeader(session: limited, branch: nil, ticket: nil, inspector: .constant(false))
            }, width: 900, height: 112, name: "header-\(look)", appearance: name)

            try render(VStack(alignment: .leading, spacing: 16) {
                PromptBubble(text: "When I answer in the terminal the notch keeps asking. Make the hook let go once the prompt is settled.")
                    .frame(maxWidth: .infinity, alignment: .trailing)
                TurnGroup(parts: TurnLine.parts(tools: tools, summary: TurnSummary(durationMs: 72_000)), open: true) {
                    ToolRail(tools: tools)
                }
                ChangedFilesLine(files: files) {}
                PromptBubble(text: "Fix the failing routing test.").frame(maxWidth: .infinity, alignment: .trailing)
                HStack(spacing: 8) {
                    WindowTypingDots(color: Color(hex: BotState.working.hex))
                    Text("Claude is thinking · 4 s").font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 28).padding(.vertical, 20),
            width: 696, height: 560, name: "thread-\(look)", appearance: name)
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
