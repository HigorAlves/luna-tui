import Testing
import LunaDesign
import Foundation
@testable import Luna
import LunaCore
@testable import BuddyEngine

/// The running app's icon, picked in Settings → General: three choices,
/// Eclipse unless the user saved another.
struct AppIconChoiceTests {
    @Test func theChoicesInOrder() {
        #expect(AppIconChoice.allCases == [.eclipse, .twoDots, .island])
        #expect(AppIconChoice.allCases.map(\.rawValue) == ["eclipse", "twoDots", "island"], "stored values never change")
        #expect(AppIconChoice.allCases.map(\.displayName) == ["Eclipse", "Two Dots", "Island"])
        #expect(AppIconChoice.allCases.map(\.assetName) == ["AppIcon-eclipse", "AppIcon-twoDots", "AppIcon-island"])
    }

    @Test func eclipseUnlessSavedOtherwise() throws {
        let suite = "AppIconChoiceTests"
        let ud = try #require(UserDefaults(suiteName: suite))
        defer { ud.removePersistentDomain(forName: suite) }
        #expect(AppIconChoice.load(from: ud) == .eclipse)
        ud.set("island", forKey: Preference.appIcon.rawValue)
        #expect(AppIconChoice.load(from: ud) == .island)
        ud.set("sparkle", forKey: Preference.appIcon.rawValue)
        #expect(AppIconChoice.load(from: ud) == .eclipse, "an unknown value falls back to the default")
    }
}
