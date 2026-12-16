import Foundation

/// The account's plan limits as last read, and when: the `luna` mod measures
/// them after a terminal session's turn (Claude Code's status line). Kept
/// across launches so the inspector is not empty until the next measure;
/// a Luna-run session's `rate_limit_event` keeps a window's reset current
/// and marks it full when Claude refuses.
struct PlanLimits: Codable, Equatable, Sendable {
    struct Window: Codable, Equatable, Sendable {
        var kind: String
        var percentUsed: Int
        var resetsAt: Date?
    }

    var windows: [Window] = []
    /// When the percentages were read; nil before the first measure.
    var measuredAt: Date? = nil

    init(windows: [Window] = [], measuredAt: Date? = nil) {
        self.windows = windows
        self.measuredAt = measuredAt
    }

    init(_ limits: [RateLimitWindow], measuredAt: Date) {
        windows = limits.map { Window(kind: $0.kind, percentUsed: $0.percentUsed, resetsAt: $0.resetsAt) }
        self.measuredAt = measuredAt
    }

    /// What the views draw: a window whose reset has passed is left out, since
    /// its percentage no longer says anything.
    func current(now: Date = Date()) -> [RateLimitWindow] {
        windows.filter { ($0.resetsAt ?? .distantFuture) > now }
            .map { RateLimitWindow(kind: $0.kind, percentUsed: $0.percentUsed, resetsAt: $0.resetsAt) }
    }

    /// A Luna-run session's `rate_limit_event`: the window's reset is the one
    /// it names, and a refusal means the window is full. A refusal for a
    /// window not read yet adds it; an allowed one changes nothing else.
    func applying(kind: String?, rejected: Bool, resetsAt: Date?) -> PlanLimits {
        guard let kind else { return self }
        var next = self
        if let i = next.windows.firstIndex(where: { $0.kind == kind }) {
            if let resetsAt { next.windows[i].resetsAt = resetsAt }
            if rejected { next.windows[i].percentUsed = 100 }
        } else if rejected {
            next.windows.append(Window(kind: kind, percentUsed: 100, resetsAt: resetsAt))
        }
        return next
    }

    /// "as of 14:02", or "as of Mon 14:02" for an older day.
    static func asOf(_ date: Date, now: Date = Date()) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)
        return Calendar.current.isDate(date, inSameDayAs: now)
            ? "as of \(time)" : "as of \(date.formatted(.dateTime.weekday(.abbreviated))) \(time)"
    }

    // MARK: - Kept across launches

    static let defaultsKey = "planLimits"

    static func load(from defaults: UserDefaults) -> PlanLimits? {
        defaults.data(forKey: defaultsKey).flatMap { try? JSONDecoder().decode(PlanLimits.self, from: $0) }
    }

    func save(to defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.defaultsKey) }
    }
}
