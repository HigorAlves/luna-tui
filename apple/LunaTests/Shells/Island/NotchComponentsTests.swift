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
    @Test func aClockOverEightyPercentWarns() {
        #expect(BoardClocks.Clock(kind: .waiting, elapsed: 52 * 60, limit: 3600).tone == .warn)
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

}
