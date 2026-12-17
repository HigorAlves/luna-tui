import Testing
import LunaDesign
import Foundation
import AppKit
@testable import Luna
import LunaCore

/// Settings → Writing, kept whole as JSON. A setting added later must keep its
/// default when an older blob is read back.
struct WritingSettingsTests {

    @Test func defaults() {
        let s = WritingSettings()
        #expect(s.polishShortcut == KeyboardShortcut(keyCode: 13, modifiers: [.control, .option]))   // ⌃⌥W
        #expect(s.speakShortcut == KeyboardShortcut(keyCode: 49, modifiers: [.control, .option]))    // ⌃⌥Space
        #expect(s.look == .island)
        #expect(s.showIn == .card)
        #expect(s.englishVariant == .us)
        #expect(!s.keepExamples)
        #expect(s.coachOn)
        #expect(s.neverRead.contains("com.1password.1password"))
        #expect(s.neverRead.contains("com.apple.Passwords"))
    }

    @Test func roundTrips() throws {
        var s = WritingSettings()
        s.look = .glass
        s.englishVariant = .uk
        s.dictionary = ["Luna", "Codex"]
        s.toneByApp["com.tinyspeck.slackmacgap"] = .friendlier
        s.lastRecapShown = Date(timeIntervalSince1970: 1_800_000_000)
        let back = try JSONDecoder().decode(WritingSettings.self, from: JSONEncoder().encode(s))
        #expect(back == s)
    }

    @Test func missingKeysKeepTheirDefaults() throws {
        let back = try JSONDecoder().decode(WritingSettings.self, from: Data(#"{"look":"glass"}"#.utf8))
        #expect(back.look == .glass)
        #expect(back.polishShortcut == WritingSettings().polishShortcut)
        #expect(back.neverRead == WritingSettings.defaultNeverRead)
    }

    @Test func nothingSavedReadsAsDefaults() {
        let defaults = UserDefaults(suiteName: "WritingSettingsTests-\(UUID())")!
        #expect(WritingSettings.load(from: defaults) == WritingSettings())
    }
}
