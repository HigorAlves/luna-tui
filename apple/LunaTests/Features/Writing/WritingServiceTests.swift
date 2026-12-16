import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// A polish: the checker's fixes at once, the model's a moment later, and the
/// text put back only where it came from — or copied, when it can't be.
@MainActor
struct WritingServiceTests {

    // MARK: - Fakes

    final class FakeModel: WritingModel {
        /// Corrections, one per call; a call with none left returns the text as it was.
        var corrections: [String] = []
        var tone: [String] = []
        var failure: Error?
        var rewrites: [String] = []
        var reasons: [String] = []
        private(set) var correctCalls: [String] = []
        private(set) var engines: [AssistantEngine] = []
        private(set) var explained: [[String]] = []

        func correct(_ text: String, context: WritingContext) async throws -> ModelCorrection {
            correctCalls.append(text)
            engines.append(context.engine)
            if let failure { throw failure }
            return ModelCorrection(corrected: corrections.isEmpty ? text : corrections.removeFirst(), tone: tone)
        }
        func explain(_ changes: [(original: String, replacement: String)], in text: String,
                     context: WritingContext) async throws -> [Int: ModelExplanation] {
            explained.append(changes.map { "\($0.original)→\($0.replacement)" })
            var out: [Int: ModelExplanation] = [:]
            for (i, why) in reasons.enumerated() where i < changes.count {
                out[i] = ModelExplanation(kind: .grammar, why: why, rule: "rule \(i)")
            }
            return out
        }
        func rewrite(_ text: String, tone: Tone, target: String?, context: WritingContext) async throws -> String {
            if let failure { throw failure }
            return rewrites.isEmpty ? text : rewrites.removeFirst()
        }
        func tidy(_ transcript: String, context: WritingContext) async throws -> String { transcript }
        func coach(_ transcript: String, context: WritingContext) async throws -> (better: String, tip: String) { (transcript, "") }
        func lesson(rule: String, example: String?, context: WritingContext) async throws -> Lesson {
            Lesson(rule: rule, title: rule, text: "", drills: [], answers: [])
        }
    }

    final class FakeBridge: TextBridge {
        var replaces = true
        private(set) var replaced: [(text: String, expecting: String)] = []
        private(set) var copied: [String] = []
        private(set) var pasted: [String] = []
        func replace(with text: String, expecting original: String, in source: SourcedText) async -> Bool {
            replaced.append((text, original))
            return replaces
        }
        func paste(_ text: String) async -> Bool { pasted.append(text); return true }
        func copy(_ text: String) { copied.append(text) }
    }

    struct FakeSystem: AssistantSystem {
        var apple: AppleAvailability = .available
        var privateCloud: PrivateCloudState = .unsupported
        var ready: Set<AssistantProvider> = []
        var onDeviceTokens = 4_096
    }

    private func service(_ model: FakeModel, _ bridge: FakeBridge = FakeBridge(), system: FakeSystem = FakeSystem()) -> WritingService {
        WritingService(model: model, bridge: bridge, system: system, settings: { WritingSettings() },
                       preference: { .auto }, privateCloudOn: { true })
    }

    private let slack = SourcedText(text: "it should of been in the build", origin: .selection, appName: "Slack",
                                    bundleId: "com.tinyspeck.slackmacgap")

    // MARK: - A polish

    @Test func theModelsFixesJoinTheCheckersAndAllStartOn() async {
        let model = FakeModel()
        model.corrections = ["I recieve it. It should have been in the build."]
        model.tone = ["direct"]
        model.reasons = ["Sentences start with a capital.", "After should, the verb is have."]
        let s = service(model)
        s.polish(SourcedText(text: "I recieve it. it should of been in the build", origin: .clipboard))
        #expect(s.session?.status == .checking)
        #expect(s.session?.fixes.contains { $0.original == "recieve" } == true)
        await s.waitForModel()
        #expect(s.session?.status == .ready)
        #expect(s.session?.fixes.map(\.replacement) == ["receive", "It", "have", "build."])
        #expect(s.session?.fixes.allSatisfy(\.isOn) == true)
        #expect(s.session?.tone == ["direct"])
        #expect(s.session?.engine == .onDevice)
        #expect(s.session?.fixedText == "I receive it. It should have been in the build.")
        #expect(s.session?.explaining == false)
        #expect(model.explained == [["it→It", "of→have", "build→build."]])
        #expect(s.session?.fixes.first { $0.replacement == "have" }?.why == "After should, the verb is have.")
        #expect(s.session?.fixes.first { $0.replacement == "receive" }?.why == "Spelling.")
    }

    @Test func aRefusalKeepsTheCheckersFixes() async {
        let model = FakeModel()
        model.failure = ChatEngineError.refused
        let s = service(model)
        s.polish(SourcedText(text: "I recieve it", origin: .clipboard))
        await s.waitForModel()
        #expect(s.session?.status == .modelUnavailable("Apple's model declined this text: spelling only."))
        #expect(s.session?.fixes.count == 1)
    }

    @Test func withoutAppleIntelligenceItIsSpellingOnly() async {
        let model = FakeModel()
        let s = service(model, system: FakeSystem(apple: .unavailable(.appleIntelligenceNotEnabled)))
        s.polish(SourcedText(text: "I recieve it", origin: .clipboard))
        await s.waitForModel()
        #expect(model.correctCalls.isEmpty)
        #expect(s.session?.status == .modelUnavailable("Apple Intelligence is off: spelling only."))
    }

    @Test func longTextOnTheMacGoesAPieceAtATime() async {
        let model = FakeModel()
        let paragraph = "This paragraph is fine and says nothing wrong at all, really. "
        let text = Array(repeating: paragraph + "It should of been here.", count: 12).joined(separator: "\n\n")
        let s = service(model, system: FakeSystem(onDeviceTokens: 300))
        // Each piece comes back with its slip fixed.
        model.corrections = Chunker.chunks(text, budget: 300).map { $0.text.replacingOccurrences(of: "should of", with: "should have") }
        s.polish(SourcedText(text: text, origin: .clipboard))
        await s.waitForModel()
        #expect(model.correctCalls.count > 1)
        let ns = text as NSString
        #expect(s.session?.fixes.isEmpty == false)
        #expect(s.session?.fixes.allSatisfy { ns.substring(with: $0.range) == "of" } == true)
    }

    @Test func textThatDoesNotFitGoesToPrivateCloudWhenThereIsOne() async {
        let model = FakeModel()
        let s = service(model, system: FakeSystem(privateCloud: .available(quotaReached: false, resetDate: nil), onDeviceTokens: 300))
        s.polish(SourcedText(text: String(repeating: "word ", count: 200), origin: .clipboard))
        await s.waitForModel()
        #expect(model.engines == [.privateCloud])
    }

    // MARK: - The keys

    @Test func dropAndMove() async {
        let model = FakeModel()
        model.corrections = ["it should have been in the next build"]
        let s = service(model)
        s.polish(slack)
        await s.waitForModel()
        s.move(1)
        s.toggleFocused()
        #expect(s.session?.fixedText == "it should have been in the build")
        s.move(5)
        #expect(s.session?.focus == 1)
        s.move(-5)
        #expect(s.session?.focus == 0)
    }

    // MARK: - Putting it back

    @Test func replaceWritesBackIntoTheSelection() async {
        let model = FakeModel()
        model.corrections = ["it should have been in the build"]
        let bridge = FakeBridge()
        let s = service(model, bridge)
        s.polish(slack)
        await s.waitForModel()
        #expect(await s.replace() == .replaced)
        #expect(bridge.replaced.first?.text == "it should have been in the build")
        #expect(bridge.replaced.first?.expecting == "it should of been in the build")
        #expect(s.session == nil)
    }

    @Test func aSelectionThatMovedIsCopiedInstead() async {
        let bridge = FakeBridge()
        bridge.replaces = false
        let s = service(FakeModel(), bridge)
        s.polish(slack)
        await s.waitForModel()
        #expect(await s.replace() == .stale)
        #expect(bridge.copied == ["it should of been in the build"])
    }

    @Test func clipboardTextIsCopiedBack() async {
        let bridge = FakeBridge()
        let s = service(FakeModel(), bridge)
        s.polish(SourcedText(text: "I recieve it", origin: .clipboard))
        await s.waitForModel()
        #expect(await s.replace() == .copied)
        #expect(bridge.copied == ["I receive it"])
        #expect(bridge.replaced.isEmpty)
    }

    @Test func closeForgetsTheText() {
        let s = service(FakeModel())
        s.polish(slack)
        s.close()
        #expect(s.session == nil)
    }

    // MARK: - Rewrite

    private let mail = SourcedText(text: "we cant do friday, the API isnt ready, maybe next week?", origin: .selection,
                                   appName: "Mail", bundleId: "com.apple.mail")

    @Test func tabRewritesInTheAppsTone() async {
        let model = FakeModel()
        model.rewrites = ["Unfortunately, Friday won't work: the API isn't ready yet. Could we look at next week instead?"]
        let s = service(model)
        s.polish(mail)
        await s.waitForModel()
        s.switchMode()
        #expect(s.session?.mode == .rewrite(.professional))
        await s.waitForRewrite()
        #expect(s.session?.rewrites.count == 1)
        #expect(s.session?.resultText.hasPrefix("Unfortunately") == true)
        s.switchMode()
        #expect(s.session?.mode == .fixes)
    }

    @Test func aRewriteThatAddsAFactIsNotKept() async {
        let model = FakeModel()
        model.rewrites = ["Friday won't work. I'll confirm by Wednesday.", "Friday won't work; Sam will confirm."]
        let s = service(model)
        s.polish(mail)
        await s.waitForModel()
        s.rewrite(.professional)
        await s.waitForRewrite()
        #expect(s.session?.rewrites.isEmpty == true)
        #expect(s.session?.rewriteNote == "Couldn't rewrite it without adding details you didn't write.")
        #expect(s.session?.resultText == s.session?.fixedText)
    }

    @Test func atMostThreeVersions() async {
        let model = FakeModel()
        model.rewrites = ["One version.", "Two version.", "Three version.", "Four version."]
        let s = service(model)
        s.polish(mail)
        await s.waitForModel()
        s.rewrite(.shorter)
        await s.waitForRewrite()
        for _ in 0..<3 {
            s.anotherVersion()
            await s.waitForRewrite()
        }
        #expect(s.session?.rewrites == ["Two version.", "Three version.", "Four version."])
        #expect(s.session?.rewriteIndex == 2)
        s.showVersion(-1)
        #expect(s.session?.resultText == "Three version.")
    }

    @Test func replaceUsesTheChosenVersion() async {
        let model = FakeModel()
        model.rewrites = ["Friday won't work: the API isn't ready yet."]
        let bridge = FakeBridge()
        let s = service(model, bridge)
        s.polish(mail)
        await s.waitForModel()
        s.rewrite(.shorter)
        await s.waitForRewrite()
        #expect(await s.replace() == .replaced)
        #expect(bridge.replaced.first?.text == "Friday won't work: the API isn't ready yet.")
    }
}
