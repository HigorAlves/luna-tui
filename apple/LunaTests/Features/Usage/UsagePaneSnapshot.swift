import Testing
import LunaDesign
import SwiftUI
import AppKit
@testable import Luna
import LunaCore
@testable import BuddyEngine

/// Renders the Usage pane to PNGs for a person to look at — charts are only
/// right once seen. Opt-in: `TEST_RUNNER_LUNA_SNAPSHOT_DIR=/some/dir xcodebuild test …`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"] != nil), .tags(.snapshot))
struct UsagePaneSnapshot {

    private func sampleDays() -> [UsageDay] {
        let calendar = Calendar.current
        let projects = ["luna", "orc", "website", "infra", "notes"]
        return (0..<34).compactMap { back -> UsageDay? in
            guard let date = calendar.date(byAdding: .day, value: -back, to: Date()) else { return nil }
            let weekday = calendar.component(.weekday, from: date)
            let weekend = weekday == 1 || weekday == 7
            let scale = weekend ? 0.25 : 1.0 + Double((back * 7) % 5) / 4
            var hours = Array(repeating: 0, count: 24)
            for h in 9...18 { hours[h] = Int(Double(10 + (h * 13 + back * 3) % 25) * scale) }
            hours[22] = Int(12 * scale)
            var cost: [String: Double] = [:]
            for (i, p) in projects.enumerated() { cost[p] = scale * Double(5 - i) * 1.7 }
            let counts = TokenCounts(input: Int(40_000 * scale), output: Int(90_000 * scale),
                                     cacheWrite5m: Int(400_000 * scale), cacheWrite1h: Int(100_000 * scale),
                                     cacheRead: Int(6_000_000 * scale))
            let haiku = TokenCounts(input: Int(5_000 * scale), output: Int(9_000 * scale), cacheRead: Int(200_000 * scale))
            let codex = TokenCounts(input: Int(30_000 * scale), output: Int(20_000 * scale), cacheRead: Int(900_000 * scale))
            return UsageDay(date: UsageTracker.dayString(from: date),
                            byModel: ["claude-opus-5-5": counts, "claude-haiku-4-5": haiku, "gpt-6-luna": codex],
                            costByProject: cost, responsesByHour: hours)
        }.reversed()
    }

    @Test func renderLightAndDark() throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"]!)
        IslandState.shared.usageDays = sampleDays()
        IslandState.shared.usageLoaded = true
        IslandState.shared.rateLimits = [
            RateLimitWindow(kind: "five_hour", percentUsed: 34, resetsAt: Date().addingTimeInterval(2 * 3600)),
            RateLimitWindow(kind: "seven_day", percentUsed: 81, resetsAt: Date().addingTimeInterval(3 * 86400)),
        ]
        for range in UsageInsights.Range.allCases {
            UserDefaults.standard.set(range.rawValue, forKey: "usageRange")
            for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                NSAppearance.current = NSAppearance(named: appearance)
                let view = UsagePane()
                    .padding(28)
                    .frame(width: 556)
                    .background(SettingsTheme.page)
                    .environment(\.colorScheme, name == "dark" ? .dark : .light)
                let renderer = ImageRenderer(content: view.lunaEnvironment())
                renderer.scale = 2
                let image = try #require(renderer.nsImage)
                let tiff = try #require(image.tiffRepresentation)
                let png = try #require(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
                try png.write(to: dir.appendingPathComponent("usage-\(range.rawValue)-\(name).png"))
            }
        }
    }
}
