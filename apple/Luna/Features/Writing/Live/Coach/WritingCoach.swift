import Foundation
import CoreData
import Observation
import SwiftData

/// Write with Luna's coach in `LunaStore`: a record per rule per day of the
/// fixes the user took, and a record per day of what they wrote and said.
/// Counts only — a sentence of theirs is kept only when Settings allows it.
@MainActor
@Observable
final class WritingCoach {
    /// The app's coach, on the store's main context. Nil until launch sets it.
    static var shared: WritingCoach?

    /// Bumped on every write and on iCloud's merges, so readers of `week()` redraw.
    private(set) var revision = 0
    /// The lesson for the week's top rule, once the model has written it.
    var lesson: Lesson?
    private(set) var lessonLoading = false

    @ObservationIgnored private(set) var context: ModelContext
    @ObservationIgnored private let device: String
    @ObservationIgnored private let state: IslandState
    @ObservationIgnored private let settings: () -> WritingSettings
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var observer: (any NSObjectProtocol)?

    init(context: ModelContext, device: String = DeviceIdentity.current.id,
         state: IslandState = .shared,
         settings: (() -> WritingSettings)? = nil,
         now: @escaping () -> Date = Date.init) {
        self.context = context
        self.device = device
        self.state = state
        self.settings = settings ?? { state.writing }
        self.now = now
        observer = NotificationCenter.default.addObserver(forName: .NSPersistentStoreRemoteChange, object: nil,
                                                          queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.revision += 1 }
        }
    }

    isolated deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    /// The store reopened (iCloud switched): the coach follows it.
    func rebind(to context: ModelContext) {
        self.context = context
        revision += 1
    }

    // MARK: - Writing it down

    /// The fixes the user kept, counted by rule. `text` is what they were in,
    /// for the one example a lesson may quote.
    func recordTaken(_ fixes: [Fix], text: String) {
        let s = settings()
        guard s.coachOn, !fixes.isEmpty else { return }
        let day = today
        let byRule = Dictionary(grouping: fixes) { Self.storableRule($0, keepExamples: s.keepExamples) }
        for (rule, group) in byRule where !rule.isEmpty {
            let record = pattern(rule: rule, day: day) ?? {
                let r = WritingPatternRecord(deviceId: device, day: day, rule: rule, kind: group[0].kind.rawValue, count: 0)
                context.insert(r)
                return r
            }()
            record.count += group.count
            if s.keepExamples, let fix = group.first { record.example = Self.sentence(around: fix.range, in: text) }
        }
        activity(day).fixesTaken += fixes.count
        save()
    }

    func recordRewrite() {
        guard settings().coachOn else { return }
        activity(today).rewrites += 1
        save()
    }

    func recordTalk(seconds: Double) {
        guard settings().coachOn, seconds > 0 else { return }
        activity(today).secondsTalked += seconds
        save()
    }

    /// The rule as the coach may keep it. The model words it, and may quote
    /// the text: a name or a number from the fix never goes into the store —
    /// the fix's kind stands in. Long rules too.
    nonisolated static func storableRule(_ fix: Fix, keepExamples: Bool) -> String {
        let rule = fix.rule.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rule.isEmpty, rule.count <= 40 else { return fix.kind.rawValue }
        if keepExamples { return rule }
        let words = (fix.original + " " + fix.replacement).split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        let telling = words.filter { word in word.first?.isUppercase == true || word.contains(where: \.isNumber) }
            .map { $0.lowercased() }
        let ruleWords = Set(rule.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map { String($0) })
        return telling.contains(where: ruleWords.contains) ? fix.kind.rawValue : rule
    }

    /// Settings → Writing → Keep short examples, turned off: what was kept goes too.
    func forgetExamples() {
        let records = (try? context.fetch(FetchDescriptor<WritingPatternRecord>())) ?? []
        for record in records where !record.example.isEmpty { record.example = "" }
        save()
    }

    /// Everything the coach kept, on every device: Settings → Writing → Forget.
    func forgetAll() {
        try? context.delete(model: WritingPatternRecord.self)
        try? context.delete(model: WritingActivityRecord.self)
        save()
    }

    // MARK: - Reading it back

    /// The week ending today, every device's records together.
    func week() -> PatternTally.WeekSummary {
        _ = revision
        // Home reads this on every redraw: the store is asked once per change and per day.
        let key = "\(revision)/\(today)/\(settings().mutedRules.joined(separator: ","))"
        if let cached, cached.key == key { return cached.week }
        let week = freshWeek()
        cached = (key, week)
        return week
    }

    @ObservationIgnored private var cached: (key: String, week: PatternTally.WeekSummary)?

    private func freshWeek() -> PatternTally.WeekSummary {
        let window = Set((0..<8).compactMap { Calendar.current.date(byAdding: .day, value: -$0, to: now()) }
            .map { PatternTally.dayString($0) })
        let patterns = (try? context.fetch(FetchDescriptor<WritingPatternRecord>())) ?? []
        let days = (try? context.fetch(FetchDescriptor<WritingActivityRecord>())) ?? []
        let taken = patterns.filter { window.contains($0.day) }
            .map { PatternTally.Taken(rule: $0.rule, day: $0.day, count: $0.count) }
        let activity = days.filter { window.contains($0.day) }
            .map { PatternTally.Activity(day: $0.day, fixes: $0.fixesTaken, rewrites: $0.rewrites, seconds: $0.secondsTalked) }
        return PatternTally.week(taken: taken, activity: activity, muted: settings().mutedRules, now: now())
    }

    /// The week, when Home should offer it: once a calendar week, with the
    /// coach on and at least a few fixes to talk about.
    func dueRecap(now date: Date? = nil) -> PatternTally.WeekSummary? {
        let s = settings()
        guard s.coachOn else { return nil }
        let week = week()
        guard !week.top.isEmpty,
              RecapSchedule.isDue(now: date ?? now(), lastShown: s.lastRecapShown, fixesThisWeek: week.fixesTaken) else { return nil }
        return week
    }

    /// The lesson for `rule`, written by the model once and kept until the rule changes.
    func loadLesson(for rule: String, model: WritingModel, context: WritingContext?) async {
        guard lesson?.rule != rule, !lessonLoading else { return }
        guard let context else {
            lesson = Lesson(rule: rule, title: rule.capitalized, text: Self.fallback(rule), drills: [], answers: [])
            return
        }
        lessonLoading = true
        defer { lessonLoading = false }
        if let written = try? await model.lesson(rule: rule, example: example(for: rule), context: context) {
            lesson = written
        } else {
            lesson = Lesson(rule: rule, title: rule.capitalized, text: Self.fallback(rule), drills: [], answers: [])
        }
    }

    nonisolated static func fallback(_ rule: String) -> String {
        "Luna couldn't write a lesson for “\(rule)” right now. The fixes on the card explain it each time it comes up."
    }

    /// "I know this one": the rule stops being counted in the recap.
    func mute(_ rule: String) {
        state.writing.mutedRules.append(rule)
        if lesson?.rule == rule { lesson = nil }
        revision += 1
    }

    /// Fixes taken per week, the last `weeks` weeks, oldest first: Settings' Insights chart.
    func weeklyFixes(weeks: Int = 8) -> [(start: Date, fixes: Int)] {
        _ = revision
        var calendar = Calendar.current
        calendar.firstWeekday = 2
        let days = (try? context.fetch(FetchDescriptor<WritingActivityRecord>())) ?? []
        let thisWeek = calendar.dateInterval(of: .weekOfYear, for: now())?.start ?? now()
        return (0..<weeks).reversed().compactMap { back in
            guard let start = calendar.date(byAdding: .weekOfYear, value: -back, to: thisWeek) else { return nil }
            let inWeek = Set((0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
                .map { PatternTally.dayString($0) })
            return (start, days.filter { inWeek.contains($0.day) }.reduce(0) { $0 + $1.fixesTaken })
        }
    }

    /// The latest example kept for `rule`, if the user lets Luna keep them.
    func example(for rule: String) -> String? {
        guard settings().keepExamples else { return nil }
        let records = (try? context.fetch(FetchDescriptor<WritingPatternRecord>(sortBy: [SortDescriptor(\.day, order: .reverse)]))) ?? []
        return records.first { $0.rule == rule && !$0.example.isEmpty }?.example
    }

    // MARK: - Private

    private var today: String { PatternTally.dayString(now()) }

    private func pattern(rule: String, day: String) -> WritingPatternRecord? {
        let device = device
        let descriptor = FetchDescriptor<WritingPatternRecord>(
            predicate: #Predicate { $0.deviceId == device && $0.day == day && $0.rule == rule })
        return try? context.fetch(descriptor).first
    }

    private func activity(_ day: String) -> WritingActivityRecord {
        let device = device
        let descriptor = FetchDescriptor<WritingActivityRecord>(predicate: #Predicate { $0.deviceId == device && $0.day == day })
        if let record = try? context.fetch(descriptor).first { return record }
        let record = WritingActivityRecord(deviceId: device, day: day)
        context.insert(record)
        return record
    }

    private func save() {
        try? context.save()
        revision += 1
    }

    /// The sentence holding `range`, at most 120 characters.
    nonisolated static func sentence(around range: NSRange, in text: String) -> String {
        let ns = text as NSString
        guard NSMaxRange(range) <= ns.length else { return "" }
        var found = ""
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: .bySentences) { sub, subRange, _, stop in
            if NSLocationInRange(range.location, subRange) {
                found = (sub ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                stop.pointee = true
            }
        }
        return String(found.prefix(120))
    }
}
