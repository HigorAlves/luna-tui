import Testing
import Foundation
import CoreMedia
import Speech
@testable import Luna
import LunaCore
import LunaDesign

/// The microphone and the recognizer never run in the test host; what they
/// hand back — runs of text with the time they were said — is read here.
@MainActor
struct SpeechSessionTests {

    @Test func theTestHostNeverListens() async {
        let session = SpeechSession()
        await #expect(throws: SpeechSession.Failure.testHost) { try await session.start(locale: Locale(identifier: "en_US")) }
        #expect(!session.isListening)
    }

    private func said(_ text: String, from start: Double, to end: Double) -> AttributedString {
        var piece = AttributedString(text)
        piece.audioTimeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600),
                                           end: CMTime(seconds: end, preferredTimescale: 600))
        return piece
    }

    @Test func wordsCarryTheirTimes() {
        var result = said("Hello ", from: 0.0, to: 0.4)
        result += said("there", from: 0.5, to: 0.9)
        let words = SpokenWord.words(from: [result])
        #expect(words.map(\.text) == ["Hello", "there"])
        #expect(abs(words[1].start - 0.5) < 0.001)
        #expect(abs(words[1].end - 0.9) < 0.001)
    }

    @Test func aRunOfSeveralWordsSharesItsTime() {
        let words = SpokenWord.words(from: [said("move the demo", from: 1.0, to: 2.5)])
        #expect(words.map(\.text) == ["move", "the", "demo"])
        #expect(abs(words[0].start - 1.0) < 0.001)
        #expect(abs(words[2].end - 2.5) < 0.001)
        #expect(words[1].start >= words[0].end)
    }

    @Test func untimedTextStillCounts() {
        let words = SpokenWord.words(from: [AttributedString("no times here")])
        #expect(words.count == 3)
    }
}
