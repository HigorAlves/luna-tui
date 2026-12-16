import Foundation

/// One word as the recognizer heard it, with when it was said (seconds into the take).
struct SpokenWord: Equatable, Sendable {
    var text: String
    var start: TimeInterval
    var end: TimeInterval
}

/// How a take was spoken. Swift measures it from the recognizer's word
/// timings; the model only writes the stronger version and the tip.
struct SpeechMetrics: Equatable, Sendable {
    enum Pace: Equatable, Sendable { case slow, good, fast }

    var wordsPerMinute: Int
    var pace: Pace
    /// Each filler heard, and how often.
    var fillers: [String: Int]
    var longestPause: TimeInterval
    var repeats: Int
    var seconds: TimeInterval

    var fillerCount: Int { fillers.values.reduce(0, +) }

    /// Most listeners are comfortable between 110 and 160 words a minute.
    static func pace(_ wpm: Int) -> Pace {
        wpm < 110 ? .slow : wpm <= 160 ? .good : .fast
    }

    static func measure(_ words: [SpokenWord], language: String = "en") -> SpeechMetrics {
        guard let first = words.first, let last = words.last else {
            return SpeechMetrics(wordsPerMinute: 0, pace: .slow, fillers: [:], longestPause: 0, repeats: 0, seconds: 0)
        }
        let seconds = max(last.end - first.start, 0.001)
        let wpm = Int((Double(words.count) / (seconds / 60)).rounded())
        let fillerSet = FillerCleaner.fillers(for: language)
        var fillers: [String: Int] = [:]
        var repeats = 0
        var longest: TimeInterval = 0
        for (index, word) in words.enumerated() {
            let bare = FillerCleaner.bare(word.text)
            if fillerSet.contains(bare) { fillers[bare, default: 0] += 1 }
            guard index > 0 else { continue }
            let previous = words[index - 1]
            longest = max(longest, word.start - previous.end)
            if FillerCleaner.bare(previous.text) == bare, !FillerCleaner.doubles.contains(bare) { repeats += 1 }
        }
        return SpeechMetrics(wordsPerMinute: wpm, pace: pace(wpm), fillers: fillers, longestPause: longest,
                             repeats: repeats, seconds: seconds)
    }
}

/// Read-aloud mode: which words of the passage the recognizer didn't hear. A
/// hint about unclear words, not a pronunciation score.
enum ReadAloudCheck {
    /// Indexes into the passage's words.
    static func missed(target: String, heard: String) -> [Int] {
        let t = words(target), h = words(heard)
        // Longest common subsequence: the passage's words the take matched, in order.
        var table = Array(repeating: Array(repeating: 0, count: h.count + 1), count: t.count + 1)
        for i in stride(from: t.count - 1, through: 0, by: -1) {
            for j in stride(from: h.count - 1, through: 0, by: -1) {
                table[i][j] = t[i] == h[j] ? table[i + 1][j + 1] + 1 : max(table[i + 1][j], table[i][j + 1])
            }
        }
        var matched = Set<Int>()
        var i = 0, j = 0
        while i < t.count, j < h.count {
            if t[i] == h[j] { matched.insert(i); i += 1; j += 1 }
            else if table[i + 1][j] >= table[i][j + 1] { i += 1 }
            else { j += 1 }
        }
        // A contraction heard for two words ("I'm" for "I am") covers both.
        let unmatched = (0..<t.count).filter { !matched.contains($0) }
        return unmatched.filter { index in !contractionCovers(index, in: t, heard: h) }
    }

    private static let contractions: [String: [String]] = [
        "i'm": ["i", "am"], "it's": ["it", "is"], "don't": ["do", "not"], "can't": ["can", "not"],
        "we're": ["we", "are"], "you're": ["you", "are"], "isn't": ["is", "not"], "won't": ["will", "not"],
        "that's": ["that", "is"], "let's": ["let", "us"], "i've": ["i", "have"], "i'll": ["i", "will"],
    ]

    private static func contractionCovers(_ index: Int, in target: [String], heard: [String]) -> Bool {
        for (short, long) in contractions where heard.contains(short) {
            for start in max(0, index - 1)...index where start + 1 < target.count {
                if Array(target[start...(start + 1)]) == long { return true }
            }
        }
        return false
    }

    static func words(_ text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace).map { FillerCleaner.bare(String($0)) }.filter { !$0.isEmpty }
    }
}

/// The model's tidy pass is kept only when it kept the speaker's words: at
/// least 85 % of each side's words are found in the other.
enum TidyGuard {
    static let share = 0.85

    static func accepts(cleaned: String, tidied: String) -> Bool {
        let a = ReadAloudCheck.words(cleaned), b = ReadAloudCheck.words(tidied)
        guard !a.isEmpty, !b.isEmpty else { return false }
        return covered(a, by: b) >= share && covered(b, by: a) >= share
    }

    private static func covered(_ words: [String], by other: [String]) -> Double {
        var pool: [String: Int] = [:]
        for w in other { pool[w, default: 0] += 1 }
        var hits = 0
        for w in words where (pool[w] ?? 0) > 0 {
            pool[w]! -= 1
            hits += 1
        }
        return Double(hits) / Double(words.count)
    }
}
