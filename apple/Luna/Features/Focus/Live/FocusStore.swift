import Foundation

/// One day's focused work. Breaks are not recorded — the chart and the streak
/// are about time spent focusing, not time spent in the app.
struct FocusDay: Codable, Equatable, Sendable, Identifiable {
    /// `yyyy-MM-dd` in the user's own calendar, matching `UsageDay`'s shape so
    /// the two charts bucket the same way.
    var date: String
    var minutes: Double
    var sessions: Int

    var id: String { date }
}

/// Focus history by day: what the ring, the chart and the streak read. Built
/// from `FocusHistory`'s records; the `Codable` shape is `focus.json`'s, which
/// `LegacyImport` reads once.
struct FocusStore: Codable, Equatable, Sendable {
    /// Chronological, oldest first. Kept sorted on every write so the chart and
    /// the streak can both walk it backwards without re-sorting.
    var days: [FocusDay] = []

    init(days: [FocusDay] = []) {
        self.days = days
    }

    /// Sessions summed per day, whichever device recorded them.
    init(records: some Sequence<FocusSessionRecord>) {
        var byDay: [String: FocusDay] = [:]
        for r in records where r.minutes > 0 {
            byDay[r.day, default: FocusDay(date: r.day, minutes: 0, sessions: 0)].minutes += r.minutes
            byDay[r.day]?.sessions += r.count
        }
        days = byDay.values.sorted { $0.date < $1.date }
    }

    // MARK: - Day keys

    /// Shared formatter: building a `DateFormatter` per call showed up as the
    /// hot spot the one time this kind of code was profiled.
    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    static func dayString(from date: Date) -> String {
        dayFormatter.string(from: date)
    }

    static func date(from day: String) -> Date? {
        dayFormatter.date(from: day)
    }

    /// The day key `offset` days away from `day`, or `day` itself if it cannot
    /// be parsed.
    static func day(_ day: String, offsetBy offset: Int) -> String {
        guard let d = date(from: day),
              let moved = Calendar.current.date(byAdding: .day, value: offset, to: d)
        else { return day }
        return dayString(from: moved)
    }

    // MARK: - Recording

    /// Adds a completed focus session to `day`'s total.
    mutating func record(minutes: Double, on day: String = FocusStore.dayString(from: Date())) {
        guard minutes > 0 else { return }
        if let i = days.firstIndex(where: { $0.date == day }) {
            days[i].minutes += minutes
            days[i].sessions += 1
        } else {
            days.append(FocusDay(date: day, minutes: minutes, sessions: 1))
            days.sort { $0.date < $1.date }
        }
    }

    // MARK: - Streak

    /// Consecutive days of focused work, counted backwards.
    ///
    /// Starts at today when today has work, otherwise at yesterday — a streak
    /// must survive the hours before the first session of the day, or it would
    /// read zero every morning. It only breaks once a whole day passes with
    /// nothing recorded.
    func streak(asOf today: String = FocusStore.dayString(from: Date())) -> Int {
        let worked = Set(days.filter { $0.minutes > 0 }.map(\.date))
        guard !worked.isEmpty else { return 0 }

        var cursor = worked.contains(today) ? today : Self.day(today, offsetBy: -1)
        var count = 0
        while worked.contains(cursor) {
            count += 1
            cursor = Self.day(cursor, offsetBy: -1)
        }
        return count
    }

    // MARK: - Chart window

    /// Exactly seven entries, oldest first, ending on `today`.
    ///
    /// Days with no sessions are zero-filled rather than omitted: the chart
    /// needs a bar per weekday, and a gap would silently shift the labels.
    func lastSevenDays(asOf today: String = FocusStore.dayString(from: Date())) -> [FocusDay] {
        let index = Dictionary(days.map { ($0.date, $0) }, uniquingKeysWith: { _, b in b })
        return (0..<7).reversed().map { back in
            let key = Self.day(today, offsetBy: -back)
            return index[key] ?? FocusDay(date: key, minutes: 0, sessions: 0)
        }
    }

    func totalMinutes(in window: [FocusDay]) -> Double {
        window.reduce(0) { $0 + $1.minutes }
    }
}
