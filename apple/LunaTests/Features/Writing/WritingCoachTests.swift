import Testing
import Foundation
import SwiftData
@testable import Luna
import LunaCore
import LunaDesign

/// The coach keeps counts of the fixes taken, a record per rule per day, in
/// the store. A sentence of the user's is kept only when they allow it.
@MainActor
struct WritingCoachTests {
    let now = ISO8601DateFormatter().date(from: "2026-10-19T09:00:00Z")!

    private func coach(_ settings: WritingSettings = WritingSettings()) throws -> (WritingCoach, ModelContext) {
        let container = try ModelContainer(for: Schema(versionedSchema: LunaSchemaV2.self),
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = ModelContext(container)
        return (WritingCoach(context: context, device: "test-mac", settings: { settings }, now: { now }), context)
    }

    private func fix(_ rule: String, _ original: String = "since", at location: Int = 15) -> Fix {
        Fix(range: NSRange(location: location, length: (original as NSString).length), original: original,
            replacement: "for", kind: .grammar, why: "why", rule: rule, source: .model)
    }

    @Test func countsAddUpPerRulePerDay() throws {
        let (coach, context) = try coach()
        let text = "I've been here since two years."
        coach.recordTaken([fix("since or for")], text: text)
        coach.recordTaken([fix("since or for"), fix("since or for")], text: text)
        let records = try context.fetch(FetchDescriptor<WritingPatternRecord>())
        #expect(records.count == 1)
        #expect(records.first?.count == 3)
        #expect(records.first?.example == "")
        #expect(coach.week().top.first == PatternTally.RuleCount(rule: "since or for", count: 3))
        #expect(coach.week().fixesTaken == 3)
    }

    @Test func anExampleOnlyWhenAllowed() throws {
        var settings = WritingSettings()
        settings.keepExamples = true
        let (coach, context) = try coach(settings)
        coach.recordTaken([fix("since or for")], text: "I've been here since two years. Then more text follows.")
        let record = try context.fetch(FetchDescriptor<WritingPatternRecord>()).first
        #expect(record?.example == "I've been here since two years.")
    }

    @Test func nothingWhenTheCoachIsOff() throws {
        var settings = WritingSettings()
        settings.coachOn = false
        let (coach, context) = try coach(settings)
        coach.recordTaken([fix("since or for")], text: "x")
        coach.recordRewrite()
        coach.recordTalk(seconds: 30)
        #expect(try context.fetch(FetchDescriptor<WritingPatternRecord>()).isEmpty)
        #expect(try context.fetch(FetchDescriptor<WritingActivityRecord>()).isEmpty)
    }

    @Test func activityIsOneRecordADay() throws {
        let (coach, context) = try coach()
        coach.recordTaken([fix("since or for")], text: "x")
        coach.recordRewrite()
        coach.recordTalk(seconds: 42)
        let activity = try context.fetch(FetchDescriptor<WritingActivityRecord>())
        #expect(activity.count == 1)
        #expect(activity.first?.fixesTaken == 1)
        #expect(activity.first?.rewrites == 1)
        #expect(activity.first?.secondsTalked == 42)
        #expect(coach.week().secondsTalked == 42)
    }

    @Test func theRecapIsDueOnceAWeekWithSomethingToSay() throws {
        var settings = WritingSettings()
        let (coach, _) = try coach(settings)
        #expect(coach.dueRecap() == nil)   // nothing written yet
        for _ in 0..<4 { coach.recordTaken([fix("since or for")], text: "x") }
        #expect(coach.dueRecap()?.top.first?.rule == "since or for")
        settings.lastRecapShown = now.addingTimeInterval(-60)
        let (shown, _) = try self.coach(settings)
        for _ in 0..<4 { shown.recordTaken([fix("since or for")], text: "x") }
        #expect(shown.dueRecap() == nil)
        settings.coachOn = false
        settings.lastRecapShown = nil
        let (off, _) = try self.coach(settings)
        #expect(off.dueRecap() == nil)
    }

    // MARK: - What a rule may say

    private func named(_ original: String, _ replacement: String, rule: String) -> Fix {
        Fix(range: NSRange(location: 0, length: (original as NSString).length), original: original, replacement: replacement,
            kind: .spelling, why: "", rule: rule, source: .model)
    }

    @Test func aRuleNeverCarriesANameFromTheText() {
        #expect(WritingCoach.storableRule(named("Jonh", "John", rule: "spelling of john"), keepExamples: false) == "spelling")
        #expect(WritingCoach.storableRule(named("acme v2", "Acme v3", rule: "acme version 3"), keepExamples: false) == "spelling")
        #expect(WritingCoach.storableRule(named("since", "for", rule: "since or for"), keepExamples: false) == "since or for")
        #expect(WritingCoach.storableRule(named("x", "y", rule: String(repeating: "long ", count: 20)), keepExamples: false) == "spelling")
    }

    @Test func turningExamplesOffForgetsThem() throws {
        var settings = WritingSettings()
        settings.keepExamples = true
        let (coach, context) = try coach(settings)
        coach.recordTaken([fix("since or for")], text: "I've been here since two years.")
        coach.forgetExamples()
        #expect(try context.fetch(FetchDescriptor<WritingPatternRecord>()).allSatisfy { $0.example.isEmpty })
        #expect(try context.fetch(FetchDescriptor<WritingPatternRecord>()).first?.count == 1)
    }
}
