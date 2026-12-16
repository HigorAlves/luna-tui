import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// Parsing and costing of Claude Code's transcript usage records.
///
/// Token counts are exact and come from Claude Code itself, so these pin the
/// arithmetic and the cache-tier handling — the part that silently produces a
/// wrong number rather than an error.
struct UsageTrackerTests {

    private func line(model: String = "claude-opus-5",
                      timestamp: String = "2026-09-30T12:00:00.000Z",
                      input: Int = 10, output: Int = 20,
                      write5m: Int? = nil, write1h: Int? = nil,
                      flatWrite: Int = 0, read: Int = 0) -> String {
        var usage: [String: Any] = [
            "input_tokens": input,
            "output_tokens": output,
            "cache_read_input_tokens": read,
            "cache_creation_input_tokens": flatWrite,
        ]
        if write5m != nil || write1h != nil {
            usage["cache_creation"] = [
                "ephemeral_5m_input_tokens": write5m ?? 0,
                "ephemeral_1h_input_tokens": write1h ?? 0,
            ]
        }
        let root: [String: Any] = [
            "timestamp": timestamp,
            "message": ["model": model, "usage": usage],
        ]
        return String(decoding: try! JSONSerialization.data(withJSONObject: root), as: UTF8.self)
    }

    // MARK: - Parsing

    @Test func parsesModelAndTokens() throws {
        let parsed = try #require(UsageTracker.parseLine(line(input: 5, output: 7)))
        #expect(parsed.model == "claude-opus-5")
        #expect(parsed.counts.input == 5)
        #expect(parsed.counts.output == 7)
    }

    @Test func separatesTheTwoCacheWriteTiers() throws {
        let parsed = try #require(UsageTracker.parseLine(line(write5m: 100, write1h: 900)))
        #expect(parsed.counts.cacheWrite5m == 100)
        #expect(parsed.counts.cacheWrite1h == 900)
    }

    /// Older transcripts only carry the flat total. Dropping it would
    /// under-report exactly the long sessions worth measuring.
    @Test func fallsBackToTheFlatCacheTotalWhenTiersAreAbsent() throws {
        let parsed = try #require(UsageTracker.parseLine(line(flatWrite: 4242)))
        #expect(parsed.counts.cacheWrite5m == 4242)
        #expect(parsed.counts.cacheWrite1h == 0)
    }

    @Test func ignoresLinesWithoutUsage() {
        #expect(UsageTracker.parseLine(#"{"type":"user","message":{"content":"hi"}}"#) == nil)
        #expect(UsageTracker.parseLine("not json") == nil)
        #expect(UsageTracker.parseLine("") == nil)
    }

    @Test func ignoresZeroTokenRecords() {
        #expect(UsageTracker.parseLine(line(input: 0, output: 0)) == nil)
    }

    // MARK: - Rates

    @Test func longestModelPrefixWins() {
        #expect(UsageTracker.rate(forModel: "claude-opus-5").input == 15)
        #expect(UsageTracker.rate(forModel: "claude-sonnet-5-20260101").input == 3)
        #expect(UsageTracker.rate(forModel: "claude-haiku-4-5").input == 0.80)
    }

    @Test func anUnknownModelFallsBackRatherThanCostingNothing() {
        let rate = UsageTracker.rate(forModel: "some-future-model")
        #expect(rate == UsageTracker.fallbackRate)
        #expect(rate.input > 0, "an unknown model must not silently cost $0")
    }

    @Test func cacheReadsAreMuchCheaperThanWrites() {
        let rate = UsageTracker.rate(forModel: "claude-opus-5")
        #expect(rate.cacheRead < rate.input)
        #expect(rate.cacheWrite1h > rate.input)
        #expect(rate.cacheWrite1h > rate.cacheWrite5m)
    }

    // MARK: - Cost

    @Test func costIsPerMillionTokens() {
        let rate = ModelRate.standard(input: 10, output: 100)
        let oneMillionOut = TokenCounts(input: 0, output: 1_000_000)
        #expect(abs(UsageTracker.cost(oneMillionOut, rate: rate) - 100) < 1e-9)

        let halfMillionIn = TokenCounts(input: 500_000)
        #expect(abs(UsageTracker.cost(halfMillionIn, rate: rate) - 5) < 1e-9)
    }

    @Test func everyTokenTierContributesToCost() {
        let rate = ModelRate.standard(input: 10, output: 100)
        let counts = TokenCounts(input: 1000, output: 1000,
                                 cacheWrite5m: 1000, cacheWrite1h: 1000, cacheRead: 1000)
        let total = UsageTracker.cost(counts, rate: rate)
        // input .01 + output .1 + 5m .0125 + 1h .02 + read .001
        #expect(abs(total - 0.1435) < 1e-9, "got \(total)")
    }

    // MARK: - Aggregation

    @Test func aggregationSumsPerDayAndModel() {
        let entries = [
            UsageRecord(day: "2026-09-29", model: "claude-opus-5", project: "luna", counts: TokenCounts(input: 10)),
            UsageRecord(day: "2026-09-29", model: "claude-opus-5", project: "luna", counts: TokenCounts(input: 5)),
            UsageRecord(day: "2026-09-29", model: "claude-haiku-4-5", project: "luna", counts: TokenCounts(input: 1)),
            UsageRecord(day: "2026-09-30", model: "claude-opus-5", project: "luna", counts: TokenCounts(input: 100)),
        ]
        let days = UsageTracker.aggregate(entries)
        #expect(days.count == 2)
        #expect(days[0].date == "2026-09-29")
        #expect(days[0].byModel["claude-opus-5"]?.input == 15)
        #expect(days[0].byModel["claude-haiku-4-5"]?.input == 1)
        #expect(days[1].byModel["claude-opus-5"]?.input == 100)
    }

    @Test func daysComeBackChronologically() {
        let days = UsageTracker.aggregate([
            UsageRecord(day: "2026-09-30", model: "m", project: "p", counts: TokenCounts(input: 1)),
            UsageRecord(day: "2026-09-01", model: "m", project: "p", counts: TokenCounts(input: 1)),
            UsageRecord(day: "2026-09-15", model: "m", project: "p", counts: TokenCounts(input: 1)),
        ])
        #expect(days.map(\UsageDay.date) == ["2026-09-01", "2026-09-15", "2026-09-30"])
    }

    // MARK: - Projects

    /// The chart colours bars per project, so spend has to be attributed while
    /// the model is still known — a project can span models.
    @Test func costIsAttributedPerProject() {
        let days = UsageTracker.aggregate([
            UsageRecord(day: "2026-09-30", model: "claude-opus-5", project: "luna", counts: TokenCounts(output: 1_000_000)),
            UsageRecord(day: "2026-09-30", model: "claude-haiku-4-5", project: "bia", counts: TokenCounts(output: 1_000_000)),
        ])
        let day = try! #require(days.first)
        #expect(abs((day.costByProject["luna"] ?? 0) - 75) < 1e-6, "1M Opus output")
        #expect(abs((day.costByProject["bia"] ?? 0) - 4) < 1e-6, "1M Haiku output")
        #expect(abs(day.cost - 79) < 1e-6)
    }

    @Test func projectsComeBackBusiestFirst() {
        let days = UsageTracker.aggregate([
            UsageRecord(day: "2026-09-30", model: "claude-opus-5", project: "small", counts: TokenCounts(output: 1_000)),
            UsageRecord(day: "2026-09-30", model: "claude-opus-5", project: "big", counts: TokenCounts(output: 900_000)),
            UsageRecord(day: "2026-09-30", model: "claude-opus-5", project: "mid", counts: TokenCounts(output: 50_000)),
        ])
        #expect(UsageTracker.projects(in: days) == ["big", "mid", "small"])
    }

    @Test func projectComesFromTheTranscriptCwd() throws {
        var root: [String: Any] = [
            "timestamp": "2026-09-30T12:00:00.000Z",
            "cwd": "/Users/x/Developer/tools/luna",
            "message": ["model": "claude-opus-5",
                        "usage": ["input_tokens": 1, "output_tokens": 1]],
        ]
        let line = String(decoding: try JSONSerialization.data(withJSONObject: root), as: UTF8.self)
        let parsed = try #require(UsageTracker.parseLine(line))
        // Aliased the same way the session pill names it.
        #expect(parsed.project == "Luna")

        root["cwd"] = "/Users/x/Developer/projects/bia"
        let line2 = String(decoding: try JSONSerialization.data(withJSONObject: root), as: UTF8.self)
        #expect(try #require(UsageTracker.parseLine(line2)).project == "bia")
    }

    /// Histories written before projects were tracked must still cost.
    @Test func daysWithNoProjectBreakdownFallBackToModelTotals() {
        let day = UsageDay(date: "2026-09-30",
                           byModel: ["claude-opus-5": TokenCounts(output: 1_000_000)],
                           costByProject: [:])
        #expect(abs(UsageTracker.cost(of: day) - 75) < 1e-6)
    }

    // MARK: - Store

    @Test func mergeAccumulatesIntoExistingDays() {
        var store = UsageStore()
        store.merge([UsageDay(date: "2026-09-30", byModel: ["m": TokenCounts(input: 10)])])
        store.merge([UsageDay(date: "2026-09-30", byModel: ["m": TokenCounts(input: 5)])])
        #expect(store.days.count == 1)
        #expect(store.days[0].byModel["m"]?.input == 15)
    }

    @Test func pruneKeepsTheMostRecentDays() {
        var store = UsageStore()
        store.merge((1...40).map {
            UsageDay(date: String(format: "2026-09-%02d", $0), byModel: ["m": TokenCounts(input: 1)])
        })
        store.prune(keepingDays: 30)
        #expect(store.days.count == 30)
        #expect(store.days.last?.date == "2026-09-40")
        #expect(store.days.first?.date == "2026-09-11", "oldest days are dropped, not newest")
    }

    // MARK: - Dates

    @Test func parsesBothFractionalAndPlainTimestamps() {
        #expect(UsageTracker.dayString(fromISO: "2026-09-30T12:00:00.123Z") != nil)
        #expect(UsageTracker.dayString(fromISO: "2026-09-30T12:00:00Z") != nil)
        #expect(UsageTracker.dayString(fromISO: "nonsense") == nil)
    }

    // MARK: - One message, several lines

    private func split(id: String?, output: Int) -> String {
        var message: [String: Any] = ["model": "claude-opus-5",
                                      "usage": ["input_tokens": 1, "output_tokens": output]]
        if let id { message["id"] = id }
        let root: [String: Any] = ["timestamp": "2026-09-30T12:00:00.000Z", "message": message]
        return String(decoding: try! JSONSerialization.data(withJSONObject: root), as: UTF8.self)
    }

    /// Claude Code writes one transcript line per content block, each carrying
    /// the whole message's usage. Counting every line doubled the spend.
    @Test func aMessageSplitOverSeveralLinesCountsOnce() {
        var last: String? = nil
        let text = [split(id: "msg_1", output: 163), split(id: "msg_1", output: 163),
                    split(id: "msg_1", output: 163), split(id: "msg_2", output: 50)].joined(separator: "\n")
        let records = UsageTracker.records(in: text, lastMessageId: &last)
        #expect(records.map(\.counts.output) == [163, 50])
        #expect(last == "msg_2")
    }

    /// The scan is incremental: a message whose lines straddle two reads must
    /// not be counted again by the second.
    @Test func aMessageStraddlingTwoScansCountsOnce() {
        var last: String? = nil
        _ = UsageTracker.records(in: split(id: "msg_1", output: 10), lastMessageId: &last)
        let second = UsageTracker.records(in: split(id: "msg_1", output: 10), lastMessageId: &last)
        #expect(second.isEmpty)
    }

    @Test func linesWithoutAnIdAreAllCounted() {
        var last: String? = nil
        let text = [split(id: nil, output: 1), split(id: nil, output: 2)].joined(separator: "\n")
        #expect(UsageTracker.records(in: text, lastMessageId: &last).count == 2)
    }

    /// History written before the fix is inflated; it is rebuilt from the
    /// transcripts, which Claude Code still has.
    @Test func historyFromBeforeTheFixIsRebuilt() {
        var old = UsageStore()
        old.offsets = ["/a.jsonl": 100]
        #expect(old.needsRebuild)
        var current = UsageStore()
        current.version = UsageStore.currentVersion
        #expect(!current.needsRebuild)
    }

    // MARK: - When the work happens

    /// Each response is counted in the local hour it was written, for the
    /// weekday × hour heatmap.
    @Test func aRecordKnowsItsLocalHour() throws {
        let parsed = try #require(UsageTracker.parseLine(line(timestamp: "2026-09-30T12:34:00.000Z")))
        let date = try #require(UsageTracker.dayDate(fromISO: "2026-09-30T12:34:00.000Z"))
        #expect(parsed.hour == Calendar.current.component(.hour, from: date))
    }

    @Test func responsesAreCountedPerHour() {
        let days = UsageTracker.aggregate([
            UsageRecord(day: "2026-09-29", model: "m", project: "p", counts: TokenCounts(input: 1), hour: 9),
            UsageRecord(day: "2026-09-29", model: "m", project: "p", counts: TokenCounts(input: 1), hour: 9),
            UsageRecord(day: "2026-09-29", model: "m", project: "p", counts: TokenCounts(input: 1), hour: 23),
        ])
        #expect(days[0].responsesByHour?[9] == 2)
        #expect(days[0].responsesByHour?[23] == 1)
        #expect(days[0].responses == 3)
    }

    @Test func mergingAddsTheHours() {
        var store = UsageStore()
        store.merge(UsageTracker.aggregate([UsageRecord(day: "2026-09-29", model: "m", project: "p",
                                                        counts: TokenCounts(input: 1), hour: 9)]))
        store.merge(UsageTracker.aggregate([UsageRecord(day: "2026-09-29", model: "m", project: "p", counts: TokenCounts(input: 1), hour: 9)]))
        #expect(store.days.first?.responsesByHour?[9] == 2)
    }

    /// History from before hours were kept is rebuilt once to get them.
    @Test func historyWithoutHoursIsRebuilt() {
        var store = UsageStore()
        store.version = 2
        #expect(store.needsRebuild)
    }
}

/// The scan runs every two minutes and after every turn, over every
/// transcript Claude Code has kept. These pin how little it does when little
/// has changed — against a tree and a history file in a temporary directory,
/// never `~/.claude` or the user's own history.
struct UsageScanTests {

    /// A transcript tree and a place for the history, removed afterwards.
    private final class Tree {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("UsageScanTests-\(UUID().uuidString)")
        var projects: URL { root.appendingPathComponent("projects") }
        var storeURL: URL { root.appendingPathComponent("usage.json") }

        init() throws {
            try FileManager.default.createDirectory(at: projects, withIntermediateDirectories: true)
        }

        deinit { try? FileManager.default.removeItem(at: root) }

        @discardableResult
        func write(_ lines: [String], to path: String, endingInNewline: Bool = true) throws -> URL {
            let url = projects.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            let text = lines.joined(separator: "\n") + (endingInNewline ? "\n" : "")
            try Data(text.utf8).write(to: url)
            return url
        }

        func append(_ line: String, to url: URL) throws {
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: Data((line + "\n").utf8))
        }

        func tracker(chunkBytes: Int = 1 << 20,
                     publish: @escaping @Sendable ([UsageDay]) -> Void = { _ in }) -> UsageTracker {
            UsageTracker(projects: projects, storeURL: storeURL, chunkBytes: chunkBytes, publish: publish)
        }

        /// The history as it is on disk.
        var stored: UsageStore {
            var store = UsageStore()
            store.load(from: storeURL)
            return store
        }

        var storedOutput: Int { stored.days.reduce(0) { $0 + $1.totals.output } }
    }

    private func line(id: String? = nil, output: Int, cwd: String = "/Users/x/Developer/demo",
                      timestamp: String = "2026-09-30T12:00:00.000Z") -> String {
        var message: [String: Any] = ["model": "claude-opus-5",
                                      "usage": ["input_tokens": 1, "output_tokens": output]]
        if let id { message["id"] = id }
        let root: [String: Any] = ["timestamp": timestamp, "cwd": cwd, "message": message]
        return String(decoding: try! JSONSerialization.data(withJSONObject: root), as: UTF8.self)
    }

    @Test func theFirstScanReadsEveryTranscript() throws {
        let tree = try Tree()
        let a = try tree.write([line(output: 10), line(output: 20)], to: "alpha/one.jsonl")
        let b = try tree.write([line(output: 300)], to: "beta/nested/two.jsonl")
        try tree.write(["not a transcript"], to: "alpha/notes.txt")

        let stats = tree.tracker().scanAndWait()

        #expect(stats.filesOpened == 2)
        #expect(stats.bytesRead == (try Data(contentsOf: a)).count + (try Data(contentsOf: b)).count)
        #expect(stats.saved)
        #expect(tree.storedOutput == 330)
        #expect(Set(tree.stored.offsets.keys.map { URL(fileURLWithPath: $0).lastPathComponent }) == ["one.jsonl", "two.jsonl"])
    }

    /// Nearly every scan is this one: nothing was written since the last.
    @Test func aSecondScanOfAnUnchangedTreeOpensAndWritesNothing() throws {
        let tree = try Tree()
        try tree.write([line(output: 10)], to: "alpha/one.jsonl")
        try tree.write([line(output: 300)], to: "beta/two.jsonl")
        let tracker = tree.tracker()
        tracker.scanAndWait()
        // Gone, the history file shows whether a scan writes it again.
        try FileManager.default.removeItem(at: tree.storeURL)

        let stats = tracker.scanAndWait()

        #expect(stats == UsageTracker.ScanStats(), "no file opened, no byte read, nothing saved")
        #expect(!FileManager.default.fileExists(atPath: tree.storeURL.path),
                "an unchanged history must not be written again")
    }

    @Test func anAppendedLineIsAllThatIsRead() throws {
        let tree = try Tree()
        let a = try tree.write([line(output: 10)], to: "alpha/one.jsonl")
        try tree.write([line(output: 300)], to: "beta/two.jsonl")
        let tracker = tree.tracker()
        tracker.scanAndWait()

        let added = line(output: 5)
        try tree.append(added, to: a)
        let stats = tracker.scanAndWait()

        #expect(stats.filesOpened == 1, "only the transcript that grew")
        #expect(stats.bytesRead == added.utf8.count + 1, "only the bytes it grew by")
        #expect(stats.saved)
        #expect(tree.storedOutput == 315)
    }

    /// The history is read from disk once: a scan builds on what the last one
    /// left in memory, not on a file it would have to decode every time.
    @Test func theHistoryIsNotReadBackBetweenScans() throws {
        let tree = try Tree()
        let a = try tree.write([line(output: 10)], to: "alpha/one.jsonl")
        let tracker = tree.tracker()
        tracker.scanAndWait()
        try FileManager.default.removeItem(at: tree.storeURL)

        try tree.append(line(output: 5), to: a)
        let stats = tracker.scanAndWait()

        #expect(stats.bytesRead == line(output: 5).utf8.count + 1, "not the whole transcript again")
        #expect(tree.storedOutput == 15, "what was saved is the whole history")
    }

    /// And a launch picks up where the last one stopped.
    @Test func aNewTrackerContinuesFromTheSavedOffsets() throws {
        let tree = try Tree()
        let a = try tree.write([line(output: 10)], to: "alpha/one.jsonl")
        tree.tracker().scanAndWait()

        try tree.append(line(output: 5), to: a)
        let stats = tree.tracker().scanAndWait()

        #expect(stats.bytesRead == line(output: 5).utf8.count + 1)
        #expect(tree.storedOutput == 15)
    }

    /// Claude Code deletes old transcripts. Their offsets used to stay for good.
    @Test func aRemovedTranscriptDropsItsOffset() throws {
        let tree = try Tree()
        try tree.write([line(id: "msg_a", output: 10)], to: "alpha/one.jsonl")
        let b = try tree.write([line(id: "msg_b", output: 300)], to: "beta/two.jsonl")
        let tracker = tree.tracker()
        tracker.scanAndWait()
        #expect(tree.stored.offsets.count == 2)

        try FileManager.default.removeItem(at: b)
        let stats = tracker.scanAndWait()

        #expect(stats.saved)
        let stored = tree.stored
        #expect(stored.offsets.keys.map { URL(fileURLWithPath: $0).lastPathComponent } == ["one.jsonl"])
        #expect(stored.lastMessageIds?.keys.map { URL(fileURLWithPath: $0).lastPathComponent } == ["one.jsonl"])
        #expect(tree.storedOutput == 310, "what it had spent is still spent")
    }

    /// A walk that could not see the tree says nothing about what is in it.
    /// Dropping the offsets then would count every transcript again later.
    @Test func aTreeThatCannotBeReadKeepsItsOffsets() throws {
        let tree = try Tree()
        try tree.write([line(output: 10)], to: "alpha/one.jsonl")
        let tracker = tree.tracker()
        tracker.scanAndWait()

        let away = tree.root.appendingPathComponent("away")
        try FileManager.default.moveItem(at: tree.projects, to: away)
        #expect(tracker.scanAndWait() == UsageTracker.ScanStats())
        #expect(tree.stored.offsets.count == 1)

        try FileManager.default.moveItem(at: away, to: tree.projects)
        #expect(tracker.scanAndWait() == UsageTracker.ScanStats(), "back, and already counted")
        #expect(tree.storedOutput == 10)
    }

    /// The same goes for one transcript the walk passes over while it is
    /// still on disk: hidden files are skipped.
    @Test func aTranscriptTheWalkSkipsKeepsItsOffset() throws {
        let tree = try Tree()
        var a = try tree.write([line(output: 10)], to: "alpha/one.jsonl")
        let tracker = tree.tracker()
        tracker.scanAndWait()

        var values = URLResourceValues()
        values.isHidden = true
        try a.setResourceValues(values)
        #expect(tracker.scanAndWait() == UsageTracker.ScanStats())

        values.isHidden = false
        try a.setResourceValues(values)
        #expect(tracker.scanAndWait() == UsageTracker.ScanStats(), "seen again, and already counted")
        #expect(tree.storedOutput == 10)
    }

    /// Compaction rewrites a transcript shorter; it is read again from the top.
    @Test func aShrunkTranscriptIsReadFromTheStart() throws {
        let tree = try Tree()
        try tree.write([line(output: 10), line(output: 20), line(output: 30)], to: "alpha/one.jsonl")
        let tracker = tree.tracker()
        tracker.scanAndWait()

        let rewritten = line(output: 7)
        try tree.write([rewritten], to: "alpha/one.jsonl")
        let stats = tracker.scanAndWait()

        #expect(stats.bytesRead == rewritten.utf8.count + 1)
        #expect(tree.storedOutput == 67)
        #expect(tree.stored.offsets.values.first == rewritten.utf8.count + 1)
    }

    /// New bytes are read a chunk at a time. Whatever the chunk — smaller
    /// than a line, cutting a character in two, larger than the file — the
    /// history is the one a single read of the whole transcript gives.
    @Test(arguments: [1, 7, 64, 100, 4096], [true, false])
    func chunksCountWhatAWholeReadCounts(chunkBytes: Int, endingInNewline: Bool) throws {
        let lines = [
            line(id: "msg_1", output: 163, cwd: "/Users/x/Développement/café"),
            line(id: "msg_1", output: 163, cwd: "/Users/x/Développement/café"),
            #"{"type":"user","message":{"content":"héllo — 日本語 🙂"}}"#,
            line(id: "msg_2", output: 50, cwd: "/Users/x/Developer/demo", timestamp: "2026-09-29T08:15:00.000Z"),
            "not json",
            line(output: 9, cwd: "/Users/x/Developer/日本"),
            line(id: "msg_3", output: 4),
            line(id: "msg_3", output: 4),
        ]
        let tree = try Tree()
        try tree.write(lines, to: "alpha/one.jsonl", endingInNewline: endingInNewline)

        tree.tracker(chunkBytes: chunkBytes).scanAndWait()

        var last: String? = nil
        let whole = UsageTracker.aggregate(UsageTracker.records(in: lines.joined(separator: "\n"), lastMessageId: &last))
        let stored = tree.stored
        #expect(stored.days == whole)
        #expect(stored.days.reduce(0) { $0 + $1.totals.output } == 163 + 50 + 9 + 4)
        #expect(stored.lastMessageIds?.values.first == "msg_3")
    }

    /// A message whose lines straddle two scans is still counted once when
    /// the scans read in chunks.
    @Test func aMessageStraddlingTwoChunkedScansCountsOnce() throws {
        let tree = try Tree()
        let a = try tree.write([line(id: "msg_1", output: 10)], to: "alpha/one.jsonl")
        let tracker = tree.tracker(chunkBytes: 16)
        tracker.scanAndWait()

        try tree.append(line(id: "msg_1", output: 10), to: a)
        try tree.append(line(id: "msg_2", output: 3), to: a)
        tracker.scanAndWait()

        #expect(tree.storedOutput == 13)
    }

    /// The app hears about the history when it is first read and when it
    /// changes, not once per scan.
    @Test func theHistoryIsPublishedWhenItChanges() throws {
        let tree = try Tree()
        let a = try tree.write([line(output: 10)], to: "alpha/one.jsonl")
        let published = Published()
        let tracker = tree.tracker { published.add($0) }

        tracker.scanAndWait()
        tracker.scanAndWait()
        #expect(published.all.map { $0.reduce(0) { $0 + $1.totals.output } } == [10])

        try tree.append(line(output: 5), to: a)
        tracker.scanAndWait()
        #expect(published.all.map { $0.reduce(0) { $0 + $1.totals.output } } == [10, 15])
    }

    /// With no transcripts at all the app is still told once: that is what
    /// turns "reading" into "nothing yet".
    @Test func anEmptyHistoryIsPublishedOnce() throws {
        let tree = try Tree()
        let published = Published()
        let tracker = tree.tracker { published.add($0) }

        tracker.scanAndWait()
        tracker.scanAndWait()
        #expect(published.all == [[]])
    }

    /// A turn ending, a tab opening and the Usage pane appearing all ask for
    /// a scan. Requests that find one already waiting are covered by it.
    @Test func scanRequestsWaitingTogetherBecomeOne() throws {
        let tree = try Tree()
        let started = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        // The first scan always publishes: hold it there, mid-scan.
        let tracker = tree.tracker { _ in
            started.signal()
            release.wait()
        }

        #expect(tracker.scanNow() == true)
        started.wait()
        #expect(tracker.scanNow() == true, "one more, for what the running scan may have passed")
        #expect(tracker.scanNow() == false)
        #expect(tracker.scanNow() == false)

        release.signal()
        tracker.scanAndWait()
        #expect(tracker.scanNow() == true, "and asking works again once it has run")
        tracker.scanAndWait()
    }
}

private final class Published: @unchecked Sendable {
    private let lock = NSLock()
    private var days: [[UsageDay]] = []
    func add(_ value: [UsageDay]) { lock.lock(); days.append(value); lock.unlock() }
    var all: [[UsageDay]] { lock.lock(); defer { lock.unlock() }; return days }
}
