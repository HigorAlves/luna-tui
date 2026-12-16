import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

@MainActor
struct AskVoiceTests {
    final class Source: SpeechSource {
        var volatileText = "", settledText = "", level: Float = 0
        var started = 0, stopped = 0
        var take = SpokenTake(text: "arrange my windows", words: [], seconds: 1.2)
        /// What opening the microphone throws, if anything.
        var startError: Error?
        func start(locale: Locale) async throws {
            if let startError { throw startError }
            started += 1
        }
        func stop() async -> SpokenTake { stopped += 1; return take }
    }

    /// A source written before settled words existed, as `SpeakControllerTests`' is.
    final class OlderSource: SpeechSource {
        var volatileText = "", level: Float = 0
        func start(locale: Locale) async throws {}
        func stop() async -> SpokenTake { SpokenTake(text: "", words: [], seconds: 0) }
    }

    @Test func settledWordsDefaultToNone() {
        #expect(OlderSource().settledText == "")
        #expect(SpeechSession().settledText == "")
    }

    @Test func aTakeGivesItsWords() async {
        let source = Source()
        source.settledText = "arrange my"; source.volatileText = "windows"
        let voice = AskVoice(source: source, isBusy: { false })
        await voice.begin()
        #expect(voice.isListening)
        #expect(voice.settled == "arrange my" && voice.volatile == "windows")
        #expect(await voice.end() == "arrange my windows")
        #expect(source.stopped == 1 && !voice.isListening)
        #expect(await voice.end() == nil, "a second key-up ends nothing")
        #expect(source.stopped == 1)
    }

    @Test func aTapIsNotATake() async {
        let source = Source(); source.take = SpokenTake(text: "a", words: [], seconds: 0.2)
        let voice = AskVoice(source: source, isBusy: { false })
        await voice.begin()
        #expect(await voice.end() == nil)
        #expect(source.stopped == 1)
    }

    @Test func silenceIsNotATake() async {
        let source = Source(); source.take = SpokenTake(text: "  ", words: [], seconds: 3)
        let voice = AskVoice(source: source, isBusy: { false })
        await voice.begin()
        #expect(await voice.end() == nil)
        #expect(source.stopped == 1)
    }

    @Test func oneTakeAtATime() async {
        let source = Source()
        let voice = AskVoice(source: source, isBusy: { true })
        await voice.begin()
        #expect(source.started == 0 && !voice.isListening)
    }

    @Test func cancelStopsTheMicrophone() async {
        let source = Source()
        let voice = AskVoice(source: source, isBusy: { false })
        await voice.begin()
        await voice.cancel()
        #expect(source.stopped == 1 && !voice.isListening)
    }

    @Test func aLostKeyUpEndsTheTakeAtFiveMinutes() async {
        let source = Source()
        var slept: [TimeInterval] = []
        var ended: [String?] = []
        let voice = AskVoice(source: source, isBusy: { false }, sleep: { slept.append($0) })
        voice.onEnded = { ended.append($0) }
        await voice.begin()
        await voice.waitForCap()
        #expect(slept == [SpeakController.longest])
        #expect(source.stopped == 1 && !voice.isListening)
        #expect(ended == ["arrange my windows"])
    }

    /// A take a click left listening (the chat's mic) has no key to let go
    /// of: it ends at a minute, not five.
    @Test func aLatchedTakeEndsAtAMinute() async {
        let source = Source()
        var slept: [TimeInterval] = []
        var ended: [String?] = []
        let voice = AskVoice(source: source, isBusy: { false }, sleep: { slept.append($0) })
        voice.onEnded = { ended.append($0) }
        #expect(voice.open())
        voice.latch()
        #expect(await voice.opened())
        await voice.waitForCap()
        #expect(AskVoice.latchedLongest == 60)
        #expect(slept == [AskVoice.latchedLongest], "the minute, never the five")
        #expect(source.stopped == 1 && !voice.isListening)
        #expect(ended == ["arrange my windows"])

        // The next take is held again: five minutes.
        slept = []
        await voice.begin()
        await voice.waitForCap()
        #expect(slept == [SpeakController.longest])
    }

    /// Latched once the microphone is on: its five minutes become a minute.
    @Test func latchingAnOpenTakeShortensItsCap() async {
        let source = Source()
        var slept: [TimeInterval] = []
        var ended = 0
        // The five minutes wait until cancelled; the minute is up at once.
        let voice = AskVoice(source: source, isBusy: { false }, sleep: { s in
            slept.append(s)
            while s > AskVoice.latchedLongest, !Task.isCancelled { await Task.yield() }
        })
        voice.onEnded = { _ in ended += 1 }
        #expect(await voice.begin())
        await Task.yield()
        voice.latch()
        await voice.waitForCap()
        #expect(slept.last == AskVoice.latchedLongest)
        #expect(!voice.isListening && ended == 1, "ended once, by the minute")
    }

    @Test func aKeyUpInTimeCancelsTheCap() async {
        let source = Source()
        var ended = 0
        let voice = AskVoice(source: source, isBusy: { false }, sleep: { _ in await Task.yield() })
        voice.onEnded = { _ in ended += 1 }
        await voice.begin()
        _ = await voice.end()
        await voice.waitForCap()
        #expect(source.stopped == 1 && ended == 0)
    }
}
