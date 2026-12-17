import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// What Settings → Board offers and the store keeps: planning before noon,
/// shutdown after it, the timebox's end after its start, a workday on its
/// 15-minute grid, no negative budget.
@MainActor
struct BoardSettingsRulesTests {
    @Test func theWorkdayStepsByAQuarterHourFromOffToSixteenHours() {
        #expect(BoardSettings.workday(0, steppingUp: true) == 60, "off, then an hour")
        #expect(BoardSettings.workday(60, steppingUp: false) == 0, "an hour, then off")
        #expect(BoardSettings.workday(0, steppingUp: false) == 0)
        #expect(BoardSettings.workday(360, steppingUp: true) == 375)
        #expect(BoardSettings.workday(360, steppingUp: false) == 345)
        #expect(BoardSettings.workday(435, steppingUp: true) == 450, "what the ritual's raise writes steps on")
        #expect(BoardSettings.workday(437, steppingUp: true) == 450, "off the grid steps onto it")
        #expect(BoardSettings.workday(437, steppingUp: false) == 435)
        #expect(BoardSettings.workday(960, steppingUp: true) == 960, "sixteen hours at most")
    }

    @Test func aWorkdayIsKeptOnTheGrid() {
        #expect(BoardSettings.workday(0) == 0)
        #expect(BoardSettings.workday(-30) == 0)
        #expect(BoardSettings.workday(435) == 435)
        #expect(BoardSettings.workday(600) == 600)
        #expect(BoardSettings.workday(442) == 435)
        #expect(BoardSettings.workday(20) == 60)
        #expect(BoardSettings.workday(2000) == 960)
    }

    @Test func ritualHoursAreKeptEitherSideOfNoon() {
        var s = BoardSettings()
        s.planningAt = 13 * 60
        s.shutdownAt = 11 * 60
        let kept = s.clamped()
        #expect(kept.planningAt == 12 * 60 - 1, "planning is before noon")
        #expect(kept.shutdownAt == 12 * 60, "shutdown from noon on")
        #expect(kept.planningAt < kept.shutdownAt)
        #expect(BoardSettings().clamped() == BoardSettings(), "the defaults are allowed")
    }

    @Test func theTimeboxDayEndsAfterItStarts() {
        var s = BoardSettings()
        s.dayStartsAt = 20 * 60
        s.dayEndsAt = 8 * 60
        let kept = s.clamped()
        #expect(kept.dayStartsAt == 20 * 60)
        #expect(kept.dayEndsAt == 21 * 60, "an hour long at least")
        s.dayStartsAt = 23 * 60 + 30
        #expect(s.clamped().dayStartsAt == 22 * 60 + 59)
        #expect(s.clamped().dayEndsAt == 23 * 60 + 59)
        #expect(BoardSettings.dayEndRange(start: 9 * 60) == 600...1439)
    }

    @Test func theStoreKeepsOnlyWhatTheRulesAllow() throws {
        let store = BoardStore(folders: ProjectFolders(defaults: nil))
        var s = store.board.settings
        s.planningAt = 13 * 60; s.workdayMinutes = 437; s.dayStartsAt = 20 * 60; s.dayEndsAt = 8 * 60
        store.setSettings(s)
        #expect(store.board.settings.planningAt == 719)
        #expect(store.board.settings.workdayMinutes == 435)
        #expect(store.board.settings.dayEndsAt > store.board.settings.dayStartsAt)
    }
}
