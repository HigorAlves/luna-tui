import Testing
import CoreGraphics
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Settings → Snapping → Desks: what each desk's row says — its displays,
/// its windows, the key that puts it back — and the colours its thumbnail
/// gives each app: its own wherever it can, never another app's in a desk,
/// the same here and on the palette's Desks side.
@Suite
struct DesksTabTests {

    private let builtIn = DeskScreen(frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
                                     usable: CGRect(x: 0, y: 25, width: 1512, height: 944),
                                     name: "Built-in Retina Display")
    private let studio = DeskScreen(frame: CGRect(x: 1512, y: -458, width: 2560, height: 1440),
                                    usable: CGRect(x: 1512, y: -433, width: 2560, height: 1400),
                                    name: "Studio Display")
    private let shape = "1512x982@0,0|2560x1440@1512,-458"

    private func desk(_ name: String, slot: Int) -> DeskSummary {
        DeskSummary(id: UUID(), name: name, slot: slot, apps: [], displays: [], windowCount: 0,
                    displayShape: shape, openMissingApps: false, offerOnConnect: false)
    }

    // MARK: - Displays

    @Test func aDesksDisplaysAreNamedAsTheyAreConnected() {
        #expect(DesksTab.displaySummary(shape, screens: [builtIn, studio]) == "Built-in + Studio Display")
        // One not connected now goes by its size.
        #expect(DesksTab.displaySummary(shape, screens: [builtIn]) == "Built-in + 2560 × 1440")
        #expect(DesksTab.displaySummary("", screens: [builtIn]) == "No displays")
    }

    /// The footnote names the palette's key as it is bound, or none.
    @Test func theFootnoteNamesThePalettesKeyAsItIsBound() {
        #expect(DesksTab.footnote(paletteKey: "⌃⌥⌘S").contains("⇥ with ⌃⌥⌘S open"))
        #expect(!DesksTab.footnote(paletteKey: nil).contains("⌃⌥"))
        #expect(DesksTab.footnote(paletteKey: nil).contains("the palette"))
    }

    @Test func theWindowsAreCounted() {
        #expect(DesksTab.windows(1) == "1 window")
        #expect(DesksTab.windows(3) == "3 windows")
        #expect(DesksTab.windows(0) == "No windows")
    }

    // MARK: - Keys

    /// None, then ⌃⌥1 to ⌃⌥9 as the desk keys are bound; a key another desk
    /// has says that choosing it takes it from that desk.
    @Test func aKeyAnotherDeskHasSaysItMovesHere() {
        let coding = desk("Coding", slot: 1), review = desk("Review", slot: 2)
        let choices = DesksTab.keyChoices(for: coding, desks: [coding, review], commands: SnapCommand.defaults)
        #expect(choices.map(\.slot) == Array(0...9))
        #expect(choices[0].label == "None")
        #expect(choices[1].label == "⌃⌥1")
        #expect(choices[2].label == "⌃⌥2, from Review")
        #expect(choices[9].label == "⌃⌥9")
    }

    @Test func aDeskKeyWithItsShortcutClearedSaysSo() {
        var commands = SnapCommand.defaults
        commands[commands.firstIndex { $0.id == .desk3 }!].shortcut = nil
        let choices = DesksTab.keyChoices(for: desk("Coding", slot: 1), desks: [], commands: commands)
        #expect(choices[3].label == "Desk 3, no shortcut")
    }

    // MARK: - Colours

    private let safari = "com.apple.Safari", xcode = "com.apple.dt.Xcode", terminal = "com.apple.Terminal",
                slack = "com.tinyspeck.slackmacgap", mail = "com.apple.mail", notes = "com.apple.Notes"

    /// An app's own hue: one of eight, by a hash of the app alone — pinned,
    /// since Swift's own `hashValue` changes with every launch.
    @Test func anAppHasItsOwnHueOfEight() {
        #expect(DeskThumbnail.colourCount == 8)
        #expect(DeskThumbnail.colourIndex(of: safari) == 0)
        #expect(DeskThumbnail.colourIndex(of: xcode) == 5)
        #expect(DeskThumbnail.colourIndex(of: terminal) == 6)
        #expect(DeskThumbnail.colourIndex(of: slack) == 6)
        #expect(DeskThumbnail.colourIndex(of: mail) == 6)
        for app in [safari, mail, "Zoom", "com.apple.iWork.Pages"] {
            #expect((0..<DeskThumbnail.colourCount).contains(DeskThumbnail.colourIndex(of: app)))
        }
    }

    /// A desk's apps are read display by display, each once, in its tiles'
    /// order: the order collisions are settled in.
    @Test func aDesksAppsAreReadDisplayByDisplay() {
        let tile = { (app: String) in DeskSummary.Tile(rect: .zero, app: app) }
        #expect(DeskThumbnail.apps(in: [[tile(xcode), tile(terminal)], [tile(safari), tile(xcode)]])
                == [xcode, terminal, safari])
        #expect(DeskThumbnail.apps(in: []).isEmpty)
    }

    /// Up to eight apps in one desk, never two tiles alike — whichever apps,
    /// in whichever order.
    @Test func noTwoAppsInADeskShareAColour() {
        let apps = [safari, xcode, terminal, slack, mail, notes, "us.zoom.xos", "com.apple.iWork.Pages",
                    "com.microsoft.VSCode", "com.figma.Desktop", "com.apple.finder", "com.spotify.client",
                    "com.google.Chrome", "com.apple.Music", "Zoom"]
        for count in 1...8 {
            for start in apps.indices {
                let desk = (0..<count).map { apps[(start + $0) % apps.count] }
                for order in [desk, desk.reversed()] {
                    let colours = DeskThumbnail.colours(for: order)
                    #expect(Set(order.compactMap { colours[$0] }).count == order.count, "\(order)")
                }
            }
        }
    }

    /// An app keeps its own hue in every desk where nothing before it has
    /// that hue: Safari and Xcode look the same in Coding and in Review.
    @Test func anAppKeepsItsHueWhereNothingCollides() {
        let coding = DeskThumbnail.colours(for: [xcode, terminal, safari])
        let review = DeskThumbnail.colours(for: [safari, xcode, slack])
        #expect(coding[safari] == 0 && review[safari] == 0)
        #expect(coding[xcode] == 5 && review[xcode] == 5)
        #expect(coding[terminal] == 6 && review[slack] == 6)
    }

    /// Two apps of one hue: the first in the desk's order keeps it, the
    /// next takes the next hue that is free, round past the last.
    @Test func aCollidingAppTakesTheNextFreeHue() {
        #expect(DeskThumbnail.colours(for: [terminal, slack]) == [terminal: 6, slack: 7])
        #expect(DeskThumbnail.colours(for: [slack, terminal]) == [slack: 6, terminal: 7])
        #expect(DeskThumbnail.colours(for: [terminal, slack, mail]) == [terminal: 6, slack: 7, mail: 0])
        // Safari has 0 already: Mail goes round to the next free one.
        #expect(DeskThumbnail.colours(for: [safari, terminal, slack, mail]) == [safari: 0, terminal: 6, slack: 7, mail: 1])
        // Settled the same way every time.
        #expect(DeskThumbnail.colours(for: [terminal, slack, mail]) == DeskThumbnail.colours(for: [terminal, slack, mail]))
        // An app listed twice is one app.
        #expect(DeskThumbnail.colours(for: [terminal, terminal]) == [terminal: 6])
    }

    /// With every hue taken, a ninth app shows its own and shares it.
    @Test func aNinthAppSharesItsOwnHue() {
        let eight = (0..<8).map { "app.\($0)" }
        let colours = DeskThumbnail.colours(for: eight + [safari])
        #expect(Set(eight.compactMap { colours[$0] }).count == 8)
        #expect(colours[safari] == DeskThumbnail.colourIndex(of: safari))
    }
}
