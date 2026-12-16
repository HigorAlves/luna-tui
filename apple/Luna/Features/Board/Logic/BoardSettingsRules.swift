import Foundation

/// What a board's settings may be: Settings → Board offers only these, and
/// `BoardStore.setSettings` keeps only these, whoever writes (the planning
/// ritual raises the workday, for one).
///
/// - Planning is before noon: `Rituals` offers and prompts it only then, so
///   an hour past it would have the clock fire for nothing.
/// - Shutdown is from noon on, so it always comes after planning.
/// - The timebox's day is an hour long at least, its end after its start.
/// - The workday is off, or 1 to 16 hours on a 15-minute grid.
extension BoardSettings {
    static let noon = 12 * 60
    static let lastMinute = 24 * 60 - 1
    /// The timebox's shortest day.
    static let shortestDay = 60
    static let workdayStep = 15
    static let workdayRange = 60...(16 * 60)

    static let planningRange = 0...(noon - 1)
    static let shutdownRange = noon...lastMinute
    static let dayStartRange = 0...(lastMinute - shortestDay)

    /// Where the timebox's day may end once it starts at `start`.
    static func dayEndRange(start: Int) -> ClosedRange<Int> {
        let start = clamp(start, to: dayStartRange)
        return (start + shortestDay)...lastMinute
    }

    /// A workday as it is kept: 0 (off), or inside the range on the grid.
    static func workday(_ minutes: Int) -> Int {
        guard minutes > 0 else { return 0 }
        let snapped = Int((Double(minutes) / Double(workdayStep)).rounded()) * workdayStep
        return clamp(snapped, to: workdayRange)
    }

    /// One press of the workday's − or +: the next grid step, off below an
    /// hour, the hour above off. A value off the grid (from an older build)
    /// steps to the grid.
    static func workday(_ minutes: Int, steppingUp up: Bool) -> Int {
        if up {
            guard minutes >= workdayRange.lowerBound else { return workdayRange.lowerBound }
            return min(workdayRange.upperBound, (minutes / workdayStep + 1) * workdayStep)
        }
        guard minutes > workdayRange.lowerBound else { return 0 }
        return min(workdayRange.upperBound, max(workdayRange.lowerBound, (minutes - 1) / workdayStep * workdayStep))
    }

    /// These settings with every rule above kept: a value outside is moved
    /// to the nearest one allowed.
    func clamped() -> BoardSettings {
        var s = self
        s.workdayMinutes = Self.workday(workdayMinutes)
        s.planningAt = Self.clamp(planningAt, to: Self.planningRange)
        s.shutdownAt = Self.clamp(shutdownAt, to: Self.shutdownRange)
        s.dayStartsAt = Self.clamp(dayStartsAt, to: Self.dayStartRange)
        s.dayEndsAt = Self.clamp(dayEndsAt, to: Self.dayEndRange(start: s.dayStartsAt))
        return s
    }

    static func clamp(_ value: Int, to range: ClosedRange<Int>) -> Int {
        min(range.upperBound, max(range.lowerBound, value))
    }
}
