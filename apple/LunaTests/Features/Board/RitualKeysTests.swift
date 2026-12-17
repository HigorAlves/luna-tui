import Testing
import SwiftUI
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// A ritual's keys and the timeline's stretch: ⌘↩ and esc are the ritual's
/// own (taken while it has the keys, never through a window-wide shortcut),
/// and a block never stretches past midnight.
struct RitualKeysTests {
    @Test func onlyCommandReturnAndEscapeAreTheRituals() {
        #expect(RitualView<EmptyView>.key(.return, command: true) == .next)
        #expect(RitualView<EmptyView>.key(.escape, command: false) == .leave)
        #expect(RitualView<EmptyView>.key(.return, command: false) == nil, "⏎ alone is not the ritual's")
        #expect(RitualView<EmptyView>.key("p", command: true) == nil)
    }

    @Test func aStretchedBlockStaysOnTheGridAndEndsByMidnight() {
        let hour = TimeboxRail.hourHeight
        #expect(TimeboxRail.stretched(minutes: 60, by: hour / 2, start: 10 * 60, snap: 15) == 90)
        #expect(TimeboxRail.stretched(minutes: 60, by: hour * 5, start: 23 * 60, snap: 15) == 60, "23:00 stretches to midnight, no further")
        #expect(TimeboxRail.stretched(minutes: 60, by: -hour * 3, start: 10 * 60, snap: 15) == 15, "never under one step")
    }

    @Test func allToTomorrowMovesOnlyWhatIsStillOnToday() {
        let today = "2026-10-30"
        func t(_ day: String?, done: Bool = false) -> BoardTask {
            var t = BoardTask(number: 0, title: "", columnId: BoardStage.intake.rawValue, order: 0)
            t.day = day
            if done { t.completedAt = Date() }
            return t
        }
        let rows = [t(today), t("2026-10-31"), t(nil), t("2026-10-29"), t(today, done: true)]
        #expect(RitualView<EmptyView>.stillOnDay(rows, day: today) == [rows[0].id, rows[3].id])
    }
}
