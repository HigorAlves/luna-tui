import Testing
import Foundation
import SwiftUI
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The island's components' pure parts: the words they print, the colours
/// they pick, where the mini timeline puts a block, the focus bubble's place.
@Suite
struct NotchComponentsTests {

    @Test func aClockSaysHowLongAgainstItsLimit() {
        #expect(NotchClockPill.words(elapsed: 18 * 60, limit: 3600) == "18 m of 1 h")
        #expect(NotchClockPill.words(elapsed: 130 * 60, limit: 3600) == "over 1 h 10 m")
        #expect(NotchClockPill.words(elapsed: 52 * 60, limit: nil) == "52 m")
    }

    /// Quiet, amber from 80 %, red past it: the board's clock rules.
    @Test func aClockTakesTheBoardsTones() {
        #expect(NotchClockPill.hex(.plain) == nil)
        #expect(NotchClockPill.hex(.warn) == BotState.approval.hex)
        #expect(NotchClockPill.hex(.over) == BotState.error.hex)
        #expect(BoardClocks.Clock(kind: .waiting, elapsed: 52 * 60, limit: 3600).tone == .warn)
    }

    /// "↩" as a character hangs from cap height to the x-height, so it sat
    /// above "Allow" and "Answer 2"; its symbol is centred on the capitals.
    /// A key with no symbol ("space") stays a word.
    @Test func aButtonsKeyIsDrawnAsItsSymbol() {
        #expect(NotchButton.symbol(forKey: "↩") == "return")
        #expect(NotchButton.symbol(forKey: "⌫") == "delete.left")
        #expect(NotchButton.symbol(forKey: "⇥") == "arrow.right.to.line")
        #expect(NotchButton.symbol(forKey: "space") == nil)
    }

    @Test func thePagerCountsFromOne() {
        #expect(NotchQueuePager.words(index: 0, count: 4) == "1 of 4")
        #expect(NotchQueuePager.words(index: 3, count: 4) == "4 of 4")
        #expect(NotchQueuePager.words(index: 9, count: 4) == "4 of 4", "never past the last")
    }

    @Test func theStoriesBarLightsTheCurrentAndGreensTheAnswered() {
        let amber = NotchStoriesBar.Segment(hex: BotState.approval.hex)
        #expect(NotchStoriesBar.look(amber, isCurrent: true) == (14, BotState.approval.hex, 1))
        #expect(NotchStoriesBar.look(amber, isCurrent: false) == (6, BotState.approval.hex, 0.3))
        #expect(NotchStoriesBar.look(.init(answered: true), isCurrent: false).hex == BotState.finished.hex)
    }

    @Test func theMiniTimelinePlacesBlocksOnTheDay() {
        let from = Date(timeIntervalSince1970: 0), to = from.addingTimeInterval(9 * 3600)
        let block = NotchMiniTimeline.Block(id: "a", kind: .task, start: from.addingTimeInterval(3600), end: from.addingTimeInterval(2 * 3600))
        let e = NotchMiniTimeline.extent(block, from: from, to: to)
        #expect(abs((e?.x ?? 0) - 1.0 / 9) < 0.0001 && abs((e?.width ?? 0) - 1.0 / 9) < 0.0001)
        let before = NotchMiniTimeline.Block(id: "b", kind: .suggestion, start: from.addingTimeInterval(-7200), end: from.addingTimeInterval(-3600))
        #expect(NotchMiniTimeline.extent(before, from: from, to: to) == nil)
        #expect(NotchMiniTimeline.fraction(to.addingTimeInterval(60), from: from, to: to) == 1, "clamped to the strip")
    }

    /// State colours are lightened for text on black, as the window's StatusPill does on a dark page.
    @Test func stateColoursAreLightenedForText() {
        #expect(NotchInk.textHex(BotState.approval.hex) == StatusPill.ink(hex: BotState.approval.hex, dark: true).hex)
        #expect(NotchInk.textHex("#000000") != "#000000")
    }

    /// The bubble shows beside a closed island while focus runs, and only then.
    @Test func theFocusBubbleShowsBesideTheClosedIslandOnly() {
        #expect(FocusBubble.shows(mode: .compact, focusRunning: true))
        #expect(!FocusBubble.shows(mode: .compact, focusRunning: false))
        #expect(!FocusBubble.shows(mode: .hidden, focusRunning: true), "hidden draws nothing for a running session")
        #expect(!FocusBubble.shows(mode: .expanded, focusRunning: true), "open, the Focus tab has the timer")
    }

    /// The window's chip keeps a faint tile at rest only on the island's black.
    @MainActor @Test func aChipRestsOnATileOnlyOnBlack() {
        #expect(ComposerChip<EmptyView>.fill(open: false, hovered: false) == .clear)
        #expect(ComposerChip<EmptyView>.fill(open: false, hovered: false, restsOnTile: true) != .clear)
    }
}
