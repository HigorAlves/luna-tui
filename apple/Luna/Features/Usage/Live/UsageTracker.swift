import Foundation
import Synchronization

// MARK: - Model

/// Token counts for one model on one day.
///
/// Cache tiers are kept apart because they are priced very differently: a
/// cache read is a fraction of base input, a 1-hour cache write is a multiple
/// of it. Collapsing them into one "input" number would make the cost estimate
/// meaningless for exactly the long sessions people want to measure.
struct TokenCounts: Codable, Equatable {
    var input: Int = 0
    var output: Int = 0
    var cacheWrite5m: Int = 0
    var cacheWrite1h: Int = 0
    var cacheRead: Int = 0

    var total: Int { input + output + cacheWrite5m + cacheWrite1h + cacheRead }

    static func + (a: TokenCounts, b: TokenCounts) -> TokenCounts {
        TokenCounts(input: a.input + b.input,
                    output: a.output + b.output,
                    cacheWrite5m: a.cacheWrite5m + b.cacheWrite5m,
                    cacheWrite1h: a.cacheWrite1h + b.cacheWrite1h,
                    cacheRead: a.cacheRead + b.cacheRead)
    }
}

/// Price per million tokens, in USD.
///
/// **These are estimates and must be checked against current published
/// pricing.** They are deliberately in one table so they can be corrected in a
/// single place, and every figure derived from them is labelled "estimated" in
/// the UI. Token counts themselves come from Claude Code's own transcripts and
/// are exact — only the money is an approximation.
struct ModelRate: Equatable {
    let input: Double
    let output: Double
    let cacheWrite5m: Double
    let cacheWrite1h: Double
    let cacheRead: Double

    /// The usual shape: a 5-minute cache write costs 1.25x base input, a
    /// 1-hour write 2x, and a read 0.1x.
    static func standard(input: Double, output: Double) -> ModelRate {
        ModelRate(input: input, output: output,
                  cacheWrite5m: input * 1.25,
                  cacheWrite1h: input * 2.0,
                  cacheRead: input * 0.1)
    }
}

/// One assistant message's usage, as read from a transcript line.
struct UsageRecord: Equatable {
    var day: String
    var model: String
    var project: String
    var counts: TokenCounts
    /// The local hour it was written, 0–23.
    var hour: Int = 0
}

struct UsageDay: Codable, Equatable, Identifiable {
    /// `yyyy-MM-dd` in the user's calendar.
    let date: String
    var byModel: [String: TokenCounts]
    /// Estimated spend per project. Costed at parse time, while the model that
    /// produced each record is still known — a project can span models, so
    /// apportioning afterwards would be guesswork.
    var costByProject: [String: Double] = [:]
    /// Assistant responses per local hour, 24 slots. Optional so history
    /// written before it was kept still decodes.
    var responsesByHour: [Int]? = nil
    var id: String { date }

    var responses: Int { responsesByHour?.reduce(0, +) ?? 0 }

    var totals: TokenCounts {
        byModel.values.reduce(TokenCounts()) { $0 + $1 }
    }

    var cost: Double { costByProject.values.reduce(0, +) }
}

/// Which tool a model belongs to: Claude's models, or Codex's (OpenAI's).
enum UsageTool: String, CaseIterable, Sendable {
    case claude, codex

    init(model: String) { self = model.lowercased().hasPrefix("claude") ? .claude : .codex }

    var title: String { self == .claude ? "Claude" : "Codex" }
}

/// What a Codex rollout said before its tokens: the turn's model and folder.
/// Kept per file across scans, since a scan can stop between the two.
struct CodexUsageContext: Codable, Equatable {
    var model = "codex"
    var project = "Session"
    var lastResponse: String?
}

// MARK: - Tracker

/// Daily token and estimated-cost history, read from Claude Code's own
/// transcripts in `~/.claude/projects` and Codex's rollouts in
/// `~/.codex/sessions`, plus the chat's own API calls.
///
/// Nothing is sent anywhere: this reads files Claude Code already wrote to
/// disk. Scanning is incremental — each file is remembered by byte offset, so
/// a growing transcript is only ever read forward.
final class UsageTracker: @unchecked Sendable {
    /// Still under the test host, which runs as Luna.app: it would walk the
    /// user's real `~/.claude/projects` and rewrite their real `usage.json`,
    /// at launch and again at every `Stop` a test sends.
    static let shared = UsageTracker(codexSessions: UsageTracker.codexHome.appendingPathComponent("sessions"),
                                     live: !HookServer.isTestHost)

    /// Where Codex keeps its files: `CODEX_HOME`, else `~/.codex`.
    static var codexHome: URL {
        ProcessInfo.processInfo.environment["CODEX_HOME"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
    }

    /// The project the chat's own API calls are counted under.
    static let chatProject = "Chat (API key)"

    static let historyDays = 30

    private let queue = DispatchQueue(label: "dev.higoralves.Luna.usage", qos: .utility)
    private var timer: DispatchSourceTimer?

    /// Claude Code's transcripts, Codex's rollouts and the history kept of
    /// them. Tests point them at a temporary directory.
    private let projects: URL
    private let codexSessions: URL?
    private let storeURL: URL
    /// New bytes are read this many at a time: a first scan meets transcripts
    /// of tens of megabytes.
    private let chunkBytes: Int
    /// Where a new or changed history goes.
    private let publish: @Sendable ([UsageDay]) -> Void
    /// False for a tracker that never scans (`shared`, under the test host).
    private let live: Bool

    init(projects: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects"),
         codexSessions: URL? = nil,
         storeURL: URL = UsageStore.url,
         chunkBytes: Int = 1 << 20,
         publish: (@Sendable ([UsageDay]) -> Void)? = nil,
         state: IslandState? = nil,
         live: Bool = true) {
        self.projects = projects
        self.codexSessions = codexSessions
        self.storeURL = storeURL
        self.chunkBytes = max(1, chunkBytes)
        self.publish = publish ?? { days in
            Task { @MainActor in
                let target = state ?? IslandState.shared
                target.usageDays = days
                target.usageLoaded = true
            }
        }
        self.live = live
    }

    // MARK: Rates

    /// Longest matching prefix wins, so `claude-opus-5-20260101` resolves to
    /// the `claude-opus-5` entry without needing every dated variant listed.
    static let rates: [String: ModelRate] = [
        "claude-opus":   .standard(input: 15, output: 75),
        "claude-sonnet": .standard(input: 3,  output: 15),
        "claude-haiku":  .standard(input: 0.80, output: 4),
        // OpenAI's: a cached read is a tenth of input, as above; no cache writes.
        "gpt":           .standard(input: 1.25, output: 10),
        "o":             .standard(input: 2, output: 8),
        "codex":         .standard(input: 1.25, output: 10),
    ]
    static let fallbackRate = ModelRate.standard(input: 3, output: 15)

    static func rate(forModel model: String) -> ModelRate {
        let m = model.lowercased()
        let hit = rates
            .filter { m.hasPrefix($0.key) }
            .max { $0.key.count < $1.key.count }
        return hit?.value ?? fallbackRate
    }

    static func cost(_ counts: TokenCounts, rate: ModelRate) -> Double {
        let perToken = 1_000_000.0
        return Double(counts.input)        / perToken * rate.input
             + Double(counts.output)       / perToken * rate.output
             + Double(counts.cacheWrite5m) / perToken * rate.cacheWrite5m
             + Double(counts.cacheWrite1h) / perToken * rate.cacheWrite1h
             + Double(counts.cacheRead)    / perToken * rate.cacheRead
    }

    static func cost(of day: UsageDay) -> Double {
        // Prefer the per-project figures when present; fall back to the model
        // totals so histories written before projects were tracked still cost.
        if !day.costByProject.isEmpty { return day.cost }
        return day.byModel.reduce(0) { $0 + cost($1.value, rate: rate(forModel: $1.key)) }
    }

    /// Projects seen across the given days, busiest first — the chart's legend
    /// and stacking order.
    static func projects(in days: [UsageDay]) -> [String] {
        var totals: [String: Double] = [:]
        for day in days {
            for (project, spend) in day.costByProject { totals[project, default: 0] += spend }
        }
        return totals.sorted { $0.value > $1.value }.map(\.key)
    }

    // MARK: Parsing (pure)

    /// Pulls one assistant message's usage out of a transcript line.
    ///
    /// Returns nil for everything else — user turns, tool results, malformed
    /// lines — so a transcript can be streamed through this without filtering.
    static func parseLine(_ line: String) -> UsageRecord? {
        parse(line)?.entry
    }

    /// The usage records in a chunk of transcript, each message counted once.
    ///
    /// Claude Code writes one line per content block of a reply, and every one
    /// of them carries the whole message's usage. Lines of one message are
    /// adjacent, so remembering the last id — across scans too, since a scan
    /// can stop between two of them — is enough.
    static func records(in text: String, lastMessageId: inout String?)
        -> [UsageRecord] {
        var out: [UsageRecord] = []
        for line in text.split(separator: "\n") {
            guard let parsed = parse(String(line)) else { continue }
            if let id = parsed.id {
                if id == lastMessageId { continue }
                lastMessageId = id
            }
            out.append(parsed.entry)
        }
        return out
    }

    private static func parse(_ line: String)
        -> (entry: UsageRecord, id: String?)? {
        guard let data = line.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let message = root["message"] as? [String: Any],
              let usage = message["usage"] as? [String: Any],
              let model = message["model"] as? String,
              let timestamp = root["timestamp"] as? String,
              let day = dayString(fromISO: timestamp)
        else { return nil }

        let creation = usage["cache_creation"] as? [String: Any] ?? [:]
        let write5m = creation["ephemeral_5m_input_tokens"] as? Int
        let write1h = creation["ephemeral_1h_input_tokens"] as? Int
        // Older transcripts only carry the flat total; treat it as a 5m write
        // rather than dropping it.
        let flatWrite = usage["cache_creation_input_tokens"] as? Int ?? 0

        var counts = TokenCounts(
            input: usage["input_tokens"] as? Int ?? 0,
            output: usage["output_tokens"] as? Int ?? 0,
            cacheWrite5m: write5m ?? 0,
            cacheWrite1h: write1h ?? 0,
            cacheRead: usage["cache_read_input_tokens"] as? Int ?? 0
        )
        if write5m == nil && write1h == nil { counts.cacheWrite5m = flatWrite }

        guard counts.total > 0 else { return nil }

        // Same spelling the session pill uses, so colours line up.
        let cwd = root["cwd"] as? String ?? ""
        let leaf = URL(fileURLWithPath: cwd).lastPathComponent
        let project = HookServer.aliasProjectName(leaf.isEmpty ? "Session" : leaf)

        let hour = dayDate(fromISO: timestamp).map { Calendar.current.component(.hour, from: $0) } ?? 0
        return (UsageRecord(day: day, model: model, project: project, counts: counts, hour: hour),
                message["id"] as? String)
    }

    /// The usage records in a chunk of a Codex rollout. Each response has one
    /// `token_usage_record`, its `usage` that response's alone (the thread's
    /// running total is beside it, and `token_count` events repeat it);
    /// `response_id` keeps a record from counting twice. OpenAI counts cached
    /// input inside input: it is taken out, as Claude's is kept apart.
    static func codexRecords(in text: String, context: inout CodexUsageContext) -> [UsageRecord] {
        var out: [UsageRecord] = []
        for line in text.split(separator: "\n") {
            guard let data = line.data(using: .utf8),
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let payload = root["payload"] as? [String: Any] else { continue }
            switch root["type"] as? String {
            case "session_meta", "turn_context":
                if let model = payload["model"] as? String, !model.isEmpty { context.model = model }
                if let cwd = payload["cwd"] as? String, !cwd.isEmpty {
                    context.project = HookServer.aliasProjectName(URL(fileURLWithPath: cwd).lastPathComponent)
                }
            case "token_usage_record":
                guard let usage = payload["usage"] as? [String: Any],
                      let timestamp = root["timestamp"] as? String, let day = dayString(fromISO: timestamp) else { continue }
                let id = payload["response_id"] as? String
                if let id { if id == context.lastResponse { continue }; context.lastResponse = id }
                let input = usage["input_tokens"] as? Int ?? 0, cached = usage["cached_input_tokens"] as? Int ?? 0
                let counts = TokenCounts(input: max(0, input - cached), output: usage["output_tokens"] as? Int ?? 0,
                                         cacheWrite5m: usage["cache_write_input_tokens"] as? Int ?? 0, cacheRead: cached)
                guard counts.total > 0 else { continue }
                let hour = dayDate(fromISO: timestamp).map { Calendar.current.component(.hour, from: $0) } ?? 0
                out.append(UsageRecord(day: day, model: context.model, project: context.project, counts: counts, hour: hour))
            default:
                continue
            }
        }
        return out
    }

    // ISO8601DateFormatter is thread-safe for parsing; the compiler cannot
    // prove it, and building one per transcript line would dominate the scan.
    nonisolated(unsafe) private static let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    nonisolated(unsafe) private static let plainISOFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    /// The instant an ISO timestamp refers to, for callers that need more than
    /// the day bucket.
    static func dayDate(fromISO iso: String) -> Date? {
        isoFormatter.date(from: iso) ?? plainISOFormatter.date(from: iso)
    }

    static func dayString(fromISO iso: String) -> String? {
        guard let date = isoFormatter.date(from: iso) ?? plainISOFormatter.date(from: iso) else { return nil }
        return dayString(from: date)
    }

    static func dayString(from date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// Folds parsed lines into per-day, per-model totals.
    static func aggregate(_ entries: [UsageRecord]) -> [UsageDay] {
        var models: [String: [String: TokenCounts]] = [:]
        var projects: [String: [String: Double]] = [:]
        var hours: [String: [Int]] = [:]
        for e in entries {
            hours[e.day, default: Array(repeating: 0, count: 24)][max(0, min(23, e.hour))] += 1
            models[e.day, default: [:]][e.model] = (models[e.day]?[e.model] ?? TokenCounts()) + e.counts
            let spend = cost(e.counts, rate: rate(forModel: e.model))
            projects[e.day, default: [:]][e.project] = (projects[e.day]?[e.project] ?? 0) + spend
        }
        return models
            .map { UsageDay(date: $0.key, byModel: $0.value, costByProject: projects[$0.key] ?? [:],
                            responsesByHour: hours[$0.key]) }
            .sorted { $0.date < $1.date }
    }

    // MARK: Scanning

    func start() {
        guard live, timer == nil else { return }
        // The first scan keeps its time. The ones after may slide a few
        // seconds to share a wake-up; a two-minute period never notices.
        queue.asyncAfter(deadline: .now() + 2) { [weak self] in self?.scan() }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 122, repeating: 120, leeway: .seconds(10))
        t.setEventHandler { [weak self] in self?.scan() }
        t.resume()
        timer = t
    }

    /// Asks for a scan. A turn ending, a tab opening and the Usage pane
    /// appearing can all ask at once: a request that finds one already
    /// waiting is covered by it, and gets false.
    @discardableResult
    func scanNow() -> Bool {
        guard live else { return false }
        let asked = scanWaiting.withLock { waiting in
            defer { waiting = true }
            return !waiting
        }
        if asked { queue.async { [weak self] in self?.scan() } }
        return asked
    }

    /// Counts one reply of the chat's own API calls (Claude or Codex on a
    /// key): nothing on disk records them otherwise. Not from the test host's
    /// shared tracker.
    func record(model: String, counts: TokenCounts, at date: Date = Date()) {
        guard live else { return }
        queue.async { [weak self] in self?.add(model: model, counts: counts, at: date) }
    }

    /// Test hook: `record`, waited for.
    func recordAndWait(model: String, counts: TokenCounts, at date: Date) {
        queue.sync { add(model: model, counts: counts, at: date) }
    }

    private func add(model: String, counts: TokenCounts, at date: Date) {
        guard counts.total > 0 else { return }
        if !storeLoaded { store.load(from: storeURL); storeLoaded = true }
        let entry = UsageRecord(day: Self.dayString(from: date), model: model, project: Self.chatProject, counts: counts,
                                hour: Calendar.current.component(.hour, from: date))
        store.merge(Self.aggregate([entry]))
        store.save(to: storeURL)
        published = true
        publish(store.days)
    }

    /// Test hook: one scan, waited for.
    @discardableResult
    func scanAndWait() -> ScanStats { queue.sync { scan() } }

    /// Test hook: how many scans have run, once every one asked for is done.
    var scanCount: Int { queue.sync { scans } }

    /// What a scan cost. One of an unchanged tree costs the walk and nothing
    /// else, which is nearly every scan there is.
    struct ScanStats: Equatable {
        var filesOpened = 0
        var bytesRead = 0
        var saved = false
    }

    private let scanWaiting = Mutex(false)

    // The queue's own from here down.
    private var store = UsageStore()
    private var storeLoaded = false
    private var published = false
    private var scans = 0

    @discardableResult
    private func scan() -> ScanStats {
        guard live else { return ScanStats() }
        // From here a request gets a scan of its own: this one may already be
        // past the transcript it is about.
        scanWaiting.withLock { $0 = false }
        scans += 1
        var stats = ScanStats()

        // Read once. Nothing else writes the file, and decoding thirty days
        // and every offset again was most of what an idle scan did.
        if !storeLoaded {
            store.load(from: storeURL)
            storeLoaded = true
        }

        // The roots walked whole: only their gone transcripts lose their offsets.
        var walkedWhole: [String] = []
        var changed = false
        var seen: Set<String> = []
        var fresh: [UsageRecord] = []
        let roots: [(URL, Bool)] = [(projects, false)] + (codexSessions.map { [($0, true)] } ?? [])
        for (root, codex) in roots {
            var sawEverything = true
            guard FileManager.default.fileExists(atPath: root.path), let walker = FileManager.default.enumerator(
                at: root, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles],
                errorHandler: { _, _ in sawEverything = false; return true }
            ) else { continue }
            // A key is the enumerator's spelling, which resolves `/var` to `/private/var`
            // (Foundation's own resolving keeps `/var`: realpath is asked).
            defer {
                if sawEverything {
                    walkedWhole.append(root.path + "/")
                    if let real = realpath(root.path, nil) { walkedWhole.append(String(cString: real) + "/"); free(real) }
                }
            }

            for case let url as URL in walker where url.pathExtension == "jsonl" {
                let key = url.path
                seen.insert(key)
                let alreadyRead = store.offsets[key] ?? 0
                // The walk fetched the size already: a transcript that has not
                // grown, which is nearly all of them, is not even opened.
                if (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize == alreadyRead { continue }
                guard let handle = try? FileHandle(forReadingFrom: url) else { continue }
                defer { try? handle.close() }
                stats.filesOpened += 1

                let size = Int((try? handle.seekToEnd()) ?? 0)
                // Rewritten or truncated (compaction does this) — start over.
                let from = size < alreadyRead ? 0 : alreadyRead
                guard size > from else {
                    if size != alreadyRead { store.offsets[key] = size; changed = true }
                    continue
                }

                try? handle.seek(toOffset: UInt64(from))
                let read: (records: [UsageRecord], bytes: Int)
                if codex {
                    var context = from == 0 ? CodexUsageContext() : (store.codexContexts?[key] ?? CodexUsageContext())
                    read = Self.records(from: handle, count: size - from, chunkBytes: chunkBytes) {
                        Self.codexRecords(in: $0, context: &context)
                    }
                    store.codexContexts = store.codexContexts ?? [:]
                    store.codexContexts?[key] = context
                } else {
                    var last = store.lastMessageIds?[key]
                    read = Self.records(from: handle, count: size - from, chunkBytes: chunkBytes) {
                        Self.records(in: $0, lastMessageId: &last)
                    }
                    store.lastMessageIds = store.lastMessageIds ?? [:]
                    store.lastMessageIds?[key] = last ?? ""
                }
                guard read.bytes > 0 else { continue }
                stats.bytesRead += read.bytes
                fresh += read.records
                store.offsets[key] = from + read.bytes
                changed = true
            }
        }

        // A transcript Claude Code deleted takes its offset with it. Only
        // after a walk that saw the whole tree, and only for a file that is
        // gone: an offset dropped for one still there would have it counted a
        // second time.
        do {
            let gone = store.offsets.keys.filter { key in
                walkedWhole.contains { key.hasPrefix($0) } && !seen.contains(key) && !FileManager.default.fileExists(atPath: key)
            }
            for key in gone {
                store.offsets[key] = nil
                store.lastMessageIds?[key] = nil
                store.codexContexts?[key] = nil
            }
            if !gone.isEmpty { changed = true }
        }

        var daysChanged = false
        if !fresh.isEmpty {
            store.merge(Self.aggregate(fresh))
            daysChanged = true
        }
        if store.days.count > Self.historyDays {
            store.prune(keepingDays: Self.historyDays)
            daysChanged = true
        }

        if changed || daysChanged {
            store.save(to: storeURL)
            stats.saved = true
        }
        // The first scan publishes whatever it found: it is also what says
        // the history has been read.
        if daysChanged || !published {
            published = true
            publish(store.days)
        }
        return stats
    }

    /// The usage records in the next `count` bytes of `handle`, read
    /// `chunkBytes` at a time so that no scan holds a whole transcript. A line
    /// cut by the end of a chunk waits for the rest of it; a newline is never
    /// part of a longer UTF-8 sequence, so cutting there splits no character.
    /// `bytes` is how many were accounted for — all of them, unless a read failed.
    private static func records(from handle: FileHandle, count: Int, chunkBytes: Int,
                                parse: (String) -> [UsageRecord]) -> (records: [UsageRecord], bytes: Int) {
        var out: [UsageRecord] = []
        var pending = Data()
        var bytes = 0
        var remaining = count
        while remaining > 0 {
            // JSON parsing leaves autoreleased objects behind; without a pool
            // per chunk they would pile up until the scan ended.
            let more = autoreleasepool { () -> Bool in
                guard let chunk = try? handle.read(upToCount: min(chunkBytes, remaining)), !chunk.isEmpty
                else { return false }
                remaining -= chunk.count
                // The last newline is looked for in the new bytes only: a line
                // longer than many chunks is not searched again on each.
                let cut: Int?
                if remaining == 0 {
                    // The end of what there is: a last line without its
                    // newline counts, as it did when the file was read whole.
                    cut = pending.count + chunk.count
                } else {
                    cut = chunk.lastIndex(of: UInt8(ascii: "\n")).map { pending.count + ($0 - chunk.startIndex) + 1 }
                }
                pending.append(chunk)
                guard let cut else { return true }
                out += parse(String(decoding: pending.prefix(cut), as: UTF8.self))
                bytes += cut
                pending = Data(pending.dropFirst(cut))
                return true
            }
            if !more { break }
        }
        return (out, bytes)
    }
}

// MARK: - Persistence

/// On-disk history. Separate from the tracker so the file format stays
/// obvious and the scan logic stays about scanning.
struct UsageStore: Codable {
    var days: [UsageDay] = []
    /// Transcript path → bytes already consumed.
    var offsets: [String: Int] = [:]
    /// Transcript path → id of the last message counted, so a reply whose
    /// lines straddle two scans is not counted twice. Optional so older files decode.
    var lastMessageIds: [String: String]? = nil
    /// Codex rollout path → its turn's model and folder, and the last response counted.
    var codexContexts: [String: CodexUsageContext]? = nil
    /// Nil before message de-duplication: that history counted each reply
    /// once per content block. 2 kept no hours. Either is rebuilt from the
    /// transcripts.
    var version: Int? = nil

    static let currentVersion = 3

    var needsRebuild: Bool { (version ?? 1) < Self.currentVersion }

    static var url: URL {
        URL.applicationSupportDirectory.appending(path: "Luna/usage.json")
    }

    mutating func load(from url: URL = UsageStore.url) {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(UsageStore.self, from: data) else {
            version = Self.currentVersion
            return
        }
        self = decoded
        if needsRebuild { self = UsageStore(version: Self.currentVersion) }
    }

    func save(to url: URL = UsageStore.url) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    mutating func merge(_ incoming: [UsageDay]) {
        var index = Dictionary(uniqueKeysWithValues: days.map { ($0.date, $0) })
        for day in incoming {
            var existing = index[day.date] ?? UsageDay(date: day.date, byModel: [:])
            for (model, counts) in day.byModel {
                existing.byModel[model] = (existing.byModel[model] ?? TokenCounts()) + counts
            }
            for (project, spend) in day.costByProject {
                existing.costByProject[project] = (existing.costByProject[project] ?? 0) + spend
            }
            if let incoming = day.responsesByHour {
                let current = existing.responsesByHour ?? Array(repeating: 0, count: 24)
                existing.responsesByHour = zip(current, incoming).map(+)
            }
            index[day.date] = existing
        }
        days = index.values.sorted { $0.date < $1.date }
    }

    mutating func prune(keepingDays count: Int) {
        guard days.count > count else { return }
        days = Array(days.suffix(count))
    }
}
