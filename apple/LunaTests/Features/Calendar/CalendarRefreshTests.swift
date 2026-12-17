import Testing
import Foundation
import EventKit
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// `refresh()` used to read EventKit on the main thread: at launch, on every
/// store change and on every tab open. It fetches off the main actor now, and
/// publishes only what differs. The fetch and the permission are injected, so
/// nothing here touches EventKit or the user's calendar.
@MainActor
@Suite(.serialized, .tags(.serial))
struct CalendarRefreshTests {

    /// Stands in for EventKit: counts the fetches and says where they ran.
    final class Fetcher: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        private var onMain = false
        private var items: [CalendarEventItem]
        private var gate: DispatchSemaphore?

        init(_ items: [CalendarEventItem]) { self.items = items }

        func fetch(_ start: Date, _ end: Date) -> [CalendarEventItem] {
            let gate = lock.withLock { () -> DispatchSemaphore? in
                count += 1
                if Thread.isMainThread { onMain = true }
                defer { self.gate = nil }
                return self.gate
            }
            gate?.wait()
            return lock.withLock { items }
        }

        func nowReturns(_ items: [CalendarEventItem]) { lock.withLock { self.items = items } }
        /// The next fetch stays out until `gate` is signalled.
        func holdNextFetch(until gate: DispatchSemaphore) { lock.withLock { self.gate = gate } }
        var calls: Int { lock.withLock { count } }
        var ranOnMainThread: Bool { lock.withLock { onMain } }
    }

    private final class Told: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        func set() { lock.withLock { value = true } }
        var isSet: Bool { lock.withLock { value } }
    }

    private func event(_ id: String) -> CalendarEventItem {
        let start = Date(timeIntervalSince1970: 1_790_000_000)
        return CalendarEventItem(id: id, title: id, startDate: start, endDate: start.addingTimeInterval(3600),
                                 isAllDay: false, colorHex: nil)
    }

    private func makeService(_ fetcher: Fetcher, status: EKAuthorizationStatus = .fullAccess,
                             sleeper: ManualSleeper? = nil) -> CalendarService {
        let sleep: @MainActor (Duration) async -> Void = { duration in await sleeper?.sleep(duration) }
        return CalendarService(fetch: { fetcher.fetch($0, $1) }, authorization: { status }, sleep: sleep)
    }

    /// `IslandState` is shared with the app the tests run in: its calendar is
    /// put back the way it was found, and the app's own launch fetch is let
    /// finish first so it cannot land in the middle of a test.
    private func keepingCalendarState(_ body: () async -> Void) async {
        await CalendarService.shared.fetching?.value
        let state = IslandState.shared
        let saved = (state.calendarEvents, state.calendarAccess, state.calendarLoaded, state.calendarError)
        await body()
        (state.calendarEvents, state.calendarAccess, state.calendarLoaded, state.calendarError) = saved
    }

    @Test func aDayOutsideTheWindowIsReadOnceOffTheMainThreadAndOnlyWithAccess() async {
        await keepingCalendarState {
            let fetcher = Fetcher([event("past")])
            let service = makeService(fetcher)
            let day = Date().addingTimeInterval(-3 * 86400)
            IslandState.shared.calendarAccess = .denied
            #expect(await service.events(on: day).isEmpty && fetcher.calls == 0, "no access, no read")
            IslandState.shared.calendarAccess = .authorized
            #expect(await service.events(on: day).map(\.id) == ["past"])
            #expect(fetcher.calls == 1 && !fetcher.ranOnMainThread)
        }
        let now = Date()
        #expect(CalendarService.holds(now, today: now) && CalendarService.holds(now.addingTimeInterval(13 * 86400), today: now))
        #expect(!CalendarService.holds(now.addingTimeInterval(-86400), today: now) && !CalendarService.holds(now.addingTimeInterval(14 * 86400), today: now))
    }

    @Test func aRefreshFetchesOffTheMainThreadAndPublishesTheResult() async {
        await keepingCalendarState {
            let fetcher = Fetcher([event("a"), event("b")])
            let service = makeService(fetcher)
            IslandState.shared.calendarEvents = []
            IslandState.shared.calendarLoaded = false

            service.refresh()
            await service.fetching?.value

            #expect(fetcher.calls == 1)
            #expect(fetcher.ranOnMainThread == false)
            #expect(IslandState.shared.calendarEvents.map(\.id) == ["a", "b"])
            #expect(IslandState.shared.calendarLoaded)
            #expect(IslandState.shared.calendarError == nil)
        }
    }

    /// A sync or an edit posts `.EKEventStoreChanged` several times in a row.
    @Test func twoChangesInsideTheDebounceWindowCauseOneFetch() async {
        await keepingCalendarState {
            let fetcher = Fetcher([event("a")])
            let sleeper = ManualSleeper()
            let service = makeService(fetcher, sleeper: sleeper)

            service.storeChanged()
            service.storeChanged()
            await sleeper.untilWaiting(1)
            #expect(sleeper.asked.count == 2 && sleeper.waitingCount == 1, "the second change cancelled the first wait")
            #expect(fetcher.calls == 0, "nothing is fetched until the changes settle")

            sleeper.fire()
            await eventually("the settled changes fetch") { fetcher.calls >= 1 }
            await service.fetching?.value
            // A cancelled wait that still fetched would have asked for a second fetch by now.
            for _ in 0..<20 { await Task.yield() }
            await service.fetching?.value

            #expect(fetcher.calls == 1)
            #expect(IslandState.shared.calendarEvents.map(\.id) == ["a"])
        }
    }

    @Test func anIdenticalResultDoesNotNotifyObservers() async {
        await keepingCalendarState {
            let fetcher = Fetcher([event("a")])
            let service = makeService(fetcher)
            service.refresh()
            await service.fetching?.value

            let told = Told()
            let state = IslandState.shared
            withObservationTracking {
                _ = state.calendarEvents
                _ = state.calendarLoaded
                _ = state.calendarError
                _ = state.calendarAccess
            } onChange: { told.set() }

            service.refresh()
            await service.fetching?.value
            #expect(fetcher.calls == 2)
            #expect(told.isSet == false, "the same events must not invalidate the card")

            fetcher.nowReturns([event("a"), event("b")])
            service.refresh()
            await service.fetching?.value
            #expect(told.isSet, "new events still do")
            #expect(state.calendarEvents.map(\.id) == ["a", "b"])
        }
    }

    /// A refresh asked for while one is out is not dropped, and does not run
    /// beside it: it runs once, after.
    @Test func aRefreshDuringAFetchRunsOnceMoreAfterIt() async {
        await keepingCalendarState {
            let fetcher = Fetcher([event("a")])
            let gate = DispatchSemaphore(value: 0)
            fetcher.holdNextFetch(until: gate)
            let service = makeService(fetcher)

            service.refresh()
            await eventually("the fetch is out") { fetcher.calls == 1 }   // held there
            service.refresh()
            service.refresh()
            gate.signal()
            await service.fetching?.value

            #expect(fetcher.calls == 2)
            #expect(service.fetching == nil)
        }
    }

    @Test func withoutAccessNothingIsFetched() async {
        await keepingCalendarState {
            let fetcher = Fetcher([event("a")])
            let service = makeService(fetcher, status: .denied)
            IslandState.shared.calendarEvents = [event("stale")]
            IslandState.shared.calendarLoaded = true

            service.refresh()
            await service.fetching?.value

            #expect(fetcher.calls == 0)
            #expect(IslandState.shared.calendarAccess == .denied)
            #expect(IslandState.shared.calendarEvents.isEmpty)
            #expect(IslandState.shared.calendarLoaded == false)
        }
    }
}
