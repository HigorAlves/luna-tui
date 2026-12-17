import Testing
import SwiftUI
import AppKit
@testable import Luna
import LunaCore
import LunaDesign

/// The parked shelf in the island: drawn on the palette's origin with its own
/// header in the tabs' place, a chip a window in Fill the rest's row, and
/// opened by a click on the closed island's rung.
@MainActor
@Suite
struct ParkedViewTests {

    @Test func theShelfDrawsItsOwnHeaderOnThePalettesOrigin() {
        #expect(IslandViewStack.fills.contains(.parked), "placed from constants, like Fill the rest")
        #expect(!IslandContentView.showsHeader(.parked), "its header takes the tabs' place")
        #expect(IslandConst.viewLayouts[.parked]?.height == IslandConst.glance)
    }

    @Test func theHeaderCountsTheWindows() {
        #expect(ParkedView.header(count: 2) == .init(title: "Parked", detail: "2 windows · back where they were"))
        #expect(ParkedView.header(count: 1) == .init(title: "Parked", detail: "1 window · back where it was"))
    }

    /// When a window was parked, in the clock the user reads: 24-hour here,
    /// 12-hour there.
    @Test func aChipSaysWhenItsWindowWasParked() throws {
        let utc = try #require(TimeZone(identifier: "UTC"))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        let at = try #require(calendar.date(from: DateComponents(year: 2026, month: 10, day: 16, hour: 10, minute: 12)))
        #expect(ParkedView.parkedLabel(at, locale: Locale(identifier: "en_GB"), timeZone: utc) == "parked 10:12")
        let us = ParkedView.parkedLabel(at, locale: Locale(identifier: "en_US"), timeZone: utc)
        #expect(us.hasPrefix("parked 10:12") && us.hasSuffix("AM"))
        let evening = try #require(calendar.date(from: DateComponents(year: 2026, month: 10, day: 16, hour: 22, minute: 5)))
        #expect(ParkedView.parkedLabel(evening, locale: Locale(identifier: "en_GB"), timeZone: utc) == "parked 22:05")
    }

    /// Four chips to a row, a quarter each however many there are: one
    /// window is one chip, not the whole row.
    @Test func eachChipTakesAQuarterOfTheRow() {
        #expect(ParkedView.chipRect(0) == SnapFillView.chipRect(0, of: 4))
        #expect(ParkedView.chipRect(3) == SnapFillView.chipRect(3, of: 4))
        #expect(ParkedView.chipsFitTheRow(4))
        #expect(!ParkedView.chipsFitTheRow(5), "a fifth scrolls the row")
    }

    // MARK: - Opened from the rung

    /// The closed island is the notch and two 118-point ears, centred in the
    /// panel; the rung is the right one.
    @Test func theRungIsTheRightEar() {
        let panel: CGFloat = 720, notch: CGFloat = 200
        // The island runs from 142 to 578; the notch from 260 to 460.
        #expect(IslandConst.earWidth == 118)
        #expect(IslandWindowController.isOnRightEar(CGPoint(x: 470, y: 10), panelWidth: panel, notchWidth: notch))
        #expect(IslandWindowController.isOnRightEar(CGPoint(x: 577, y: 10), panelWidth: panel, notchWidth: notch))
        #expect(!IslandWindowController.isOnRightEar(CGPoint(x: 400, y: 10), panelWidth: panel, notchWidth: notch))
        #expect(!IslandWindowController.isOnRightEar(CGPoint(x: 200, y: 10), panelWidth: panel, notchWidth: notch))
        #expect(!IslandWindowController.isOnRightEar(CGPoint(x: 590, y: 10), panelWidth: panel, notchWidth: notch))
    }

    /// A click on the parked rung opens the shelf; a click anywhere else, or
    /// on any other rung, opens Home as it always has.
    @Test func aClickOnTheParkedRungOpensTheShelf() {
        #expect(IslandWindowController.clickOpens(.parked(count: 2), onRightEar: true, home: .overview) == .parked)
        #expect(IslandWindowController.clickOpens(.parked(count: 2), onRightEar: false, home: .overview) == .overview)
        #expect(IslandWindowController.clickOpens(.done, onRightEar: true, home: .empty) == .empty)
    }
}
