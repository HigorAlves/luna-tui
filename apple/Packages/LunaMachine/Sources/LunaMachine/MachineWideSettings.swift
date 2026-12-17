import Foundation

/// `settings/machine`'s values as Luna edits them (the projects contract): what applies to every project
/// without a restart. Kept as they came; the env's values were copied once as the first ones. Pure.
public struct MachineWideValues: Equatable, Sendable {
    public var values: [String: WireValue]
    public init(values: [String: WireValue]) { self.values = values }

    public var maxConcurrent: Int? {
        get { values["maxConcurrent"]?.int }
        set { values["maxConcurrent"] = newValue.map(WireValue.int) }
    }
    public var maxPerRepo: Int? {
        get { values["maxPerRepo"]?.int }
        set { values["maxPerRepo"] = newValue.map(WireValue.int) }
    }
    /// Nil: no limit per stage (sent as null, which the area keeps as "none").
    public var maxPerStage: Int? {
        get { values["maxPerStage"]?.int }
        set { values["maxPerStage"] = newValue.map(WireValue.int) ?? .null }
    }
    public var taskBudgetUsd: Double? {
        get { values["taskBudgetUsd"]?.number }
        set { values["taskBudgetUsd"] = newValue.map(Self.number) ?? .null }
    }
    public var dayBudgetUsd: Double? {
        get { values["dayBudgetUsd"]?.number }
        set { values["dayBudgetUsd"] = newValue.map(Self.number) ?? .null }
    }
    public var engineBudgets: [String: Double] {
        get { if case .object(let o)? = values["engineBudgets"] { o.compactMapValues(\.number) } else { [:] } }
        set { values["engineBudgets"] = .object(newValue.mapValues(Self.number)) }
    }

    public var githubPrsSeconds: Int? {
        get { inner("intervals", "githubPrsSeconds")?.int }
        set { setInner("intervals", "githubPrsSeconds", newValue.map(WireValue.int)) }
    }
    public var shipPollMinutes: Int? {
        get { inner("intervals", "shipPollMinutes")?.int }
        set { setInner("intervals", "shipPollMinutes", newValue.map(WireValue.int) ?? .null) }
    }
    public var graphMinutes: Int? {
        get { inner("intervals", "graphMinutes")?.int }
        set { setInner("intervals", "graphMinutes", newValue.map(WireValue.int)) }
    }

    public var intakeRepos: [String] {
        get { if case .array(let a)? = inner("issueIntake", "repos") { a.compactMap(\.string) } else { [] } }
        set { setInner("issueIntake", "repos", .array(newValue.map(WireValue.string))) }
    }
    public var intakeLabel: String? {
        get { inner("issueIntake", "label")?.string }
        set { setInner("issueIntake", "label", newValue.map(WireValue.string)) }
    }
    public var intakeEverySeconds: Int? {
        get { inner("issueIntake", "everySeconds")?.int }
        set { setInner("issueIntake", "everySeconds", newValue.map(WireValue.int)) }
    }

    public var runsDays: Int? {
        get { inner("retention", "runsDays")?.int }
        set { setInner("retention", "runsDays", newValue.map(WireValue.int)) }
    }
    public var worktreesDays: Int? {
        get { inner("retention", "worktreesDays")?.int }
        set { setInner("retention", "worktreesDays", newValue.map(WireValue.int)) }
    }

    /// "30m", "4h", "3d" or "off".
    public var slaGate: String? {
        get { inner("sla", "gate")?.string }
        set { setInner("sla", "gate", newValue.map(WireValue.string)) }
    }
    public var slaCycle: String? {
        get { inner("sla", "cycle")?.string }
        set { setInner("sla", "cycle", newValue.map(WireValue.string)) }
    }

    private func inner(_ section: String, _ key: String) -> WireValue? {
        guard case .object(let o)? = values[section] else { return nil }
        return o[key]
    }
    private mutating func setInner(_ section: String, _ key: String, _ value: WireValue?) {
        var o: [String: WireValue] = if case .object(let had)? = values[section] { had } else { [:] }
        o[key] = value
        values[section] = .object(o)
    }

    static func number(_ n: Double) -> WireValue { n.rounded() == n && abs(n) < 1e15 ? .int(Int(n)) : .double(n) }
}

/// `settings/planner`'s values (frozen by B3): the day, rollover and the rituals. Minutes are minutes after
/// midnight. Pure.
public struct PlannerValues: Equatable, Sendable {
    public var values: [String: WireValue]
    public init(values: [String: WireValue]) { self.values = values }

    public var timeZone: String {
        get { values["timeZone"]?.string ?? "UTC" }
        set { values["timeZone"] = .string(newValue) }
    }
    public var rollover: Bool { get { flag("rollover", true) } set { values["rollover"] = .bool(newValue) } }
    public var rollToTop: Bool { get { flag("rollToTop", false) } set { values["rollToTop"] = .bool(newValue) } }
    public var rollRecurring: Bool { get { flag("rollRecurring", false) } set { values["rollRecurring"] = .bool(newValue) } }
    public var rollLimitDays: Int { get { number("rollLimitDays", 14) } set { values["rollLimitDays"] = .int(newValue) } }
    public var workdayMinutes: Int { get { number("workdayMinutes", 360) } set { values["workdayMinutes"] = .int(newValue) } }
    public var snapMinutes: Int { get { number("snapMinutes", 15) } set { values["snapMinutes"] = .int(newValue) } }
    public var dayStartsAt: Int { get { number("dayStartsAt", 480) } set { values["dayStartsAt"] = .int(newValue) } }
    public var dayEndsAt: Int { get { number("dayEndsAt", 1140) } set { values["dayEndsAt"] = .int(newValue) } }
    public var rituals: Bool { get { flag("rituals", true) } set { values["rituals"] = .bool(newValue) } }
    public var planningAt: Int { get { number("planningAt", 540) } set { values["planningAt"] = .int(newValue) } }
    public var shutdownAt: Int { get { number("shutdownAt", 1080) } set { values["shutdownAt"] = .int(newValue) } }

    private func flag(_ key: String, _ fallback: Bool) -> Bool { values[key]?.bool ?? fallback }
    private func number(_ key: String, _ fallback: Int) -> Int { values[key]?.int ?? fallback }

    /// "09:00".
    public static func clock(_ minutes: Int) -> String { String(format: "%02d:%02d", (minutes / 60) % 24, minutes % 60) }
}
