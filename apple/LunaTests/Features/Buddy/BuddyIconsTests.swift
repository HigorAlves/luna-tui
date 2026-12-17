import Testing
import AppKit
import Observation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Each buddy's menu bar icon: shipped in the asset catalog, and switched in
/// as soon as the buddy is. The app's own icon is `AppIcons`'s, not the buddy's.
@MainActor
@Suite(.serialized, .tags(.ui))
struct BuddyIconsTests {

    @Test(arguments: BuddyID.allCases)
    func everyBuddyHasAMenuBarTemplate(_ id: BuddyID) throws {
        let image = try #require(BuddyIcons.menuBarImage(id), "\(id) has a menu bar icon")
        #expect(image.isTemplate)
        #expect(image.size == NSSize(width: 24, height: 18))
        #expect([1, 2].map { ImageCompare.pixelWidth(image, at: CGFloat($0)) } == [24, 48], "\(id) at 1× and 2×: the catalog also holds a 3× file, but macOS builds no 3× rendition")
    }

    @Test func everyBuddyLooksLikeItself() {
        for (i, a) in BuddyID.allCases.enumerated() {
            for b in BuddyID.allCases.dropFirst(i + 1) {
                #expect(!ImageCompare.same(BuddyIcons.menuBarImage(a), BuddyIcons.menuBarImage(b)), "\(a) and \(b) in the menu bar")
            }
        }
    }

    @Test func applyingABuddySwitchesTheMenuBar() {
        defer { BuddyIcons.apply(IslandState.shared.buddySettings.buddy, to: nil) }
        let button = NSButton()
        BuddyIcons.apply(.miso, to: button)
        #expect(ImageCompare.same(button.image, BuddyIcons.menuBarImage(.miso)))
        #expect(button.image?.isTemplate == true)
        BuddyIcons.apply(.luna, to: button)
        #expect(ImageCompare.same(button.image, BuddyIcons.menuBarImage(.luna)))
    }

    @Test func aBuddyLeavesTheAppIconAlone() {
        defer { BuddyIcons.apply(IslandState.shared.buddySettings.buddy, to: nil) }
        let before = NSApp.applicationIconImage
        BuddyIcons.apply(.miso, to: NSButton())
        #expect(ImageCompare.same(NSApp.applicationIconImage, before))
    }

    @Observable final class Pick { var id: BuddyID = .luna }

    @Test func theMenuBarFollowsTheChosenBuddy() async {
        defer { BuddyIcons.apply(IslandState.shared.buddySettings.buddy, to: nil) }
        let pick = Pick(), button = NSButton()
        BuddyIcons.follow({ pick.id }, button: button)
        #expect(ImageCompare.same(button.image, BuddyIcons.menuBarImage(.luna)))
        pick.id = .sol
        await Task.yield(); await Task.yield()
        #expect(ImageCompare.same(button.image, BuddyIcons.menuBarImage(.sol)))
    }
}
