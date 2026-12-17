import AppKit
import EventKit
import Foundation

// MARK: - Models

enum CalendarAccessState: Equatable {
    case notDetermined
    case requesting
    case authorized
    case denied
    case restricted

    /// Whether asking again can still produce a system prompt. Once denied,
    /// only System Settings can change it, so the UI has to say so.
    var canRequest: Bool { self == .notDetermined }
}

struct CalendarEventItem: Identifiable, Equatable {
    let id: String
    let title: String
    let startDate: Date
    let endDate: Date
    let isAllDay: Bool
    /// The event's calendar colour, so the card can dot-code events the way
    /// Calendar.app does.
    let colorHex: String?
    /// A meeting link in the event's URL, location or notes: Join opens it.
    var joinURL: URL? = nil
    /// Its calendar's name: "Work".
    var calendarName: String? = nil
    /// Calendar can open the event's own page: false for one EventKit gave
    /// no identifier (`id` is made up), or one that repeats (its identifier
    /// opens the whole series). Open in Calendar opens Calendar then.
    var hasOwnPage = true

    var shortTime: String {
        isAllDay ? "ALL DAY" : startDate.formatted(date: .omitted, time: .shortened)
    }

    var isPast: Bool { endDate < Date() }
}

/// A day's worth of events, for the card's sectioned list.
struct CalendarDay: Identifiable, Equatable {
    let date: Date
    let events: [CalendarEventItem]
    var id: Date { date }
}

// MARK: - Service

/// Reads the user's calendar through EventKit.
///
/// Needs `com.apple.security.personal-information.calendars` plus the
/// `NSCalendars*UsageDescription` strings — without them a sandboxed build
/// does not get denied, it crashes on first access.
///
/// Follows the integration-poller convention: a shared instance that writes
/// into `IslandState`, so the pill and card read it the same way every other
/// integration does.
@MainActor
final class CalendarService {
    static let shared = CalendarService()

    /// How far ahead the card looks.
    nonisolated static let horizonDays = 14

    /// How long store changes are left to settle before one fetch: a sync or
    /// an edit posts `.EKEventStoreChanged` several times in a row.
    static let changeDebounce: TimeInterval = 0.5

    /// The events between two dates, already mapped. Called off the main
    /// actor: EventKit's fetch is synchronous and can take a while.
    typealias Fetch = @Sendable (_ start: Date, _ end: Date) -> [CalendarEventItem]

    /// Nil in a service built for a test, which never touches EventKit.
    private let store: EKEventStore?
    private let fetch: Fetch
    private let authorization: () -> EKAuthorizationStatus
    private let debounce: TimeInterval
    /// How the debounce waits: a test hands in its own.
    private let sleep: @MainActor (Duration) async -> Void
    private var storeObserver: NSObjectProtocol?
    private var activationObserver: NSObjectProtocol?
    private var started = false
    private var settling: Task<Void, Never>?
    /// The fetch in flight, if any: there is one at a time. Tests await it.
    private(set) var fetching: Task<Void, Never>?
    /// A refresh was asked for while a fetch was out: fetch once more after it.
    private var fetchAgain = false
    /// False for `shared` under the test host, which runs as Luna.app: it has
    /// no store, asks for no permission and fetches nothing, so the user's own
    /// calendar is never read and what a test put on `IslandState` stays there.
    private let live: Bool
    /// Where the events and the permission land.
    private let state: IslandState

    private init(state: IslandState = .shared) {
        self.state = state
        live = !HookServer.isTestHost
        guard live else {
            store = nil
            fetch = { _, _ in [] }
            authorization = { .notDetermined }
            debounce = Self.changeDebounce
            sleep = { try? await Task.sleep(for: $0) }
            return
        }
        // EventKit's own advice for its synchronous fetch is to call it from
        // a background thread, which Sendable checking cannot know.
        nonisolated(unsafe) let store = EKEventStore()
        self.store = store
        fetch = { start, end in
            Self.items(from: store.events(matching: store.predicateForEvents(withStart: start, end: end, calendars: nil)))
        }
        authorization = { EKEventStore.authorizationStatus(for: .event) }
        debounce = Self.changeDebounce
        sleep = { try? await Task.sleep(for: $0) }
    }

    /// A service over an injected fetch and permission, for tests.
    init(fetch: @escaping Fetch, authorization: @escaping () -> EKAuthorizationStatus,
         changeDebounce: TimeInterval = CalendarService.changeDebounce, state: IslandState = .shared,
         sleep: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }) {
        self.state = state
        live = true
        store = nil
        self.fetch = fetch
        self.authorization = authorization
        debounce = changeDebounce
        self.sleep = sleep
    }

    func start() {
        guard live, !started else { return }
        started = true

        refreshAuthorizationState()

        storeObserver = NotificationCenter.default.addObserver(
            forName: .EKEventStoreChanged, object: store, queue: .main
        ) { _ in
            Task { @MainActor [weak self] in self?.storeChanged() }
        }

        // Permission toggled in System Settings does not post .EKEventStoreChanged,
        // so re-check whenever the app comes back to the front.
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { _ in
            Task { @MainActor [weak self] in self?.refresh() }
        }

        if state.calendarAccess == .authorized { refresh() }
    }

    func requestAccess() {
        guard live else { return }
        guard state.calendarAccess.canRequest else {
            // Already denied — the system will not prompt again.
            openPrivacySettings()
            return
        }
        state.calendarAccess = .requesting

        // Bring the accessory app forward so the consent sheet cannot appear
        // behind whatever currently has focus.
        NSApp.activate()

        store?.requestFullAccessToEvents { [weak self] _, error in
            Task { @MainActor in
                guard let self else { return }
                if let error { self.state.calendarError = error.localizedDescription }
                self.refreshAuthorizationState()
                self.refresh()
            }
        }
    }

    func openPrivacySettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") else { return }
        NSWorkspace.shared.open(url)
    }

    /// The store changed. Waits for the burst to end, then refreshes once.
    func storeChanged() {
        settling?.cancel()
        settling = Task { [weak self, debounce, sleep] in
            await sleep(.seconds(debounce))
            guard !Task.isCancelled else { return }
            self?.refresh()
        }
    }

    /// Starts a fetch and returns: the events arrive on `IslandState` when it is
    /// done. The fetch used to run here, on the main thread, at launch, on
    /// every store change and on every tab open.
    func refresh() {
        guard live else { return }
        refreshAuthorizationState()
        guard state.calendarAccess == .authorized else {
            if !state.calendarEvents.isEmpty { state.calendarEvents = [] }
            if state.calendarLoaded { state.calendarLoaded = false }
            return
        }

        guard fetching == nil else {
            fetchAgain = true
            return
        }
        fetching = Task {
            repeat { await self.fetchOnce() } while self.fetchAgain
            self.fetching = nil
        }
    }

    private func fetchOnce() async {
        fetchAgain = false
        let start = Calendar.current.startOfDay(for: Date())
        let end = Calendar.current.date(byAdding: .day, value: Self.horizonDays, to: start)
            ?? start.addingTimeInterval(Double(Self.horizonDays) * 86_400)

        let fetch = self.fetch
        let items = await Task.detached(priority: .userInitiated) { fetch(start, end) }.value

        // Access can be taken away while a fetch is out; `refresh()` has
        // emptied the list by then.
        guard state.calendarAccess == .authorized else { return }
        // Only what differs is written, so a fetch that found nothing new
        // tells no observer.
        if state.calendarEvents != items { state.calendarEvents = items }
        if state.calendarError != nil { state.calendarError = nil }
        if !state.calendarLoaded { state.calendarLoaded = true }
    }

    /// One day's events, for a day outside the window `calendarEvents`
    /// holds (Today's week strip, a past day): read once when that day is
    /// shown, never watched. Empty without access.
    func events(on day: Date) async -> [CalendarEventItem] {
        guard live, state.calendarAccess == .authorized else { return [] }
        let start = Calendar.current.startOfDay(for: day)
        let end = Calendar.current.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
        let fetch = self.fetch
        return await Task.detached(priority: .userInitiated) { fetch(start, end) }.value
    }

    /// Whether a day falls in the window the live list holds: today and the
    /// next `horizonDays - 1`.
    nonisolated static func holds(_ day: Date, today: Date = Date(), calendar: Calendar = .current) -> Bool {
        let d = calendar.dateComponents([.day], from: calendar.startOfDay(for: today), to: calendar.startOfDay(for: day)).day ?? -1
        return (0..<horizonDays).contains(d)
    }

    private func refreshAuthorizationState() {
        let access: CalendarAccessState
        switch authorization() {
        case .notDetermined:        access = .notDetermined
        case .restricted:           access = .restricted
        case .denied, .writeOnly:   access = .denied
        case .fullAccess:           access = .authorized
        @unknown default:           access = .denied
        }
        // Don't clobber `.requesting` while the sheet is still up.
        if state.calendarAccess == .requesting && access == .notDetermined { return }
        if state.calendarAccess != access { state.calendarAccess = access }
    }

    // MARK: - Pure core (unit-testable without EventKit or permissions)

    nonisolated static func items(from events: [EKEvent]) -> [CalendarEventItem] {
        events
            .sorted { $0.startDate < $1.startDate }
            .map { event in
                CalendarEventItem(
                    id: event.eventIdentifier
                        ?? "\(event.title ?? "event")-\(event.startDate.timeIntervalSince1970)",
                    title: event.title?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
                        ?? "Untitled event",
                    startDate: event.startDate,
                    endDate: event.endDate,
                    isAllDay: event.isAllDay,
                    // EKCalendar.color is NSColor on macOS (CGColor on iOS).
                    colorHex: event.calendar?.color.map { Self.hex(from: $0.cgColor) },
                    joinURL: joinLink(url: event.url, location: event.location, notes: event.notes),
                    calendarName: event.calendar?.title.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
                    hasOwnPage: Self.hasOwnPage(identifier: event.eventIdentifier, repeats: event.hasRecurrenceRules)
                )
            }
    }

    /// The meeting link an event carries: its URL when it is one, else the
    /// first Zoom, Meet, Teams or Webex link in its location or notes. A link
    /// Outlook wrapped in Safe Links is read for the one inside.
    nonisolated static func joinLink(url: URL?, location: String?, notes: String?) -> URL? {
        func isMeeting(_ u: URL) -> Bool { provider(of: u) != nil }
        if let url = url.map(unwrapped), isMeeting(url) { return url }
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        for text in [location, notes].compactMap({ $0 }) {
            let found = detector?.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length)).compactMap(\.url) ?? []
            if let hit = found.map(unwrapped).first(where: isMeeting) { return hit }
        }
        return nil
    }

    /// The link inside an Outlook Safe Links one ("…safelinks.protection.outlook.com/?url=…"); any other as it is.
    nonisolated static func unwrapped(_ url: URL) -> URL {
        guard let host = url.host?.lowercased(), host == "safelinks.protection.outlook.com" || host.hasSuffix(".safelinks.protection.outlook.com"),
              let inner = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "url" })?.value,
              let link = URL(string: inner), link.scheme == "https" || link.scheme == "http" else { return url }
        return link
    }

    /// Who hosts a meeting link, in its own words: "Google Meet", "Zoom".
    nonisolated static func provider(of url: URL) -> String? {
        guard let host = url.host?.lowercased() else { return nil }
        let names = [("meet.google.com", "Google Meet"), ("zoom.us", "Zoom"), ("zoomgov.com", "Zoom"),
                     ("teams.microsoft.com", "Microsoft Teams"), ("teams.live.com", "Microsoft Teams"),
                     ("teams.cloud.microsoft", "Microsoft Teams"), ("webex.com", "Webex"), ("whereby.com", "Whereby"), ("around.co", "Around")]
        return names.first { host == $0.0 || host.hasSuffix("." + $0.0) }?.1
    }

    /// Whether Calendar can open an event's own page: it has an identifier
    /// of its own, and it does not repeat (`CalendarEventItem.hasOwnPage`).
    nonisolated static func hasOwnPage(identifier: String?, repeats: Bool) -> Bool {
        identifier != nil && !repeats
    }

    /// The event in Calendar: its own page there, by its identifier; nil
    /// when it has none Calendar can open.
    nonisolated static func calendarURL(for event: CalendarEventItem) -> URL? {
        guard event.hasOwnPage else { return nil }
        let id = event.id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? event.id
        return URL(string: "ical://ekevent/\(id)?method=show&options=more")
    }

    /// Join, from the user's click: a running focus is paused first (the line
    /// under Join says so), then the meeting link opens. An event with no
    /// link opens in Calendar instead.
    static func join(_ event: CalendarEventItem, engine: PomodoroEngine = .shared,
                     open: (URL) -> Void = { NSWorkspace.shared.open($0) }) {
        guard let url = event.joinURL else { openInCalendar(event, open: open); return }
        if joinPausesFocus(engine) { engine.pause() }
        open(url)
    }

    /// Whether Join would pause a focus: one is running, in its focus phase.
    static func joinPausesFocus(_ engine: PomodoroEngine) -> Bool {
        engine.isRunning && engine.phase == .focus
    }

    /// Open in Calendar, from the user's click; Calendar itself when the event
    /// cannot be named.
    static func openInCalendar(_ event: CalendarEventItem, open: (URL) -> Void = { NSWorkspace.shared.open($0) }) {
        if let url = calendarURL(for: event) { open(url) }
        else if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.iCal") { open(app) }
    }

    /// Groups events into days, dropping days with nothing in them. All-day
    /// events sort before timed ones within a day.
    nonisolated static func groupedByDay(_ events: [CalendarEventItem],
                                         calendar: Calendar = .current) -> [CalendarDay] {
        Dictionary(grouping: events) { calendar.startOfDay(for: $0.startDate) }
            .map { date, dayEvents in
                CalendarDay(
                    date: date,
                    events: dayEvents.sorted {
                        if $0.isAllDay != $1.isAllDay { return $0.isAllDay }
                        return $0.startDate < $1.startDate
                    }
                )
            }
            .sorted { $0.date < $1.date }
    }

    /// Everything still to come, oldest first.
    ///
    /// EventKit's predicate matches events that *overlap* the window, so a
    /// query starting at midnight returns last night's event that ran past
    /// it. Those are finished as far as the user is concerned, and they were
    /// landing at the top of the list under yesterday's date.
    nonisolated static func upcoming(_ events: [CalendarEventItem],
                                     now: Date = Date()) -> [CalendarEventItem] {
        events.filter { $0.endDate > now }.sorted { $0.startDate < $1.startDate }
    }

    // MARK: - The Calendar tab (docs/design/island/island-redesign.html)

    /// The next timed event, running or to come. All-day events never take
    /// it: a birthday is not "now".
    nonisolated static func hero(in events: [CalendarEventItem], now: Date = Date()) -> CalendarEventItem? {
        upcoming(events.filter { !$0.isAllDay }, now: now).first
    }

    /// Timed events still to start, or begun within `grace`, soonest first. A
    /// long block already well under way is not "coming up": it would keep
    /// the closed island on "Now" all day.
    nonisolated static func comingUp(_ events: [CalendarEventItem], now: Date = Date(),
                                     grace: TimeInterval = 10 * 60) -> [CalendarEventItem] {
        events.filter { !$0.isAllDay && $0.endDate > now && $0.startDate >= now.addingTimeInterval(-grace) }
            .sorted { $0.startDate < $1.startDate }
    }

    /// How far a running event has got, 0 to 1; nil when it is not running.
    nonisolated static func progress(of event: CalendarEventItem, now: Date = Date()) -> Double? {
        guard isInProgress(event, now: now) else { return nil }
        return now.timeIntervalSince(event.startDate) / event.endDate.timeIntervalSince(event.startDate)
    }

    /// Within ten minutes of starting.
    nonisolated static func isSoon(_ event: CalendarEventItem, now: Date = Date()) -> Bool {
        let lead = event.startDate.timeIntervalSince(now)
        return lead > 0 && lead <= 10 * 60
    }

    /// Today as a strip: the hours it spans, each timed event as a fraction
    /// of it, and where now falls.
    struct Timeline: Equatable {
        struct Block: Equatable { let start: Double; let end: Double; let colorHex: String? }
        let startHour: Int
        let endHour: Int
        let blocks: [Block]
        let now: Double?
    }

    nonisolated static func timeline(of events: [CalendarEventItem], now: Date = Date(),
                                     calendar: Calendar = .current) -> Timeline {
        let day = calendar.startOfDay(for: now)
        let today = events.filter { !$0.isAllDay && calendar.isDate($0.startDate, inSameDayAs: now) }
        let hours = { (d: Date) in d.timeIntervalSince(day) / 3600 }
        let first = today.map { Int(hours($0.startDate).rounded(.down)) }.min() ?? 9
        let last = today.map { Int(min(24, hours($0.endDate)).rounded(.up)) }.max() ?? 18
        let start = min(9, first), end = max(18, last), span = Double(end - start)
        let blocks = today.sorted { $0.startDate < $1.startDate }.map {
            Timeline.Block(start: (hours($0.startDate) - Double(start)) / span,
                           end: (min(24, hours($0.endDate)) - Double(start)) / span, colorHex: $0.colorHex)
        }
        let n = (hours(now) - Double(start)) / span
        return Timeline(startHour: start, endHour: end, blocks: blocks, now: (0...1).contains(n) ? n : nil)
    }

    /// What follows the hero: the next two timed events today, or tomorrow's
    /// first when today has nothing more.
    nonisolated static func following(_ hero: CalendarEventItem?, in events: [CalendarEventItem], now: Date = Date(),
                                      calendar: Calendar = .current) -> [CalendarEventItem] {
        let rest = upcoming(events.filter { !$0.isAllDay && $0.id != hero?.id }, now: now)
        let today = rest.filter { calendar.isDate($0.startDate, inSameDayAs: now) }
        if !today.isEmpty { return Array(today.prefix(2)) }
        return rest.first.map { [$0] } ?? []
    }

    /// Whether the event is happening right now.
    nonisolated static func isInProgress(_ event: CalendarEventItem, now: Date = Date()) -> Bool {
        event.startDate <= now && event.endDate > now
    }

    /// Short countdown for the hero row: "Now", "in 12 min", "in 3 h",
    /// then a weekday once it is far enough out that a countdown stops helping.
    nonisolated static func countdown(to event: CalendarEventItem,
                                      now: Date = Date(),
                                      calendar: Calendar = .current) -> String {
        if isInProgress(event, now: now) { return "Now" }
        let seconds = event.startDate.timeIntervalSince(now)
        if seconds < 60 { return "in <1 min" }
        // Rounded, not truncated: an event 11 minutes 59 seconds out reads
        // "in 12 min", and the label does not flicker a minute low the instant
        // it is computed.
        if seconds < 3600 { return "in \(Int((seconds / 60).rounded())) min" }
        // Against `now`, not the wall clock, so a given `now` decides every branch.
        if calendar.isDate(event.startDate, inSameDayAs: now) {
            let hours = Int((seconds / 3600).rounded(.down))
            return "in \(hours) h"
        }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(event.startDate, inSameDayAs: tomorrow) { return "Tomorrow" }
        return event.startDate.formatted(.dateTime.weekday(.abbreviated))
    }

    /// The next event that has not finished yet.
    nonisolated static func nextEvent(in events: [CalendarEventItem],
                                      now: Date = Date()) -> CalendarEventItem? {
        events
            .filter { $0.endDate >= now }
            .min { $0.startDate < $1.startDate }
    }

    nonisolated static func hasEvent(on date: Date,
                                     in events: [CalendarEventItem],
                                     calendar: Calendar = .current) -> Bool {
        events.contains { calendar.isDate($0.startDate, inSameDayAs: date) }
    }

    nonisolated static func hex(from color: CGColor) -> String {
        guard let c = color.components, c.count >= 3 else { return "#8C8C8C" }
        return String(format: "#%02X%02X%02X",
                      Int((c[0] * 255).rounded()),
                      Int((c[1] * 255).rounded()),
                      Int((c[2] * 255).rounded()))
    }
}

private extension String {
    nonisolated var nilIfEmpty: String? { isEmpty ? nil : self }
}
