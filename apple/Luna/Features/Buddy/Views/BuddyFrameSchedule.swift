import SwiftUI
import QuartzCore
import BuddyEngine

/// When the buddy's canvas redraws: as often as the engine says its picture
/// changes, and no more.
///
/// `.animation(minimumInterval:)` is not enough for this — it keeps the
/// display link running and still pays most of a frame at every refresh. A
/// drifting buddy gets a periodic beat instead, and a still one no entry at all
/// until the moment something is next due (a blink), so nothing runs in between.
struct BuddyFrameSchedule: TimelineSchedule {
    var demand: FrameDemand
    var paused: Bool

    func entries(from startDate: Date, mode: TimelineScheduleMode) -> AnyIterator<Date> {
        guard !paused else {
            var dates = CollectionOfOne(startDate).makeIterator()
            return AnyIterator { dates.next() }
        }
        switch demand {
        case .display:
            var frames = AnimationTimelineSchedule().entries(from: startDate, mode: mode).makeIterator()
            return AnyIterator { frames.next() }
        case .ambient(let interval):
            var beats = PeriodicTimelineSchedule(from: startDate, by: interval).entries(from: startDate, mode: mode).makeIterator()
            return AnyIterator { beats.next() }
        case .rest(let until):
            // Now, so the step that follows a change of schedule still runs;
            // then when the engine's clock reaches `until`; then every refresh
            // until that step changes the demand and this schedule is replaced.
            // The tail is load-bearing: a TimelineView does not deliver the
            // last entry of a schedule that ends, so a rest that ended on its
            // second entry never ended, and a buddy at rest never blinked again.
            let wait = max(1.0 / 60, until - CACurrentMediaTime())
            var index = -1
            return AnyIterator {
                index += 1
                return index == 0 ? startDate : startDate.addingTimeInterval(wait + Double(index - 1) / 60)
            }
        }
    }
}
