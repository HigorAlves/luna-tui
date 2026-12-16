import Foundation
import LunaCore
import Observation

/// Settings → Sessions → Start on this Mac's state on this Mac: the Defaults and each recipe's
/// engine (`HarnessSettings`), which · API keys are set up and their last
/// four characters (`HarnessKeyFacts`), and each key's spend this month
/// (`HarnessSpend`). All per Mac in defaults; the keys themselves only in
/// the Keychain.
///
/// One key per provider: Claude Code · API's key *is* the Assistant's
/// Anthropic key (`anthropic-api-key`), Codex · API's is its OpenAI key
/// (`openai-api-key`). Either pane edits it; both say so. A run uses it only
/// when its choice is · API (picked, or set as the default or fallback), and
/// PR 2 hands it to that CLI alone.
@MainActor
@Observable
final class HarnessSetup {
    static let shared = HarnessSetup(defaults: HookServer.isTestHost ? nil : .standard, keychain: .shared)

    private(set) var settings: HarnessSettings
    private(set) var keys: [AssistantProvider: HarnessKeyFacts]
    private(set) var spend: HarnessSpend
    /// Bumped whenever a key is saved or removed, from either pane: the
    /// Assistant's field reads the Keychain again.
    private(set) var keyRevision = 0
    /// Each subscription's usage limit, until when, as its CLI last said in
    /// a run Luna started (`AgentSessionStore`): in memory, so a relaunch
    /// asks again by trying. Claude's measured windows join it in `facts`.
    private(set) var limits: [AssistantProvider: Date] = [:]

    /// Nil writes nothing: the test host and previews.
    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private let keychain: KeychainStore

    @ObservationIgnored private let flags: FeatureFlags
    @ObservationIgnored private let signIn: AssistantSignIn
    @ObservationIgnored private let app: IslandState

    init(defaults: UserDefaults?, keychain: KeychainStore,
         flags: FeatureFlags = .shared, signIn: AssistantSignIn = .shared, app: IslandState = .shared) {
        self.defaults = defaults
        self.keychain = keychain
        self.flags = flags
        self.signIn = signIn
        self.app = app
        settings = HarnessSettings.load(from: defaults)
        spend = HarnessSpend.load(from: defaults)
        let kept = defaults.flatMap { Preference.harnessKeys.read(json: [String: HarnessKeyFacts].self, from: $0) } ?? [:]
        var facts: [AssistantProvider: HarnessKeyFacts] = [:]
        for (raw, f) in kept { if let p = AssistantProvider(rawValue: raw) { facts[p] = f } }
        keys = facts
        reconcile()
    }

    /// The Keychain is the truth: a key saved before this pane existed (the
    /// Assistant's) gets its facts once, and one removed elsewhere loses
    /// them. Read from `KeychainStore`'s memory, once, as Luna starts; after
    /// that every save and removal goes through here.
    private func reconcile() {
        var changed = false
        for p in AssistantProvider.allCases {
            let key = (keychain.get(p.keyItem) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if key.isEmpty, keys[p] != nil { keys[p] = nil; changed = true }
            if !key.isEmpty, keys[p] == nil { keys[p] = HarnessKeyFacts(key: key); changed = true }
        }
        if changed { saveKeys() }
    }

    // MARK: - What the pane and the menus read

    /// The providers with a key: the stored flag, never the secret.
    var keyed: Set<AssistantProvider> { Set(keys.keys) }

    func hasKey(_ provider: AssistantProvider) -> Bool { keys[provider] != nil }

    /// "sk-…4f2a", or nil with no key.
    func masked(_ provider: AssistantProvider) -> String? { keys[provider]?.masked }

    /// The facts as the live app has them: the CLIs' sign-in as last asked,
    /// the keys, FoundationModels' answer, this build.
    func facts(signIn: [AssistantProvider: AssistantSignIn.Status], apple: AppleAvailability,
               claudeWindows: [RateLimitWindow] = [], now: Date = Date()) -> HarnessFacts {
        var f = HarnessFacts(signIn: signIn, keys: keyed, apple: apple, runsCLIs: HarnessFacts.directBuild)
        f.apiBilling = flags.isOn(.billingAPI)
        f.limited = Self.limits(limits, claudeWindows: claudeWindows, now: now)
        return f
    }

    /// The limits in force: those heard from runs, and Claude's plan windows
    /// measured full (the mod's status line, a refused `rate_limit_event`).
    nonisolated static func limits(_ heard: [AssistantProvider: Date], claudeWindows: [RateLimitWindow], now: Date) -> [AssistantProvider: Date] {
        var out = heard.filter { $0.value > now }
        let full = claudeWindows.filter { $0.percentUsed >= 100 }.compactMap(\.resetsAt).filter { $0 > now }
        if let until = full.max() { out[.claude] = max(out[.claude] ?? until, until) }
        return out
    }

    /// The facts as the live app has them now: what Start decides on.
    func liveFacts(now: Date = Date()) -> HarnessFacts {
        facts(signIn: signIn.status, apple: LiveAssistantSystem().apple,
              claudeWindows: app.rateLimits, now: now)
    }

    func choices(facts: HarnessFacts, now: Date = Date()) -> HarnessChoices {
        HarnessChoices(settings: settings, facts: facts, spend: spend, now: now)
    }

    // MARK: - Changes

    func edit(_ change: (inout HarnessSettings) -> Void) {
        var s = settings
        change(&s)
        guard s != settings else { return }
        settings = s
        if let defaults, let data = try? JSONEncoder().encode(s) { defaults.set(data, forKey: Preference.harness.rawValue) }
    }

    /// Keeps a key in the Keychain (Luna's service, this Mac only) and its
    /// last four here. The same item the Assistant uses.
    func saveKey(_ key: String, for provider: AssistantProvider) {
        let value = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return removeKey(provider) }
        keychain.set(provider.keyItem, value: value)
        noteSaved(value, for: provider)
    }

    /// Takes the key out of the Keychain: the Assistant's too, as they are one.
    func removeKey(_ provider: AssistantProvider) {
        keychain.remove(provider.keyItem)
        noteRemoved(provider)
    }

    /// The Assistant pane saved a key itself: its facts follow.
    func noteSaved(_ key: String, for provider: AssistantProvider) {
        keys[provider] = HarnessKeyFacts(key: key, addedAt: Date())
        saveKeys()
        keyRevision += 1
    }

    func noteRemoved(_ provider: AssistantProvider) {
        keys[provider] = nil
        saveKeys()
        keyRevision += 1
    }

    /// A turn's cost on a · API key, as its CLI reported it.
    func addSpend(_ usd: Double, for provider: AssistantProvider, at now: Date = Date()) {
        spend.add(usd, for: provider, at: now)
        saveSpend()
    }

    /// A turn on a · API key ended: its cost goes on the key's month, and the
    /// 80, 90 or 100 % line it crossed comes back to be said, once.
    @discardableResult
    func recordTurn(_ usd: Double, for provider: AssistantProvider, at now: Date = Date()) -> PlanNudge? {
        spend.add(usd, for: provider, at: now)
        let limit = settings.limit(for: provider)
        var nudge: PlanNudge?
        if let alert = spend.alert(provider, limit: limit, at: now) {
            spend.mark(alert.key)
            let name = HarnessChoice(agent: provider == .codex ? .codex : .claudeCode).paying(.perToken).name
            let line = HarnessChoices.dollars(spend.spent(provider, at: now)) + " of " + HarnessChoices.dollars(limit)
            nudge = PlanNudge(kind: .budget,
                              text: alert.percent >= 100 ? "\(name) is resting until next month" : "\(name): \(alert.percent)% of its month",
                              detail: line, taskId: nil)
        }
        saveSpend()
        return nudge
    }

    /// A subscription said it reached its plan's usage limit. Without a time,
    /// an hour: the next Start after it tries again.
    func noteLimit(_ provider: AssistantProvider, until: Date?, now: Date = Date()) {
        limits[provider] = until.flatMap { $0 > now ? $0 : nil } ?? now.addingTimeInterval(3600)
    }

    /// A turn on that subscription ended well: whatever limit was heard has lifted.
    func clearLimit(_ provider: AssistantProvider) {
        if limits[provider] != nil { limits[provider] = nil }
    }

    /// The key for one run's spawn: refused while it rests at its monthly
    /// limit or isn't set up; read from the Keychain, held by no one here.
    func keyForRun(_ provider: AssistantProvider, now: Date = Date()) throws -> String {
        let choice = HarnessChoice(agent: provider == .codex ? .codex : .claudeCode).paying(.perToken)
        var facts = HarnessFacts(keys: keyed, runsCLIs: true)
        facts.apiBilling = flags.isOn(.billingAPI)
        facts.signIn[provider] = .signedIn(plan: "")
        let c = choices(facts: facts, now: now)
        if let line = HarnessStart.restingLine(choice, c) { throw HarnessCredentials.KeyRefused(message: line + ".") }
        let key = (keychain.get(provider.keyItem) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw HarnessCredentials.KeyRefused(message: "\(choice.name) has no key. Add one in Settings → Sessions → Start on this Mac.") }
        return key
    }

    private func saveSpend() {
        if let defaults, let data = try? JSONEncoder().encode(spend) { defaults.set(data, forKey: Preference.harnessSpend.rawValue) }
    }

    private func saveKeys() {
        guard let defaults else { return }
        let raw = Dictionary(uniqueKeysWithValues: keys.map { ($0.key.rawValue, $0.value) })
        if let data = try? JSONEncoder().encode(raw) { defaults.set(data, forKey: Preference.harnessKeys.rawValue) }
    }
}
