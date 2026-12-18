import Testing
import LunaDesign
import SwiftUI
import AppKit
@testable import Luna
import LunaCore
@testable import BuddyEngine

/// The island's components on its black, to compare by eye with
/// docs/design/island/island-redesign.html#components. Opt-in:
/// `TEST_RUNNER_LUNA_SNAPSHOT_DIR=/some/dir xcodebuild … test -only-testing:LunaTests/NotchComponentsSnapshot`.
/// Rendered under the light appearance too: the window's chip and list must
/// read on black whatever the Mac's.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"] != nil), .tags(.snapshot))
struct NotchComponentsSnapshot {

    private func write(_ view: some View, _ name: String, dark: Bool) throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"]!)
        NSAppearance.current = NSAppearance(named: dark ? .darkAqua : .aqua)
        let renderer = ImageRenderer(content: view.environment(\.colorScheme, dark ? .dark : .light).lunaEnvironment())
        renderer.scale = 2
        let image = try #require(renderer.nsImage)
        let png = try #require(image.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0) }?
            .representation(using: .png, properties: [:]))
        try png.write(to: dir.appendingPathComponent("\(name).png"))
    }

    private func section(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title.uppercased()).font(.system(size: 10, weight: .bold)).foregroundStyle(NotchInk.theme)
            content()
        }
        .padding(16)
        .frame(width: 380, alignment: .leading)
        .background(Color.black, in: .rect(cornerRadius: 16))
    }

    @Test func render() throws {
        let accent = NotchInk.theme
        let cal = Calendar.current, day = cal.startOfDay(for: Date())
        func at(_ h: Double) -> Date { day.addingTimeInterval(h * 3600) }
        let sheet = VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 14) {
                section("Header tabs") {
                    HStack(spacing: 4) {
                        NotchTab(symbol: "tray.fill", label: "Inbox", isOn: true, accent: accent, count: 4) {}
                        NotchTab(symbol: "clock.fill", label: "Today", isOn: false, accent: accent) {}
                        NotchTab(symbol: "sparkles", label: "Sessions", isOn: false, accent: accent, dot: .working) {}
                        NotchTab(symbol: "tray.fill", label: "Inbox", isOn: false, accent: accent, dot: .waiting) {}
                        NotchTab(symbol: "clock.fill", label: "Today", isOn: false, accent: accent, dot: .meeting) {}
                        NeedsYouCount(text: "3 need you") {}
                    }
                }
                section("Buttons") {
                    HStack(spacing: 8) {
                        NotchButton("Approve", kind: .primary, key: "↩") {}
                        NotchButton("Deny") {}
                        NotchButton("Merge…", opensWindow: true) {}
                        NotchButton("Stop", kind: .destructive) {}
                    }
                }
            }
            HStack(alignment: .top, spacing: 14) {
                section("ComposerChip") {
                    HStack(spacing: 4) {
                        ComposerChip(open: false, action: {}) { Text("Opus 5.5") }
                        ComposerChip(open: true, action: {}) { Text("High") }
                        ComposerChip(open: false, action: {}) { Text("Standard") }
                    }
                    .onNotchBlack()
                }
                section("Status and clocks") {
                    HStack(spacing: 6) {
                        NotchStatusPill(status: .working)
                        NotchStatusPill(status: .needsYou)
                        NotchStatusPill(status: .done)
                    }
                    HStack(spacing: 6) {
                        NotchClockPill(elapsed: 18 * 60, limit: 3600)
                        NotchClockPill(elapsed: 52 * 60, limit: 3600)
                        NotchClockPill(elapsed: 130 * 60, limit: 3600)
                    }
                }
            }
            HStack(alignment: .top, spacing: 14) {
                section("Priority and tags") {
                    HStack(spacing: 14) {
                        ForEach(BoardPriority.allCases, id: \.self) { NotchPriority(priority: $0) }
                        NotchTag("Build")
                        NotchPriorityBadge(priority: .p0)
                        NotchPriorityBadge(priority: .p2)
                    }
                }
                section("Summary line and queue") {
                    NotchSummaryLine(headline: "2 running", detail: "phase 3 of 5", destination: "Sessions") {}
                    HStack(spacing: 10) {
                        NotchQueuePager(index: 0, count: 4)
                        NotchStoriesBar(segments: [.init(hex: BotState.approval.hex), .init(hex: BotState.question.hex),
                                                   .init(hex: BotState.thinking.hex), .init()], current: 0)
                        NotchStoriesBar(segments: [.init(hex: BotState.approval.hex, answered: true), .init(hex: BotState.question.hex),
                                                   .init(hex: BotState.thinking.hex), .init()], current: 1)
                    }
                }
            }
            HStack(alignment: .top, spacing: 14) {
                section("PopoverList, dark") {
                    NotchPopoverSurface {
                        PopoverList(title: "Effort", titleDetail: "Opus 5.5",
                                    rows: [PopoverListRow(id: "high", title: "High", bars: 2.0 / 3, key: 2),
                                           PopoverListRow(id: "xhigh", title: "Extra high", bars: 1, key: 3),
                                           PopoverListRow(id: "max", title: "Max", detail: "not on this model", disabled: true)],
                                    chosen: "high", width: 300) { _ in }
                    }
                }
                section("Mini timeline") {
                    NotchMiniTimeline(blocks: [
                        .init(id: "standup", kind: .event(hex: "#3B82F6"), start: at(9.5), end: at(10)),
                        .init(id: "build", kind: .task, start: at(10), end: at(11.5)),
                        .init(id: "focus", kind: .focus, start: at(11.5), end: at(12)),
                        .init(id: "plan", kind: .suggestion, start: at(13), end: at(14)),
                    ], from: at(9), to: at(18), now: at(10.75))
                    .frame(width: 340)
                }
            }
        }
        .padding(24)
        .background(Color(hex: "#F7F6FB"))
        for dark in [true, false] { try write(sheet, "notch-components-\(dark ? "dark" : "light")", dark: dark) }
    }
}
