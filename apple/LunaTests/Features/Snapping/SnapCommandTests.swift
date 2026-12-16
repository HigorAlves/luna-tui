import Testing
import Foundation
import CoreGraphics
import AppKit
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// A command is Magnet's shape minus the activation strip: an id, a label, a
/// target on the grid, and a shortcut. The palette and the shortcut list are two
/// views of this one catalogue, which is what stops a zone behaving one way when
/// clicked and another when typed.
@Suite
struct SnapCommandTests {

    private let screen = CGRect(x: 0, y: 25, width: 1512, height: 920)

    private func command(_ id: SnapCommand.ID) throws -> SnapCommand {
        try #require(SnapCommand.defaults.first { $0.id == id })
    }

    // MARK: - The catalogue

    @Test func everyCommandHasADistinctId() {
        let ids = SnapCommand.defaults.map(\.id)
        #expect(Set(ids).count == ids.count)
    }

    @Test func everyCommandHasALabel() {
        #expect(SnapCommand.defaults.allSatisfy { !$0.label.isEmpty })
    }

    // MARK: - Targets match Magnet's grid frames

    @Test func theHalvesMatchMagnetsFrames() throws {
        #expect(try command(.left).target   == GridFrame(col: 0,  row: 0, cols: 12, rows: 12))
        #expect(try command(.right).target  == GridFrame(col: 12, row: 0, cols: 12, rows: 12))
        #expect(try command(.top).target    == GridFrame(col: 0,  row: 0, cols: 24, rows: 6))
        #expect(try command(.bottom).target == GridFrame(col: 0,  row: 6, cols: 24, rows: 6))
    }

    @Test func theQuartersMatchMagnetsFrames() throws {
        #expect(try command(.topLeft).target     == GridFrame(col: 0,  row: 0, cols: 12, rows: 6))
        #expect(try command(.topRight).target    == GridFrame(col: 12, row: 0, cols: 12, rows: 6))
        #expect(try command(.bottomLeft).target  == GridFrame(col: 0,  row: 6, cols: 12, rows: 6))
        #expect(try command(.bottomRight).target == GridFrame(col: 12, row: 6, cols: 12, rows: 6))
    }

    @Test func theThirdsAndTwoThirdsMatchMagnetsFrames() throws {
        #expect(try command(.leftThird).target      == GridFrame(col: 0,  row: 0, cols: 8,  rows: 12))
        #expect(try command(.centerThird).target    == GridFrame(col: 8,  row: 0, cols: 8,  rows: 12))
        #expect(try command(.rightThird).target     == GridFrame(col: 16, row: 0, cols: 8,  rows: 12))
        #expect(try command(.leftTwoThirds).target  == GridFrame(col: 0,  row: 0, cols: 16, rows: 12))
        #expect(try command(.rightTwoThirds).target == GridFrame(col: 8,  row: 0, cols: 16, rows: 12))
    }

    // MARK: - Center & Sidebars

    @Test func theWideCenterIsSevenTwelfthsInTheMiddle() throws {
        let target = try command(.wideCenter).target
        #expect(target == GridFrame(col: 5, row: 0, cols: 14, rows: 12))
        let r = WindowGrid.rect(target, in: screen)
        #expect(abs(r.width - screen.width * 7 / 12) <= 1)
        #expect(abs(r.midX - screen.midX) <= 1, "centred")
        #expect(r.height == screen.height)
    }

    @Test func theSidebarsAreFiveTwentyFourthsAtEachEdge() throws {
        #expect(try command(.leftSidebar).target  == GridFrame(col: 0,  row: 0, cols: 5, rows: 12))
        #expect(try command(.rightSidebar).target == GridFrame(col: 19, row: 0, cols: 5, rows: 12))
        let left = WindowGrid.rect(try command(.leftSidebar).target, in: screen)
        let right = WindowGrid.rect(try command(.rightSidebar).target, in: screen)
        #expect(abs(left.width - screen.width * 5 / 24) <= 1 && left.minX == screen.minX)
        #expect(abs(right.width - screen.width * 5 / 24) <= 1 && right.maxX == screen.maxX)
    }

    @Test func theCenterAndSidebarsHaveTheirOwnSection() throws {
        for id in [SnapCommand.ID.wideCenter, .leftSidebar, .rightSidebar] {
            #expect(try command(id).group == .centerAndSidebars)
        }
        #expect(SnapCommand.Group.centerAndSidebars.label == "Center & Sidebars")
        #expect(SnapCommand.Group.halves.label == "Half Screen")
        let order = SnapCommand.Group.allCases
        #expect(order.firstIndex(of: .centerAndSidebars)! < order.firstIndex(of: .screen)!, "before Screen")
    }

    @Test func maximizeIsTheWholeGrid() throws {
        #expect(try command(.maximize).target == GridFrame(col: 0, row: 0, cols: 24, rows: 12))
        #expect(WindowGrid.rect(try command(.maximize).target, in: screen) == screen)
    }

    // MARK: - Shortcuts

    @Test func theDefaultsCarryMagnetsControlOptionBindings() throws {
        // Transferring a Magnet user's muscle memory intact is the point.
        let left = try #require(try command(.left).shortcut)
        #expect(left.keyCode == 123)                       // left arrow
        #expect(left.modifiers == [.control, .option])

        #expect(try command(.right).shortcut?.keyCode == 124)
        #expect(try command(.top).shortcut?.keyCode == 126)
        #expect(try command(.bottom).shortcut?.keyCode == 125)
        #expect(try command(.topLeft).shortcut?.keyCode == 32)      // U
        #expect(try command(.topRight).shortcut?.keyCode == 34)     // I
        #expect(try command(.bottomLeft).shortcut?.keyCode == 38)   // J
        #expect(try command(.bottomRight).shortcut?.keyCode == 40)  // K
        #expect(try command(.maximize).shortcut?.keyCode == 36)     // Return
        #expect(try command(.center).shortcut?.keyCode == 8)        // C
    }

    /// Magnet's thirds are ⌃⌥D, ⌃⌥F, ⌃⌥G; the digit keys 3 and 5 were bound by mistake.
    @Test func theThirdsAreLettersLikeMagnets() throws {
        #expect(try command(.leftThird).shortcut?.keyCode == 2)     // D
        #expect(try command(.centerThird).shortcut?.keyCode == 3)   // F
        #expect(try command(.rightThird).shortcut?.keyCode == 5)    // G
        #expect(try command(.leftTwoThirds).shortcut?.keyCode == 14)  // E
        #expect(try command(.rightTwoThirds).shortcut?.keyCode == 17) // T
    }

    @Test func theCenterAndSidebarsAreControlOptionNBAndM() throws {
        #expect(try command(.wideCenter).shortcut == KeyboardShortcut(keyCode: 45, modifiers: [.control, .option]))   // N
        #expect(try command(.leftSidebar).shortcut == KeyboardShortcut(keyCode: 11, modifiers: [.control, .option]))  // B
        #expect(try command(.rightSidebar).shortcut == KeyboardShortcut(keyCode: 46, modifiers: [.control, .option])) // M
        #expect(try command(.wideCenter).shortcut?.display == "⌃⌥N")
    }

    /// ⌃⌥ and one key, except the two display moves: they are ⌃⌥⌘ and an
    /// arrow, because ⌃⌥ and the arrows are already the halves.
    @Test func everyDefaultIsControlOptionAndAKeyButTheDisplayMovesAddCommand() {
        for c in SnapCommand.defaults {
            guard let s = c.shortcut else { continue }
            let expected: NSEvent.ModifierFlags = [.nextDisplay, .previousDisplay].contains(c.id)
                ? [.control, .option, .command] : [.control, .option]
            #expect(s.modifiers == expected, "\(c.id.rawValue) is \(s.display)")
        }
    }

    @Test func noTwoDefaultsShareAShortcut() {
        let bound = SnapCommand.defaults.compactMap(\.shortcut)
        #expect(Set(bound).count == bound.count, "two commands would fight over one binding")
    }

    // MARK: - Snapping 2: the palette key, displays, size, undo, desks

    @Test func theNewCommandsCarryTheirDefaults() throws {
        let co: NSEvent.ModifierFlags = [.control, .option]
        #expect(try command(.palette).shortcut == KeyboardShortcut(keyCode: 1, modifiers: co), "⌃⌥S")
        #expect(try command(.nextDisplay).shortcut == KeyboardShortcut(keyCode: 124, modifiers: [.control, .option, .command]))
        #expect(try command(.previousDisplay).shortcut == KeyboardShortcut(keyCode: 123, modifiers: [.control, .option, .command]))
        #expect(try command(.larger).shortcut == KeyboardShortcut(keyCode: 24, modifiers: co), "⌃⌥=")
        #expect(try command(.smaller).shortcut == KeyboardShortcut(keyCode: 27, modifiers: co), "⌃⌥−")
        #expect(try command(.undo).shortcut == KeyboardShortcut(keyCode: 6, modifiers: co), "⌃⌥Z")
        #expect(try command(.park).shortcut == nil, "parking has no key of its own until the user gives it one")
        let digits: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25]
        let desks: [SnapCommand.ID] = [.desk1, .desk2, .desk3, .desk4, .desk5, .desk6, .desk7, .desk8, .desk9]
        for (id, key) in zip(desks, digits) {
            #expect(try command(id).shortcut == KeyboardShortcut(keyCode: key, modifiers: co), "\(id.rawValue)")
        }
    }

    @Test func theNewCommandsHaveTheirOwnSections() throws {
        for id in [SnapCommand.ID.nextDisplay, .previousDisplay, .larger, .smaller, .undo] {
            #expect(try command(id).group == .moveAndSize)
        }
        #expect(try command(.palette).group == .palette)
        #expect(try command(.park).group == .palette)
        #expect(try command(.desk1).group == .desks)
        #expect(SnapCommand.Group.moveAndSize.label == "Move & Size")
        #expect(SnapCommand.Group.palette.label == "Palette")
        #expect(SnapCommand.Group.desks.label == "Desks")
    }

    /// Only the commands that land on a grid frame are grid moves: restore
    /// replays a frame, and the new ones move, resize, open or put back.
    @Test func onlyTheTilingCommandsAreGridMoves() throws {
        let notGrid: Set<SnapCommand.ID> = [.restore, .palette, .park, .nextDisplay, .previousDisplay,
                                            .larger, .smaller, .undo,
                                            .desk1, .desk2, .desk3, .desk4, .desk5, .desk6, .desk7, .desk8, .desk9]
        for c in SnapCommand.defaults {
            #expect(c.id.isGridMove == !notGrid.contains(c.id), "\(c.id.rawValue)")
        }
        #expect(SnapCommand.defaults.filter(\.id.isGridMove).count == 18)
    }

    // MARK: - Persistence

    @Test func theCatalogueRoundTripsThroughJSON() throws {
        let data = try JSONEncoder().encode(SnapCommand.defaults)
        let back = try JSONDecoder().decode([SnapCommand].self, from: data)
        #expect(back == SnapCommand.defaults)
    }

    /// A list saved before a default changed still carries the old binding.
    @MainActor @Test func aSavedListMovesOffTheDigitBindingsOntoTheLetters() throws {
        var saved = SnapCommand.defaults.filter { ![.wideCenter, .leftSidebar, .rightSidebar].contains($0.id) }
        let digit3 = KeyboardShortcut(keyCode: 20, modifiers: [.control, .option])
        let custom = KeyboardShortcut(keyCode: 7, modifiers: [.control, .option, .command])
        saved[saved.firstIndex { $0.id == .centerThird }!].shortcut = digit3
        saved[saved.firstIndex { $0.id == .rightThird }!].shortcut = custom
        let merged = SnapService.merged(stored: saved)
        #expect(merged.first { $0.id == .centerThird }?.shortcut?.keyCode == 3, "⌃⌥3 becomes ⌃⌥F")
        #expect(merged.first { $0.id == .rightThird }?.shortcut == custom, "a binding the user chose is kept")
        #expect(merged.first { $0.id == .wideCenter }?.shortcut?.keyCode == 45, "new commands arrive bound")
    }

    @MainActor @Test func aNewCommandArrivesUnboundWhenItsKeyIsTaken() throws {
        var saved = SnapCommand.defaults.filter { $0.id != .wideCenter }
        let n = KeyboardShortcut(keyCode: 45, modifiers: [.control, .option])
        saved[saved.firstIndex { $0.id == .left }!].shortcut = n
        let merged = SnapService.merged(stored: saved)
        #expect(merged.first { $0.id == .left }?.shortcut == n, "the user's binding wins")
        #expect(merged.first { $0.id == .wideCenter }?.shortcut == nil)
        let bound = merged.compactMap(\.shortcut)
        #expect(Set(bound).count == bound.count)
    }

    /// The island's or Writing's shortcut on a new default's key: the
    /// default arrives unbound rather than take it.
    @MainActor @Test func aNewCommandArrivesUnboundWhenTheIslandOrWritingHasItsKey() throws {
        let saved = SnapCommand.defaults.filter { $0.id != .wideCenter }
        let n = KeyboardShortcut(keyCode: 45, modifiers: [.control, .option])
        let merged = SnapService.merged(stored: saved, others: [n])
        #expect(merged.first { $0.id == .wideCenter }?.shortcut == nil)
        #expect(merged.first { $0.id == .left }?.shortcut?.keyCode == 123, "the rest keep theirs")
    }

    /// A list saved before Snapping 2 has none of the new commands, and may
    /// still hold ⌃⌥3 or ⌃⌥5 on a third: those move to F and G, and the digits
    /// go to the desks.
    @MainActor @Test func aListSavedBeforeSnapping2GainsTheNewCommandsBound() throws {
        let added: Set<SnapCommand.ID> = [.palette, .park, .nextDisplay, .previousDisplay, .larger, .smaller, .undo,
                                          .desk1, .desk2, .desk3, .desk4, .desk5, .desk6, .desk7, .desk8, .desk9]
        var old = SnapCommand.defaults.filter { !added.contains($0.id) }
        old[old.firstIndex { $0.id == .centerThird }!].shortcut = .init(keyCode: 20, modifiers: [.control, .option])
        old[old.firstIndex { $0.id == .rightThird }!].shortcut = .init(keyCode: 23, modifiers: [.control, .option])
        let merged = SnapService.merged(stored: old)
        let co: NSEvent.ModifierFlags = [.control, .option]
        #expect(merged.first { $0.id == .centerThird }?.shortcut == KeyboardShortcut(keyCode: 3, modifiers: co), "⌃⌥F")
        #expect(merged.first { $0.id == .rightThird }?.shortcut == KeyboardShortcut(keyCode: 5, modifiers: co), "⌃⌥G")
        #expect(merged.first { $0.id == .desk3 }?.shortcut == KeyboardShortcut(keyCode: 20, modifiers: co), "⌃⌥3")
        #expect(merged.first { $0.id == .desk5 }?.shortcut == KeyboardShortcut(keyCode: 23, modifiers: co), "⌃⌥5")
        #expect(merged.first { $0.id == .palette }?.shortcut == KeyboardShortcut(keyCode: 1, modifiers: co), "⌃⌥S")
        #expect(merged.first { $0.id == .nextDisplay }?.shortcut == KeyboardShortcut(keyCode: 124, modifiers: [.control, .option, .command]))
        #expect(merged.first { $0.id == .park }?.shortcut == nil)
        #expect(merged.map(\.id) == SnapCommand.defaults.map(\.id), "every command, in the catalogue's order")
        let bound = merged.compactMap(\.shortcut)
        #expect(Set(bound).count == bound.count)
    }

    @Test func aCommandWithNoShortcutRoundTripsAsUnbound() throws {
        var c = try command(.left)
        c.shortcut = nil
        let back = try JSONDecoder().decode(SnapCommand.self, from: try JSONEncoder().encode(c))
        #expect(back.shortcut == nil)
    }

    // MARK: - Shortcut display

    @Test func aShortcutRendersInTheOrderMacOSWrites() {
        let s = KeyboardShortcut(keyCode: 123, modifiers: [.control, .option])
        #expect(s.display == "⌃⌥←")
        #expect(KeyboardShortcut(keyCode: 36, modifiers: [.control, .option]).display == "⌃⌥↩")
        #expect(KeyboardShortcut(keyCode: 32, modifiers: [.control, .option]).display == "⌃⌥U")
        #expect(KeyboardShortcut(keyCode: 124, modifiers: [.shift, .control, .option]).display == "⌃⌥⇧→")
        #expect(KeyboardShortcut(keyCode: 24, modifiers: [.control, .option]).display == "⌃⌥=")
        #expect(KeyboardShortcut(keyCode: 124, modifiers: [.control, .option, .command]).display == "⌃⌥⌘→")
    }
}
