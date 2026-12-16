import Testing
@testable import Luna
import LunaCore
import LunaDesign

/// Speech turned into text keeps the speaker's words and loses the noise:
/// fillers, a word said twice, a word corrected on the fly.
struct FillerCleanerTests {

    @Test func fillersRepeatsAndOpeners() {
        let r = FillerCleaner.clean("so um basically I think we should uh move the demo to Thursday because the build isn't isn't ready yet")
        #expect(r.text == "I think we should move the demo to Thursday because the build isn't ready yet")
        #expect(r.fillers == 4)
        #expect(r.repeats == 1)
    }

    @Test func aWordCorrectedOnTheFly() {
        let r = FillerCleaner.clean("let's meet on Tuesday, no, Thursday")
        #expect(r.text == "let's meet on Thursday")
        #expect(r.corrections == 1)
        #expect(FillerCleaner.clean("vamos na terça, não, quinta", language: "pt").text == "vamos na quinta")
    }

    @Test func portugueseFillers() {
        #expect(FillerCleaner.clean("tipo, é, a gente vai, né", language: "pt").text == "a gente vai")
    }

    @Test func grammaticalDoublesStay() {
        #expect(FillerCleaner.clean("she had had enough").text == "she had had enough")
    }

    @Test func soInsideASentenceStays() {
        #expect(FillerCleaner.clean("it was late so we left").text == "it was late so we left")
    }

    @Test func aDifferentWordAfterNoIsNotACorrection() {
        #expect(FillerCleaner.clean("I said no, thanks").text == "I said no, thanks")
    }
}

struct SpeechMetricsTests {
    /// `n` evenly spaced words over `seconds`, with one longer gap before word `pauseAt`.
    private func words(_ n: Int, over seconds: Double, pauseAt: Int? = nil, pause: Double = 0) -> [SpokenWord] {
        let step = (seconds - pause) / Double(n)
        var t = 0.0
        return (0..<n).map { i in
            if i == pauseAt { t += pause }
            defer { t += step }
            return SpokenWord(text: "word", start: t, end: t + step)
        }
    }

    @Test func pace() {
        let m = SpeechMetrics.measure(words(40, over: 15))
        #expect(m.wordsPerMinute == 160)
        #expect(m.pace == .good)
        #expect(SpeechMetrics.measure(words(57, over: 20)).pace == .fast)
        #expect(SpeechMetrics.measure(words(30, over: 20)).pace == .slow)
    }

    @Test func longestPause() {
        let m = SpeechMetrics.measure(words(20, over: 12, pauseAt: 10, pause: 2.4))
        #expect(abs(m.longestPause - 2.4) < 0.01)
    }

    @Test func fillersAndRepeats() {
        let said = ["so", "um", "I", "I", "think", "uh", "yes"].enumerated().map {
            SpokenWord(text: $0.element, start: Double($0.offset), end: Double($0.offset) + 0.5)
        }
        let m = SpeechMetrics.measure(said)
        #expect(m.fillers == ["um": 1, "uh": 1])
        #expect(m.repeats == 1)
    }

    @Test func nothingSaid() {
        #expect(SpeechMetrics.measure([]).wordsPerMinute == 0)
    }
}

struct ReadAloudAndTidyTests {
    @Test func missedWords() {
        #expect(ReadAloudCheck.missed(target: "Today I am on the export screen", heard: "today I'm on the screen") == [5])
        #expect(ReadAloudCheck.missed(target: "Hello there", heard: "hello there").isEmpty)
    }

    @Test func tidyKeepsTheWords() {
        #expect(TidyGuard.accepts(cleaned: "i think we should move it", tidied: "I think we should move it."))
        #expect(!TidyGuard.accepts(cleaned: "move the demo", tidied: "Let's move the demo to next Thursday at noon."))
        #expect(!TidyGuard.accepts(cleaned: "we should move the demo to thursday", tidied: "Move it."))
    }
}
