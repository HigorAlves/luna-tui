import Foundation
import LunaCore

/// Settings → Sessions → Start on this Mac's Defaults and each recipe's engine, per Mac in
/// defaults (`Preference.harness`, one JSON value): which choices are set up
/// differs from Mac to Mac, so none of this syncs. A field a later build adds
/// is read with its default.
struct HarnessSettings: Codable, Equatable, Sendable {
    /// What Start runs on until a project or a ticket picks another.
    var startOn: HarnessChoice = .claudeCode
    /// Where Start moves when `startOn`'s limit is reached or it's signed
    /// out; the ticket says it switched, and why. None by default: never a
    /// bill the user didn't set up.
    var fallback: HarnessChoice? = nil
    /// Each · API key's monthly amount in dollars, by `AssistantProvider`'s
    /// raw value: at it, the key rests until next month.
    var monthlyLimitUSD: [String: Double] = [:]
    /// The model each · API key runs, by provider; absent = the CLI's default.
    var keyModels: [String: String] = [:]
    /// Apple Intelligence as the engine of a ticket that looks big.
    var biggerTickets: BiggerTickets = .ask
    /// What "Ask" offers instead.
    var biggerTicketsOffer: HarnessChoice = .claudeCode
    /// A small "Apple" mark on the runs Apple Intelligence made.
    var sayOnTicket = true
    /// A recipe's engine, picked on this Mac, by `HarnessRecipe.id`. A recipe
    /// with none follows `startOn` (`HarnessChoices.recipeChoice`).
    var recipeEngines: [String: HarnessChoice] = [:]

    /// The study's default monthly limit.
    static let defaultMonthlyLimit: Double = 40

    /// What Apple Intelligence as the engine does with a ticket that looks big.
    enum BiggerTickets: String, Codable, CaseIterable, Sendable {
        /// Ask at Start, and offer `biggerTicketsOffer`.
        case ask
        /// Start on Apple anyway; the ticket notes that it looked big.
        case startAnyway
        /// Never look: every ticket starts on Apple as any other.
        case neverAsk
    }

    init() {}

    func limit(for provider: AssistantProvider) -> Double {
        monthlyLimitUSD[provider.rawValue] ?? Self.defaultMonthlyLimit
    }

    mutating func setLimit(_ usd: Double, for provider: AssistantProvider) {
        monthlyLimitUSD[provider.rawValue] = max(0, usd)
    }

    func model(for provider: AssistantProvider) -> String? {
        keyModels[provider.rawValue].flatMap { $0.isEmpty ? nil : $0 }
    }

    mutating func setModel(_ id: String?, for provider: AssistantProvider) {
        keyModels[provider.rawValue] = id.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// "Ask, and offer Claude Code", "Start anyway", "Never ask".
    nonisolated static func biggerTicketsLabel(_ mode: BiggerTickets, offer: HarnessChoice) -> String {
        switch mode {
        case .ask:         "Ask, and offer \(offer.name)"
        case .startAnyway: "Start anyway"
        case .neverAsk:    "Never ask"
        }
    }

    enum CodingKeys: String, CodingKey {
        case startOn, fallback, monthlyLimitUSD, keyModels, biggerTickets, biggerTicketsOffer, sayOnTicket, recipeEngines
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        startOn = c.choice(forKey: .startOn) ?? .claudeCode
        fallback = c.choice(forKey: .fallback)
        monthlyLimitUSD = (try? c.decodeIfPresent([String: Double].self, forKey: .monthlyLimitUSD)) ?? [:]
        keyModels = (try? c.decodeIfPresent([String: String].self, forKey: .keyModels)) ?? [:]
        biggerTickets = c.lenient(BiggerTickets.self, forKey: .biggerTickets) ?? .ask
        biggerTicketsOffer = c.choice(forKey: .biggerTicketsOffer) ?? .claudeCode
        sayOnTicket = (try? c.decodeIfPresent(Bool.self, forKey: .sayOnTicket)) ?? true
        // Read as words, so one recipe naming an engine a newer Luna added loses only itself.
        let engines = (try? c.decodeIfPresent([String: String].self, forKey: .recipeEngines)) ?? [:]
        recipeEngines = engines.compactMapValues(HarnessChoice.lenient)
    }

    static func load(from defaults: UserDefaults?) -> HarnessSettings {
        guard let defaults else { return HarnessSettings() }
        return Preference.harness.read(json: HarnessSettings.self, from: defaults) ?? HarnessSettings()
    }
}

/// What Luna keeps of a · API key outside the Keychain, per Mac in defaults
/// (`Preference.harnessKeys`): its last four characters, for "sk-…4f2a", and
/// that it is there. Never the key.
struct HarnessKeyFacts: Codable, Equatable, Sendable {
    var last4: String
    var addedAt: Date? = nil

    init(key: String, addedAt: Date? = nil) {
        last4 = String(key.trimmingCharacters(in: .whitespacesAndNewlines).suffix(4))
        self.addedAt = addedAt
    }

    init(last4: String, addedAt: Date? = nil) {
        self.last4 = last4
        self.addedAt = addedAt
    }

    /// "sk-…4f2a".
    var masked: String { Self.masked(last4: last4) }

    nonisolated static func masked(last4: String) -> String { "sk-…\(last4)" }
}

/// What each · API key spent this month, as each run's CLI reported it at a
/// turn's end (PR 2 adds to it; `BoardRun.spend` keeps the ticket's own),
/// per Mac in defaults (`Preference.harnessSpend`). A month is a calendar
/// month in the Mac's time zone; a new one starts at zero.
struct HarnessSpend: Codable, Equatable, Sendable {
    struct Month: Codable, Equatable, Sendable {
        /// "2026-11".
        var month: String
        var usd: Double
    }

    /// By `AssistantProvider`'s raw value.
    var byKey: [String: Month] = [:]
    /// The 80, 90 and 100 % lines already said, each once a month per key:
    /// "claude-2026-11-90". Absent in what an older build kept.
    var said: [String]? = nil

    init() {}

    /// "2026-11".
    nonisolated static func monthKey(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month], from: date)
        return String(format: "%04d-%02d", c.year ?? 0, c.month ?? 0)
    }

    /// The first moment of the month after `date`'s: when a resting key wakes.
    nonisolated static func nextMonth(after date: Date, calendar: Calendar = .current) -> Date {
        let start = calendar.dateInterval(of: .month, for: date)?.start ?? date
        return calendar.date(byAdding: .month, value: 1, to: start) ?? date
    }

    /// This month's spend; a month past counts for nothing.
    func spent(_ provider: AssistantProvider, at now: Date, calendar: Calendar = .current) -> Double {
        guard let m = byKey[provider.rawValue], m.month == Self.monthKey(now, calendar: calendar) else { return 0 }
        return m.usd
    }

    /// Adds a turn's cost; the first of a new month starts it over.
    mutating func add(_ usd: Double, for provider: AssistantProvider, at now: Date, calendar: Calendar = .current) {
        guard usd > 0, usd.isFinite else { return }
        let month = Self.monthKey(now, calendar: calendar)
        let before = byKey[provider.rawValue].flatMap { $0.month == month ? $0.usd : nil } ?? 0
        byKey[provider.rawValue] = Month(month: month, usd: before + usd)
    }

    /// At its limit the key rests: nothing new starts on it until next month.
    func rests(_ provider: AssistantProvider, limit: Double, at now: Date, calendar: Calendar = .current) -> Bool {
        spent(provider, at: now, calendar: calendar) >= limit
    }

    /// The line a key's spend has crossed and not yet said this month, as
    /// the board's budgets do: the highest of 100, 90 and 80 % reached, said
    /// once; nil when there is none new. `mark(_:)` keeps it said.
    func alert(_ provider: AssistantProvider, limit: Double, at now: Date, calendar: Calendar = .current) -> (key: String, percent: Int)? {
        guard limit > 0 else { return nil }
        let spent = spent(provider, at: now, calendar: calendar)
        let fraction = spent / limit
        let done = Set(said ?? [])
        for mark in [100, 90, 80] where fraction * 100 >= Double(mark) {
            let key = "\(provider.rawValue)-\(Self.monthKey(now, calendar: calendar))-\(mark)"
            return done.contains(key) ? nil : (key, min(100, Int((fraction * 100).rounded(.down))))
        }
        return nil
    }

    mutating func mark(_ key: String) {
        said = Array(((said ?? []) + [key]).suffix(60))
    }

    static func load(from defaults: UserDefaults?) -> HarnessSpend {
        guard let defaults else { return HarnessSpend() }
        return Preference.harnessSpend.read(json: HarnessSpend.self, from: defaults) ?? HarnessSpend()
    }
}
