import Testing
import Foundation
import AppKit
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Settings → Snapping's Palette, Shortcuts and Behaviour tabs: what each
/// row says and offers, decided by small pure helpers the views read.
@Suite
struct SnappingPaneTests {

    private let review = SnapLayout(name: "Review",
                                    zones: [.init(col: 0, row: 0, cols: 6, rows: 12), .init(col: 6, row: 0, cols: 18, rows: 12),
                                            .init(col: 0, row: 0, cols: 12, rows: 12)],
                                    shortcut: nil)

    // MARK: - Palette

    /// A slot offers the eight cards Luna ships, then the user's layouts.
    @Test func aSlotOffersTheBuiltInCardsThenYourLayouts() {
        let choices = PaletteTab.choices(layouts: [review])
        #expect(choices.count == 9)
        #expect(choices.prefix(8).map(\.ref) == BuiltinCard.allCases.map(CardRef.builtin))
        #expect(choices.first?.name == "Left & Right")
        #expect(choices.last == PaletteTab.Choice(ref: .custom(review.id), name: "Review"))
    }

    /// The row says what the card holds: its zones by name, or how many a
    /// layout of your own has.
    @Test func aSlotsRowNamesTheCardsZones() {
        let cards = PaletteSlots.default.resolved(layouts: [])
        #expect(PaletteTab.zoneSummary(cards[0]) == "Left Half · Right Half")
        #expect(PaletteTab.zoneSummary(cards[7]) == "Maximize · Center")
        let mine = PaletteCard(ref: .custom(review.id), name: "Review",
                               zones: review.zones.map { PaletteZone(id: nil, frame: $0) })
        #expect(PaletteTab.zoneSummary(mine) == "3 zones")
        #expect(PaletteTab.zoneSummary(PaletteCard(ref: .custom(UUID()), name: "One",
                                                   zones: [PaletteZone(id: nil, frame: review.zones[0])])) == "1 zone")
    }

    @Test func theFootnoteNamesThePalettesKey() {
        #expect(PaletteTab.footnote(paletteKey: "⌃⌥S").contains("⌃⌥S"))
        #expect(!PaletteTab.footnote(paletteKey: nil).contains("⌃⌥"))
    }

    // MARK: - Shortcuts

    /// The list keeps today's groups and adds the new ones, in the catalogue's order.
    @Test func theShortcutsListEveryGroup() {
        #expect(ShortcutsTab.groups == [.halves, .quarters, .thirds, .twoThirds, .centerAndSidebars, .screen,
                                        .moveAndSize, .palette, .desks])
    }

    @Test func aTakenShortcutNamesWhoHasIt() {
        let left = KeyboardShortcut(keyCode: 123, modifiers: [.control, .option])
        #expect(ShortcutsTab.owner(of: left, commands: SnapCommand.defaults, layouts: [],
                                   except: .command(.right)) == "Left Half")
        // Its own key is not a conflict.
        #expect(ShortcutsTab.owner(of: left, commands: SnapCommand.defaults, layouts: [],
                                   except: .command(.left)) == nil)
        var mine = review
        mine.shortcut = KeyboardShortcut(keyCode: 15, modifiers: [.control, .option])
        #expect(ShortcutsTab.owner(of: mine.shortcut!, commands: SnapCommand.defaults, layouts: [mine],
                                   except: .command(.left)) == "Review")
        #expect(ShortcutsTab.owner(of: mine.shortcut!, commands: SnapCommand.defaults, layouts: [mine],
                                   except: .layout(mine.id)) == nil)
    }

    /// The island's shortcut and Writing's two are Luna's too: a snapping
    /// key on one of them is refused, and says whose it is.
    @Test func aShortcutTheIslandOrWritingHasNamesThem() {
        let co: NSEvent.ModifierFlags = [.control, .option]
        let island = KeyboardShortcut(keyCode: 45, modifiers: [.command, .shift])
        let others = SnapService.otherShortcuts(island: island, writing: WritingSettings(), actions: ActionSettings())
        #expect(ShortcutsTab.owner(of: KeyboardShortcut(keyCode: 13, modifiers: co), commands: SnapCommand.defaults,
                                   layouts: [], others: others, except: .command(.left)) == "Writing's Polish")
        #expect(ShortcutsTab.owner(of: KeyboardShortcut(keyCode: 49, modifiers: co), commands: SnapCommand.defaults,
                                   layouts: [], others: others, except: .layout(UUID())) == "Writing's Speak")
        #expect(ShortcutsTab.owner(of: island, commands: SnapCommand.defaults, layouts: [], others: others,
                                   except: .command(.left)) == "The island's shortcut")

        // Turned off, they hold no key.
        var off = WritingSettings()
        off.polishOn = false
        off.speakOn = false
        var askOff = ActionSettings()
        askOff.askOn = false
        askOff.chatOn = false
        askOff.talkOn = false
        #expect(SnapService.otherShortcuts(island: nil, writing: off, actions: askOff).isEmpty)
    }

    /// A shortcut macOS or another app has says so on its row.
    @Test func aRefusedShortcutSaysWhyOnItsRow() {
        #expect(ShortcutRefusal.system.message == "macOS or another app has this shortcut")
        #expect(ShortcutRefusal.snapping.message == "Another snapping shortcut has this combination")
    }

    /// A desk key with no desk on it says so, quietly; one with a desk names it.
    @Test func aDeskKeySaysWhichDeskItPutsBack() {
        let coding = DeskSummary(id: UUID(), name: "Coding", slot: 1, apps: [], displays: [], windowCount: 3,
                                 displayShape: "", openMissingApps: false, offerOnConnect: false)
        #expect(ShortcutsTab.deskLine(.desk1, desks: [coding]) == "Puts back Coding")
        #expect(ShortcutsTab.deskLine(.desk2, desks: [coding]) == "No desk on this key")
        #expect(ShortcutsTab.deskLine(.left, desks: [coding]) == nil)
    }

    /// A command that is not a size has a symbol instead of a screen in small.
    @Test func everyCommandThatIsNotASizeHasASymbol() {
        for command in SnapCommand.defaults {
            let symbol = ShortcutsTab.symbol(for: command.id)
            if command.id.isGridMove {
                #expect(symbol == nil, "\(command.id) draws its frame")
            } else {
                #expect(symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) } != nil,
                        "\(command.id) has no SF Symbol")
            }
        }
    }

    // MARK: - Behaviour

    @Test func aRepeatedShortcutCyclesSizesOrMovesOn() {
        #expect(BehaviourTab.repeatLabel(.cycleSizes) == "Cycle sizes")
        #expect(BehaviourTab.repeatLabel(.nextDisplay) == "Next display")
    }

    /// "Open terminal puts it beside": Off, then the editors Luna knows.
    /// Pressing again is said with the key the left half is on now — moved
    /// to another, or none — never a ⌃⌥ it may not have.
    @Test func pressingAgainNamesTheKeyAsItIsBound() {
        #expect(BehaviourTab.repeatSummary(.cycleSizes, leftKey: "⌃⌥⌘←").hasPrefix("Press ⌃⌥⌘← again"))
        #expect(BehaviourTab.repeatSummary(.nextDisplay, leftKey: "⌃⌥←").hasPrefix("Press ⌃⌥← again"))
        for behaviour in RepeatBehaviour.allCases {
            let unbound = BehaviourTab.repeatSummary(behaviour, leftKey: nil)
            #expect(!unbound.contains("⌃⌥"), "\(unbound)")
            #expect(unbound.contains("shortcut"))
        }
    }

    @Test func theSessionsEditorIsOffOrAKnownEditor() {
        #expect(BehaviourTab.editorName(nil) == "Off")
        #expect(BehaviourTab.editorName("com.apple.dt.Xcode") == "Xcode")
        #expect(BehaviourTab.editors(keeping: nil) == [nil] + SessionTiling.knownEditors.map(\.bundleId))
        // One no longer offered stays listed while it is chosen.
        #expect(BehaviourTab.editors(keeping: "com.example.Editor").last == "com.example.Editor")
    }
}

/// App rules in Settings → Snapping → Behaviour: the sizes a rule can pick,
/// the displays, and the apps Add offers.
@Suite
struct AppRulesSectionTests {

    private let cards = PaletteSlots.default.resolved(layouts: [])

    /// Every zone on the palette, each frame once, named as the palette names it.
    @Test func aRuleOffersThePalettesZonesByName() {
        let sizes = AppRulesSection.sizes(cards: cards)
        #expect(sizes.count == 18)
        #expect(sizes.first == AppRulesSection.Size(name: "Left Half",
                                                    target: .init(frame: .init(col: 0, row: 0, cols: 12, rows: 12),
                                                                  command: .left)))
        #expect(Set(sizes.map(\.target.frame)).count == sizes.count, "no size twice")
        #expect(sizes.map(\.name).contains("Right Sidebar"))
        #expect(sizes.last?.name == "Center")
    }

    /// A layout of your own adds its zones by its name and a letter, after
    /// the named sizes; a zone the size of one of them is not listed twice.
    @Test func aLayoutsZonesAreNamedByLetter() {
        let review = SnapLayout(name: "Review",
                                zones: [.init(col: 0, row: 0, cols: 6, rows: 12), .init(col: 6, row: 0, cols: 18, rows: 12),
                                        .init(col: 0, row: 0, cols: 12, rows: 12)],
                                shortcut: nil)
        let slots = PaletteSlots.default.placing(.custom(review.id), at: 6)
        let sizes = AppRulesSection.sizes(cards: slots.resolved(layouts: [review]))
        #expect(!sizes.map(\.name).contains("Left Sidebar"))
        #expect(sizes.suffix(2).map(\.name) == ["Review A", "Review B"])
        #expect(sizes.suffix(2).map(\.target.command) == [nil, nil])
        #expect(sizes.filter { $0.target.frame == .init(col: 0, row: 0, cols: 12, rows: 12) }.map(\.name) == ["Left Half"])
    }

    /// A rule keeps its size after the palette changes: it is listed, as the
    /// catalogue names it or as a size of its own.
    @Test func aRulesOwnSizeStaysListed() {
        let sidebar = AppRule.Target(frame: .init(col: 0, row: 0, cols: 5, rows: 12), command: .leftSidebar)
        let mine = AppRule.Target(frame: .init(col: 2, row: 1, cols: 7, rows: 5), command: nil)
        let without = Array(cards.prefix(6))
        #expect(AppRulesSection.sizes(cards: without, keeping: sidebar).last ==
                AppRulesSection.Size(name: "Left Sidebar", target: sidebar))
        #expect(AppRulesSection.sizes(cards: without, keeping: mine).last?.name == "Custom size")
        #expect(AppRulesSection.sizes(cards: cards, keeping: sidebar).count == 18)
    }

    @Test func aRuleOffersTheWindowsOwnDisplayThenEachConnectedOne() {
        let connected = ["Built-in Retina Display", "Studio Display"]
        #expect(AppRulesSection.displays(connected: connected, keeping: .windowsOwn) ==
                [.windowsOwn, .named("Built-in Retina Display"), .named("Studio Display")])
        // A display not connected now stays listed while a rule names it.
        #expect(AppRulesSection.displays(connected: connected, keeping: .named("LG UltraFine")).last == .named("LG UltraFine"))
        #expect(AppRulesSection.displayName(.windowsOwn, connected: connected) == "The window's own")
        #expect(AppRulesSection.displayName(.named("Studio Display"), connected: connected) == "Studio Display")
        #expect(AppRulesSection.displayName(.named("Built-in Retina Display"), connected: connected) == "Built-in")
        #expect(AppRulesSection.displayName(.named("LG UltraFine"), connected: connected) == "LG UltraFine (not connected)")
    }

    @Test func whenIsEveryNewWindowOrTheFirst() {
        #expect(AppRulesSection.whenName(.everyNewWindow) == "Every new window")
        #expect(AppRulesSection.whenName(.firstWindow) == "First window")
    }

    /// Add lists the apps running now, then the ones installed, each once,
    /// without Luna and without the apps that have a rule already.
    @Test func addOffersRunningThenInstalledApps() {
        let running = [AppChoice(id: "com.apple.Safari", name: "Safari"), AppChoice(id: "dev.higoralves.Luna", name: "Luna"),
                       AppChoice(id: "com.apple.Terminal", name: "Terminal")]
        let installed = [AppChoice(id: "com.apple.Notes", name: "Notes"), AppChoice(id: "com.apple.Safari", name: "Safari"),
                         AppChoice(id: "com.apple.mail", name: "Mail"), AppChoice(id: "com.tinyspeck.slackmacgap", name: "Slack")]
        let offered = AppRulesSection.addable(running: running, installed: installed,
                                              ruled: ["com.tinyspeck.slackmacgap"], own: "dev.higoralves.Luna")
        #expect(offered.running.map(\.name) == ["Safari", "Terminal"])
        #expect(offered.installed.map(\.name) == ["Mail", "Notes"])
    }

    @Test func aNewRuleStartsOnTheFirstSizeForEveryNewWindow() {
        let size = AppRulesSection.Size(name: "Right Third",
                                        target: .init(frame: .init(col: 16, row: 0, cols: 8, rows: 12), command: .rightThird))
        let rule = AppRulesSection.rule(for: AppChoice(id: "com.apple.Terminal", name: "Terminal"), size: size)
        #expect(rule.bundleId == "com.apple.Terminal" && rule.appName == "Terminal")
        #expect(rule.target == size.target)
        #expect(rule.display == .windowsOwn && rule.when == .everyNewWindow)
    }
}

/// The installed apps Add offers, read from the application folders: every
/// app bundle, one folder down (Terminal is in Utilities), never a file
/// that is not one. The folders are listed by a fake: no disk is scanned.
@Suite
struct InstalledAppsTests {

    @Test func theAppsInTheFoldersAndOneFolderDown() {
        let apps = URL(fileURLWithPath: "/Applications"), system = URL(fileURLWithPath: "/System/Applications")
        let utilities = system.appendingPathComponent("Utilities")
        let listing: [URL: [URL]] = [
            apps: [apps.appendingPathComponent("Safari.app"), apps.appendingPathComponent("Read Me.txt"),
                   apps.appendingPathComponent("Broken.app")],
            system: [system.appendingPathComponent("Notes.app"), utilities],
            utilities: [utilities.appendingPathComponent("Terminal.app")],
        ]
        let bundles: [String: AppChoice] = [
            "Safari.app": AppChoice(id: "com.apple.Safari", name: "Safari"),
            "Notes.app": AppChoice(id: "com.apple.Notes", name: "Notes"),
            "Terminal.app": AppChoice(id: "com.apple.Terminal", name: "Terminal"),
        ]
        let found = AppChoice.installed(in: [apps, system],
                                        contents: { listing[$0] ?? [] },
                                        bundle: { bundles[$0.lastPathComponent] })
        #expect(found.map(\.id) == ["com.apple.Safari", "com.apple.Notes", "com.apple.Terminal"])
    }

    @Test func theUsersOwnApplicationsFolderIsRead() {
        #expect(AppChoice.applicationFolders.map(\.path).contains("/Applications"))
        #expect(AppChoice.applicationFolders.map(\.path).contains("/System/Applications"))
        #expect(AppChoice.applicationFolders.contains { $0.path.hasSuffix("/Applications") && $0.path.hasPrefix(NSHomeDirectory()) })
    }
}
