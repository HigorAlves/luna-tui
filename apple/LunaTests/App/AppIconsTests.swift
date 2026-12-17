import Testing
import LunaDesign
import AppKit
import Observation
@testable import Luna
import LunaCore
@testable import BuddyEngine

/// Luna's mark: Eclipse is the bundle's icon, and the running app wears the
/// one picked in Settings → General.
@MainActor
@Suite(.serialized, .tags(.ui))
struct AppIconsTests {
    @Test(arguments: AppIconChoice.allCases)
    func everyChoiceShips(_ choice: AppIconChoice) throws {
        let image = try #require(AppIcons.image(for: choice), "\(choice) is in Assets.xcassets/AppIcons")
        #expect(ImageCompare.pixelWidth(image, at: 2) == 512)
    }

    @Test func theChoicesLookDifferent() {
        let all = AppIconChoice.allCases
        for (i, a) in all.enumerated() {
            for b in all.dropFirst(i + 1) {
                #expect(!ImageCompare.same(AppIcons.image(for: a), AppIcons.image(for: b)), "\(a) and \(b)")
            }
        }
    }

    @Test func theBundleIconIsEclipse() throws {
        let url = try #require(Bundle.main.url(forResource: "AppIcon", withExtension: "icns"), "the bundle's icon file")
        // Its largest size: drawn small, the .icns picks its 16 px rendition, and that one is drawn on its own.
        let rep = try #require(NSImage(contentsOf: url)?.representations.max { $0.pixelsWide < $1.pixelsWide })
        let icns = NSImage(size: rep.size)
        icns.addRepresentation(rep)
        #expect(ImageCompare.same(icns, AppIcons.image(for: .eclipse)))
    }

    @Observable final class Pick { var choice: AppIconChoice = .eclipse }

    @Test func theRunningIconFollowsTheChoice() async {
        defer { AppIcons.apply(IslandState.shared.appIcon) }
        let pick = Pick()
        AppIcons.follow { pick.choice }
        #expect(ImageCompare.same(NSApp.applicationIconImage, AppIcons.image(for: .eclipse)))
        pick.choice = .island
        await Task.yield(); await Task.yield()
        #expect(ImageCompare.same(NSApp.applicationIconImage, AppIcons.image(for: .island)))
    }
}
