import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The buddy the user picked and how it shows state, as stored. Tested
/// through a throwaway `UserDefaults` suite, never the real one.
struct BuddySettingsTests {

    private func scratchDefaults() -> UserDefaults {
        let name = "BuddySettingsTests.\(UUID().uuidString)"
        let ud = UserDefaults(suiteName: name)!
        ud.removePersistentDomain(forName: name)
        return ud
    }

    @Test func theRosterIsTwelveBuddiesInTheStudyOrder() {
        #expect(BuddyID.allCases.map(\.rawValue) ==
                ["luna", "chip", "wisp", "miso", "sol", "hoot", "ember", "sprout", "pixel", "kai", "memo", "bruk"])
        #expect(BuddyID.allCases.allSatisfy { !$0.displayName.isEmpty && !$0.kind.isEmpty })
    }

    @Test func theDefaultsAreLunaWithRingAndPip() {
        let s = BuddySettings()
        #expect(s.buddy == .luna)
        #expect(s.stateCue == .ringPip)
        #expect(s.tintBody == false)
        #expect(s.palettes.isEmpty)
        #expect(s.sceneFrequency == .nowAndThen)
        #expect(s.eventScenes)
    }

    @Test func nothingStoredLoadsTheDefaults() {
        #expect(BuddySettings.load(from: scratchDefaults()) == BuddySettings())
    }

    @Test func settingsRoundTripThroughUserDefaults() {
        let ud = scratchDefaults()
        var s = BuddySettings()
        s.buddy = .memo
        s.stateCue = .glow
        s.tintBody = true
        s.sceneFrequency = .often
        s.eventScenes = false
        s.setColor("#123456", for: "top", of: .memo)
        s.save(to: ud)
        #expect(BuddySettings.load(from: ud) == s)
    }

    @Test func corruptDataFallsBackToTheDefaults() {
        let ud = scratchDefaults()
        ud.set(Data("not json".utf8), forKey: BuddySettings.defaultsKey)
        #expect(BuddySettings.load(from: ud) == BuddySettings())
    }

    /// A buddy removed in a later version must not take the user's other
    /// choices down with it.
    @Test func anUnknownBuddyFallsBackToLunaAndKeepsTheRest() throws {
        let ud = scratchDefaults()
        let json = #"{"buddy":"clippy","stateCue":"pip","tintBody":true}"#
        ud.set(Data(json.utf8), forKey: BuddySettings.defaultsKey)
        let s = BuddySettings.load(from: ud)
        #expect(s.buddy == .luna)
        #expect(s.stateCue == .pip)
        #expect(s.tintBody)
    }

    /// Saved while buddies were called characters and the robot was Buddy.
    @Test func settingsSavedBeforeTheRenameStillLoad() throws {
        let ud = scratchDefaults()
        let json = ##"{"character":"buddy","stateCue":"glow","palettes":{"buddy":{"top":"#123456"}}}"##
        ud.set(Data(json.utf8), forKey: BuddySettings.legacyDefaultsKey)
        let s = BuddySettings.load(from: ud)
        #expect(s.buddy == .chip)
        #expect(s.stateCue == .glow)
        #expect(s.color(for: "top", of: .chip) == "#123456")
    }

    @Test func colourOverridesAreKeptPerBuddyAndCanBeReset() {
        var s = BuddySettings()
        s.setColor("#FF0000", for: "top", of: .kai)
        s.setColor("#00FF00", for: "hair", of: .kai)
        s.setColor("#0000FF", for: "top", of: .sol)
        #expect(s.color(for: "top", of: .kai) == "#FF0000")
        #expect(s.color(for: "top", of: .luna) == nil)
        s.resetColors(of: .kai)
        #expect(s.color(for: "top", of: .kai) == nil)
        #expect(s.color(for: "top", of: .sol) == "#0000FF")
    }

    @Test func everyStateCueHasALabel() {
        #expect(StateCue.allCases.count == 5)
        #expect(StateCue.allCases.allSatisfy { !$0.label.isEmpty })
        #expect(StateCue.ringPip.showsRing && StateCue.ringPip.showsPip)
        #expect(StateCue.ring.showsRing && !StateCue.ring.showsPip)
        #expect(!StateCue.pip.showsRing && StateCue.pip.showsPip)
        #expect(!StateCue.none.showsRing && !StateCue.none.showsPip && !StateCue.glow.showsRing)
    }

    @Test func sceneFrequencyGivesTheWaitBetweenRandomScenes() {
        #expect(SceneFrequency.off.interval == nil)
        let normal = try! #require(SceneFrequency.nowAndThen.interval)
        #expect(normal.lowerBound == 20 * 60 && normal.upperBound == 40 * 60)
        let often = try! #require(SceneFrequency.often.interval)
        #expect(often.upperBound < normal.lowerBound)
    }
}
