import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// A take, from key down to key up: dictation comes back clean with the
/// speaker's words; practice comes back measured, with a stronger version.
@MainActor
struct SpeakControllerTests {

    final class FakeSource: SpeechSource {
        var volatileText = ""
        var level: Float = 0
        var take = SpokenTake(text: "", words: [], seconds: 0)
        private(set) var started = 0
        private(set) var stopped = 0
        func start(locale: Locale) async throws { started += 1 }
        func stop() async -> SpokenTake { stopped += 1; return take }
    }

    final class TidyModel: WritingModel {
        var tidied: String?
        func correct(_ text: String, context: WritingContext) async throws -> ModelCorrection { ModelCorrection(corrected: text, tone: []) }
        func explain(_ changes: [(original: String, replacement: String)], in text: String,
                     context: WritingContext) async throws -> [Int: ModelExplanation] { [:] }
        func rewrite(_ text: String, tone: Tone, target: String?, context: WritingContext) async throws -> String { "Formal: " + text }
        func tidy(_ transcript: String, context: WritingContext) async throws -> String { tidied ?? transcript }
        func coach(_ transcript: String, context: WritingContext) async throws -> (better: String, tip: String) {
            ("Yesterday I fixed the login bug.", "Stop at each full stop.")
        }
        func lesson(rule: String, example: String?, context: WritingContext) async throws -> Lesson {
            Lesson(rule: rule, title: "", text: "", drills: [], answers: [])
        }
    }

    private func words(_ text: String, seconds: Double) -> [SpokenWord] {
        let parts = text.split(separator: " ").map(String.init)
        let step = seconds / Double(parts.count)
        return parts.enumerated().map { SpokenWord(text: $0.element, start: Double($0.offset) * step, end: Double($0.offset + 1) * step) }
    }

    private func controller(_ source: FakeSource, _ model: TidyModel = TidyModel()) -> SpeakController {
        SpeakController(source: source, model: model,
                        context: { WritingContext(language: "en", englishVariant: .us, engine: .onDevice) })
    }

    /// Ask Luna's take has the microphone: Writing's talk key opens no
    /// second session beside it, and leaves nothing behind to show.
    @Test func aTakeOfAsksKeepsTheMicrophone() async {
        let source = FakeSource()
        var askListening = true
        let speak = SpeakController(source: source, model: TidyModel(),
                                    context: { WritingContext(language: "en", englishVariant: .us, engine: .onDevice) },
                                    isBusy: { askListening })
        #expect(speak.microphoneIsBusy)
        await speak.begin(mode: .dictate)
        #expect(source.started == 0 && speak.phase == .idle)
        askListening = false
        await speak.begin(mode: .dictate)
        #expect(source.started == 1 && speak.phase == .listening)
    }

    /// Ask's take is refused only while Writing's microphone is on, not
    /// while a dictation or practice result is shown.
    @Test func onlyAListeningTakeHoldsTheMicrophone() async {
        let source = FakeSource()
        source.take = SpokenTake(text: "hello there", words: words("hello there", seconds: 2), seconds: 2)
        let speak = controller(source)
        #expect(!speak.isListening)
        await speak.begin(mode: .dictate)
        #expect(speak.isListening)
        await speak.finish()
        #expect(speak.isActive && !speak.isListening, "a result shows; the microphone is off")
    }

    @Test func dictationComesBackCleanAndTidied() async {
        let source = FakeSource()
        let said = "so um I think we should uh move the demo to Thursday because the build isn't isn't ready yet"
        source.take = SpokenTake(text: said, words: words(said, seconds: 6), seconds: 6)
        let model = TidyModel()
        model.tidied = "I think we should move the demo to Thursday, because the build isn't ready yet."
        let speak = controller(source, model)
        await speak.begin(mode: .dictate)
        #expect(speak.phase == .listening)
        await speak.finish()
        guard case .dictated(let d) = speak.phase else { Issue.record("not dictated: \(speak.phase)"); return }
        #expect(d.text == "I think we should move the demo to Thursday, because the build isn't ready yet.")
        #expect(d.fillers == 3)
        #expect(d.repeats == 1)
    }

    @Test func aTidyThatAddsWordsIsNotUsed() async {
        let source = FakeSource()
        let said = "move the demo to thursday"
        source.take = SpokenTake(text: said, words: words(said, seconds: 2), seconds: 2)
        let model = TidyModel()
        model.tidied = "Let's move the demo to next Thursday at noon, as we agreed with the client."
        let speak = controller(source, model)
        await speak.begin(mode: .dictate)
        await speak.finish()
        guard case .dictated(let d) = speak.phase else { Issue.record("not dictated"); return }
        #expect(d.text == "move the demo to thursday")
    }

    @Test func practiceIsMeasured() async {
        let source = FakeSource()
        let said = "um yesterday I I fixed the login bug and um today I am on the export screen"
        source.take = SpokenTake(text: said, words: words(said, seconds: 6), seconds: 6)
        let speak = controller(source)
        await speak.begin(mode: .practice)
        await speak.finish()
        guard case .practiced(let p) = speak.phase else { Issue.record("not practiced"); return }
        #expect(p.metrics.wordsPerMinute == 170)
        #expect(p.metrics.fillers == ["um": 2])
        #expect(p.metrics.repeats == 1)
        #expect(p.better == "Yesterday I fixed the login bug.")
        #expect(p.missed == nil)
    }

    @Test func readingAloudMarksTheWordsNotHeard() async {
        let source = FakeSource()
        let said = "yesterday I fixed the bug"
        source.take = SpokenTake(text: said, words: words(said, seconds: 2), seconds: 2)
        let speak = controller(source)
        speak.readAloud = "Yesterday I fixed the login bug."
        await speak.begin(mode: .practice)
        await speak.finish()
        guard case .practiced(let p) = speak.phase else { Issue.record("not practiced"); return }
        #expect(p.missed == [4])
    }

    @Test func aTooShortTakeIsIgnored() async {
        let source = FakeSource()
        source.take = SpokenTake(text: "", words: [], seconds: 0.2)
        let speak = controller(source)
        await speak.begin(mode: .dictate)
        await speak.finish()
        #expect(speak.phase == .idle)
    }

    @Test func theCountLineSaysWhatWentAndWhatStayed() {
        #expect(SpeakIslandView.removedLine(fillers: 4, repeats: 1) == "4 fillers and 1 repeat removed · your words kept")
        #expect(SpeakIslandView.removedLine(fillers: 1, repeats: 0) == "1 filler removed · your words kept")
        #expect(SpeakIslandView.removedLine(fillers: 0, repeats: 0) == "Your words, punctuated")
    }

    @Test func resettingMidTakeStopsTheMicrophone() async {
        let source = FakeSource()
        let speak = controller(source)
        await speak.begin(mode: .dictate)
        await speak.cancelTake()
        #expect(source.stopped == 1)
        #expect(speak.phase == .idle)
        await speak.begin(mode: .dictate)
        speak.startPractice()
        await speak.waitForCancel()
        #expect(source.stopped == 2)
    }

    @Test func aTakeHasAnEnd() {
        #expect(SpeakController.longest == 300)
    }
}
