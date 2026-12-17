import Testing
import LunaDesign
import SwiftUI
import AppKit
@testable import Luna
import LunaCore

/// Renders the engine menu as `HarnessApple.dc.html` panel 1 draws it, light
/// and dark: Claude Code picked, Claude Code · API not set up ("Add a key…"),
/// Codex, Codex · API with "$12 of $40", Apple Intelligence with "Lighter
/// model"; and the chip beside a ticket's Start, inheriting its default.
/// Every fact is handed in. Opt-in: `TEST_RUNNER_LUNA_SNAPSHOT_DIR=/some/dir
/// xcodebuild … test -only-testing:LunaTests/EngineMenuSnapshot`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"] != nil), .tags(.snapshot))
struct EngineMenuSnapshot {
    private var choices: HarnessChoices {
        var spend = HarnessSpend()
        spend.add(12, for: .codex, at: Date())
        return HarnessChoices(settings: HarnessSettings(),
                              facts: HarnessFacts(signIn: [.claude: .signedIn(plan: "Claude Max"), .codex: .signedIn(plan: "ChatGPT")],
                                                  keys: [.codex], apple: .available, runsCLIs: true),
                              spend: spend)
    }

    private func write(_ view: some View, _ name: String, dark: Bool) throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"]!)
        let hosting = NSHostingView(rootView: view.padding(22).background(SettingsTheme.page).tint(SettingsTheme.accent).lunaEnvironment())
        hosting.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        hosting.frame = CGRect(origin: .zero, size: hosting.fittingSize)
        hosting.layoutSubtreeIfNeeded()
        let rep = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        try #require(rep.representation(using: .png, properties: [:])).write(to: dir.appendingPathComponent("\(name).png"))
    }

    @Test func renderTheStudysMenuLightAndDark() throws {
        for dark in [false, true] {
            let menu = HarnessEngineList(items: choices.menu(), chosen: .claudeCode) { _ in }
                .background(SettingsTheme.card, in: .rect(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(SettingsTheme.cardStroke))
            try write(menu, "engine-menu-\(dark ? "dark" : "light")", dark: dark)
        }
    }

    @Test func renderTheTicketsChipAndTheComposersRows() throws {
        for dark in [false, true] {
            let chips = VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    HarnessEngineMenu(label: "Runs on", selection: nil, items: choices.menu(), allowsNone: true, noneLabel: "Default",
                                      noneDetail: "", inherited: .claudeCode, onPick: { _ in })
                    HarnessEngineMenu(label: "Runs on", selection: .codexAPI, items: choices.menu(), onPick: { _ in })
                    RunEngineLabel(choice: .claudeCodeAPI).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                HarnessEngineList(items: EngineMenus.composerItems(choices.menu()), chosen: .codexAPI) { _ in }
                    .background(SettingsTheme.card, in: .rect(cornerRadius: 10))
            }
            try write(chips, "engine-chips-\(dark ? "dark" : "light")", dark: dark)
        }
    }
}
