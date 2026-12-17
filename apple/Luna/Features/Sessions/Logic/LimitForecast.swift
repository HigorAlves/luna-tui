import Foundation

/// Where today's pace runs a plan limit out (NotchSessions2 "The list"): a
/// straight line through the last hour's measures, the oldest of them to the
/// newest. Measures come when a turn ends (the mod's `session.measure`, Codex's
/// `account/rateLimits/updated`), so the forecast is worked out again then and
/// never on a timer: the view reads it when it draws. Pure.
enum LimitForecast {
    struct Sample: Equatable, Sendable {
        let at: Date
        let percent: Int
    }

    struct Projection: Equatable {
        /// When the line reaches 100 %, if that is before the window resets.
        let outAt: Date?
        /// Where the line stands at the reset (or 100, if it runs out first): the hatched part ends there.
        let percentAtReset: Double
    }

    /// The pace is read over this long.
    nonisolated static let window: TimeInterval = 3600
    /// Measures closer together than this say nothing of a pace.
    nonisolated static let shortest: TimeInterval = 5 * 60

    /// A new measure kept with the others: a lower percentage than the last
    /// is a window that reset, and starts the line over; older than two
    /// windows is dropped.
    nonisolated static func keep(_ samples: [Sample], adding s: Sample) -> [Sample] {
        var out = samples
        if let last = out.last, s.percent < last.percent { out = [] }
        if let last = out.last, last.percent == s.percent, s.at.timeIntervalSince(last.at) < shortest { return out }
        out.append(s)
        return out.filter { s.at.timeIntervalSince($0.at) <= 2 * window }
    }

    /// The line, or nil when the last hour gives no pace (one measure, too
    /// close together, or nothing used since), when the newest measure is
    /// older than the hour it reads (the pace is history), when the window
    /// has already reset, or when the line ran out before now.
    nonisolated static func project(_ samples: [Sample], resetsAt: Date?, now: Date = Date()) -> Projection? {
        guard let newest = samples.last, now.timeIntervalSince(newest.at) <= window else { return nil }
        if let resetsAt, resetsAt <= now { return nil }
        // Where the line starts: the measure from an hour ago, or the oldest since.
        let hourAgo = newest.at.addingTimeInterval(-window)
        guard let oldest = samples.last(where: { $0.at <= hourAgo }) ?? samples.first else { return nil }
        let span = newest.at.timeIntervalSince(oldest.at)
        let rise = Double(newest.percent - oldest.percent)
        guard span >= shortest, rise > 0 else { return nil }
        let perSecond = rise / span
        let out = newest.at.addingTimeInterval(Double(100 - newest.percent) / perSecond)
        guard out > now else { return nil }
        guard let resetsAt else { return Projection(outAt: out, percentAtReset: 100) }
        if out < resetsAt { return Projection(outAt: out, percentAtReset: 100) }
        let atReset = Double(newest.percent) + perSecond * resetsAt.timeIntervalSince(newest.at)
        return Projection(outAt: nil, percentAtReset: min(100, max(Double(newest.percent), atReset)))
    }

    /// "At this pace: out at 15:10, resets 16:40", or nil when the window lasts.
    nonisolated static func warning(_ p: Projection?, resetsAt: Date?, format: (Date) -> String) -> String? {
        guard let out = p?.outAt else { return nil }
        guard let resetsAt else { return "At this pace: out at \(format(out))" }
        return "At this pace: out at \(format(out)), resets \(format(resetsAt))"
    }

    /// The right of a limit's row: "62%", "18% · lasts", "9% · resets 18:05".
    nonisolated static func detail(percent: Int, projection: Projection?, resetsAt: Date?, format: (Date) -> String) -> String {
        if projection?.outAt != nil { return "\(percent)%" }
        if projection != nil { return "\(percent)% · lasts" }
        guard let resetsAt else { return "\(percent)%" }
        return "\(percent)% · resets \(format(resetsAt))"
    }
}
