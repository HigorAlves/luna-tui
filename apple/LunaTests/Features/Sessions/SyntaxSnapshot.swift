import AppKit
import LunaDesign
import SwiftUI
import Testing
@testable import Luna
import LunaCore

/// Renders code in diffs, light and dark: one sheet of eight languages on green and red rows, the session inspector's file diff and a
/// ticket's Changes lines. Opt-in: `TEST_RUNNER_LUNA_SNAPSHOT_DIR=/some/dir xcodebuild test -only-testing:LunaTests/SyntaxSnapshot`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"] != nil), .tags(.snapshot))
struct SyntaxSnapshot {
    private func lines(_ rows: [(DiffLine.Mark, String)]) -> [DiffLine] { rows.map { DiffLine(mark: $0.0, text: $0.1) } }

    private let samples: [(String, [DiffLine])] = {
        func l(_ rows: [(DiffLine.Mark, String)]) -> [DiffLine] { rows.map { DiffLine(mark: $0.0, text: $0.1) } }
        return [
            ("Sources/Hook/HookServer.swift", l([(.same, "    /// Answers a held request."), (.removed, "    func decide(_ answer: Decision, for id: UUID) async throws -> Bool {"), (.added, "    @MainActor func decide(_ answer: Decision, for id: UUID) throws -> Bool {"), (.same, "        guard let held = requests[id], answer != .none else { return false }"), (.added, "        let count = 3 // retries\n".trimmingCharacters(in: .newlines))])),
            ("src/api/orders.ts", l([(.removed, "export async function list(req: Request): Promise<Order[]> {"), (.added, "export const list = async (req: Request): Promise<Order[]> => {"), (.same, "  const rows = await db.query(`select * from orders where id = ${id}`)"), (.added, "  return rows.map((r) => ({ ...r, total: r.cents / 100 }))")])),
            ("tools/sync.py", l([(.same, "def sync(items, *, dry_run=False):"), (.removed, "    for i in items: print(\"syncing\", i.id)"), (.added, "    # skip what is already there\n".trimmingCharacters(in: .newlines)), (.added, "    if not dry_run and 0x1F < len(items): raise ValueError(f\"too many: {len(items)}\")")])),
            ("package.json", l([(.same, "  \"scripts\": {"), (.removed, "    \"test\": \"vitest\","), (.added, "    \"test\": \"vitest run --coverage\","), (.added, "    \"retries\": 3, \"ci\": true")])),
            (".github/workflows/ci.yml", l([(.same, "on: [push]"), (.removed, "  runs-on: ubuntu-20.04"), (.added, "  runs-on: ubuntu-latest # newer image"), (.added, "- name: Test\n".trimmingCharacters(in: .newlines))])),
            ("docs/README.md", l([(.removed, "## Setup"), (.added, "## Setup and `make run`"), (.added, "- see [the guide](docs/guide.md) for more")])),
            ("scripts/release.sh", l([(.same, "set -euo pipefail"), (.removed, "if [ -z \"$TAG\" ]; then echo \"no tag\"; exit 1; fi"), (.added, "for f in dist/*.zip; do echo \"uploading ${f}\"; done # all builds")])),
            ("web/theme.css", l([(.same, ".card:hover {"), (.removed, "  color: #333; padding: 4px 8px;"), (.added, "  color: var(--ink); padding: 8px 12px; /* roomier */"), (.same, "@media (min-width: 900px) { .card { margin: 0 auto } }")])),
        ]
    }()

    private func sheet() -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(samples.enumerated()), id: \.offset) { _, s in
                VStack(alignment: .leading, spacing: 3) {
                    Text(s.0).font(.system(size: 11, weight: .semibold, design: .monospaced)).foregroundStyle(.secondary)
                    DiffView(lines: s.1, path: s.0)
                }
            }
        }
        .padding(20)
    }

    private func write(_ name: String, width: CGFloat, height: CGFloat, _ view: some View) async throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"]!)
        for dark in [false, true] {
            NSAppearance.current = NSAppearance(named: dark ? .darkAqua : .aqua)
            let host = NSHostingView(rootView: view.frame(width: width, height: height).background(SettingsTheme.page).tint(SettingsTheme.accent).environment(\.colorScheme, dark ? .dark : .light).lunaEnvironment())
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

    @Test func renderTheSheetTheInspectorAndTheChanges() async throws {
        try await write("diff-syntax-sheet", width: 760, height: 900, sheet())
        let edit = ToolRecord(id: "e1", kind: .edit, label: "Edit · HookServer.swift", detail: "Sources/Hook/HookServer.swift", diff: samples[0].1)
        try await write("diff-syntax-inspector", width: 640, height: 260, FileDiff(path: "Sources/Hook/HookServer.swift", root: URL(fileURLWithPath: "/tmp"), edits: [edit]))
        try await write("diff-syntax-changes", width: 760, height: 280, TicketBlock(title: "Changes") { DiffView(lines: samples[1].1 + samples[3].1, path: "src/api/orders.ts") }.padding(20))
    }
}
