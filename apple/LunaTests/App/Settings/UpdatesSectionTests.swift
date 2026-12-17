import Testing
import AppKit
@testable import Luna
import LunaCore
import LunaDesign

/// Settings → General → Updates says why updates are on or off, and
/// "Check for Updates…" wears its glyph in every menu.
@MainActor
struct UpdatesSectionTests {
    @Test func theFootnoteSaysWhy() {
        #expect(UpdatesStatus.footnote(mode: .on, channel: .beta)
            == "Luna checks this site once a day for a new beta, and asks before installing it.")
        #expect(UpdatesStatus.footnote(mode: .on, channel: .stable)
            == "Luna checks this site once a day for a new version, and asks before installing it.")
        #expect(UpdatesStatus.footnote(mode: .off(.debugBuild), channel: .beta)
            == "Updates are off in development builds. Use a release build to try them.")
        #expect(UpdatesStatus.footnote(mode: .off(.testHost), channel: .stable)
            == "Updates are off while tests run.")
    }

    @Test func theVersionRowNamesTheChannel() {
        let v = AppVersion.from(["CFBundleShortVersionString": "0.2.0-beta.1", "CFBundleVersion": "65"])
        #expect(UpdatesStatus.versionLabel(v) == "0.2.0-beta.1 (65) · Beta")
    }

    @Test func theMenuItem() throws {
        let item = UpdateMenu.item(target: nil, action: NSSelectorFromString("checkForUpdates"))
        #expect(item.title == "Check for Updates…")
        #expect(item.action == NSSelectorFromString("checkForUpdates"))
        let image = try #require(item.image)
        #expect(image.isTemplate)
        #expect(image.accessibilityDescription == "Check for Updates…")
        #expect(UpdateMenu.symbol == "arrow.down.circle")
        if #available(macOS 27, *) { #expect(item.preferredImageVisibility == .visible) }
    }
}
