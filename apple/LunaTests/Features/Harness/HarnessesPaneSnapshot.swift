import Testing
import LunaDesign
import LunaCore
import SwiftUI
import AppKit
@testable import Luna

/// Renders Settings → Sessions → Start on this Mac to PNGs, to compare with
/// `HarnessSettings.dc.html` (the study's state, light and dark), with Apple
/// Intelligence as the default (`HarnessApple.dc.html` panel 2), as the App
/// Store build sees it, and the Add key sheet (`HarnessKeySheet.dc.html`).
/// Every fact is handed in: a memory Keychain, no defaults, no CLI asked, no
/// network. Opt-in: `TEST_RUNNER_LUNA_SNAPSHOT_DIR=/some/dir xcodebuild … test
/// -only-testing:LunaTests/HarnessesPaneSnapshot`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"] != nil), .tags(.snapshot))
struct HarnessesPaneSnapshot {
    private let studyFacts = HarnessFacts(signIn: [.claude: .signedIn(plan: "Claude Max"), .codex: .signedIn(plan: "ChatGPT")],
                                          keys: [.codex], apple: .available, runsCLIs: true)

    private func setup(_ change: (inout HarnessSettings) -> Void = { _ in }) -> HarnessSetup {
        let s = HarnessSetup(defaults: nil, keychain: KeychainStore(memory: [AssistantProvider.codex.keyItem: "sk-proj-000000000000004f2a"]))
        s.edit {
            $0.fallback = .codex
            $0.recipeEngines = [HarnessRecipe.codexId: .codexAPI, "user.tidy": .apple]
            change(&$0)
        }
        s.addSpend(12, for: .codex)
        return s
    }

    private var rows: [HarnessesPane.RecipeRow] {
        var orc = HarnessRecipe(id: "plugin.orc", name: "orc flow", agent: .claudeCode, needsPlugin: "orc", start: "{{task.brief}}", source: .plugin("orc"))
        orc.phases = ["Plan", "Start", "Implement", "QA", "Evidence", "Ship", "Address", "Watch", "Cleanup"]
        let tidy = HarnessRecipe(id: "user.tidy", name: "Tidy and label", agent: .claudeCode, start: "{{task.title}}", source: .user)
        return HarnessesPane.rows(recipes: HarnessRecipe.builtIns + [orc, tidy],
                                  refused: [HarnessCatalog.Refused(plugin: "superpowers", why: "Its luna-harness.json says schema 2; Luna reads 1.")])
    }

    private func write(_ view: some View, _ name: String, dark: Bool, title: String? = "Harnesses", width: CGFloat = 556) throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"]!)
        let page = VStack(alignment: .leading, spacing: 12) {
            if let title { Text(title).font(.system(size: 22, weight: .bold)).padding(.bottom, 8) }
            view
        }
        let hosting = NSHostingView(rootView: page.padding(title == nil ? 0 : 28).frame(width: width)
            .background(title == nil ? Color(nsColor: .windowBackgroundColor) : SettingsTheme.page).tint(SettingsTheme.accent).lunaEnvironment())
        hosting.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        hosting.frame = CGRect(origin: .zero, size: hosting.fittingSize)
        hosting.layoutSubtreeIfNeeded()
        let rep = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        let png = try #require(rep.representation(using: .png, properties: [:]))
        try png.write(to: dir.appendingPathComponent("\(name).png"))
    }

    @Test func renderTheStudysStateLightAndDark() throws {
        for dark in [false, true] {
            try write(HarnessesPane(setup: setup(), flash: { _ in }, facts: studyFacts, recipeRows: rows, apple: .available),
                      "harnesses-\(dark ? "dark" : "light")", dark: dark)
        }
    }

    @Test func renderAppleAsTheDefault() throws {
        let s = setup { $0.startOn = .apple }
        try write(HarnessesPane(setup: s, flash: { _ in }, facts: studyFacts, recipeRows: rows, apple: .available),
                  "harnesses-apple-default", dark: false)
    }

    @Test func renderTheAppStoreBuild() throws {
        var facts = studyFacts
        facts.runsCLIs = false
        try write(HarnessesPane(setup: setup(), flash: { _ in }, facts: facts, recipeRows: rows, apple: .available),
                  "harnesses-app-store", dark: false)
    }

    @Test func renderTheAddKeySheetLightAndDark() throws {
        let fresh = HarnessSetup(defaults: nil, keychain: KeychainStore(memory: [:]))
        for dark in [false, true] {
            try write(HarnessKeySheet(choice: .claudeCodeAPI, setup: fresh, key: "sk-ant-api03-xxxxxxxxxxxxxxxxxxxx", verdict: .works),
                      "harness-key-sheet-\(dark ? "dark" : "light")", dark: dark, title: nil, width: 560)
        }
    }
}
