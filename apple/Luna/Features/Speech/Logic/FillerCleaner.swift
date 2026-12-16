import Foundation

/// What clean-up made of a transcript, and what it took out.
struct CleanedSpeech: Equatable, Sendable {
    var text: String
    var fillers: Int
    var repeats: Int
    var corrections: Int
}

/// Speech turned into text keeps the speaker's words and loses the noise:
/// filler sounds, an opener like "so" or "basically", a word said twice, and a
/// word corrected on the fly ("Tuesday, no, Thursday"). Everything else stays;
/// the model's tidy pass (punctuation, "like" used as a filler) comes after,
/// and only when `TidyGuard` agrees it kept the words.
enum FillerCleaner {

    /// Sounds that are never words.
    static func fillers(for language: String) -> Set<String> {
        language.hasPrefix("pt") ? ["hum", "hmm", "ã", "ahn", "éé", "ééé"] : ["um", "uh", "erm", "er", "uhm", "hmm", "mm"]
    }

    /// Words that are fillers only before a comma or at the very end ("tipo,", "né").
    static func softFillers(for language: String) -> Set<String> {
        language.hasPrefix("pt") ? ["tipo", "é", "né"] : []
    }

    /// Openers dropped at the start of a sentence.
    static func openers(for language: String) -> Set<String> {
        language.hasPrefix("pt") ? ["então", "assim"] : ["so", "basically", "well"]
    }

    static func correctionMarkers(for language: String) -> Set<String> {
        language.hasPrefix("pt") ? ["não", "desculpa"] : ["no", "sorry"]
    }

    /// Words a sentence may say twice in a row on purpose.
    static let doubles: Set<String> = ["had", "that"]

    static func clean(_ transcript: String, language: String = "en") -> CleanedSpeech {
        var words = transcript.split(whereSeparator: \.isWhitespace).map(String.init)
        var fillers = 0, repeats = 0, corrections = 0

        // 1. "A, no, B": A was a slip. Only one word for one word of the same shape.
        let markers = correctionMarkers(for: language)
        var i = 0
        while i + 2 < words.count {
            let a = words[i], marker = words[i + 1], b = words[i + 2]
            if a.hasSuffix(","), marker.hasSuffix(","), markers.contains(bare(marker)), sameShape(stripped(a), stripped(b)) {
                words.removeSubrange(i...(i + 1))
                corrections += 1
                continue
            }
            i += 1
        }

        // 2. Fillers, soft fillers and openers.
        let hard = Self.fillers(for: language), soft = softFillers(for: language), open = openers(for: language)
        var kept: [String] = []
        for (index, word) in words.enumerated() {
            let w = bare(word)
            let startsSentence = kept.isEmpty || kept.last.map { [".", "!", "?"].contains($0.last ?? " ") } == true
            let isLast = index == words.count - 1
            if hard.contains(w) || (open.contains(w) && startsSentence)
                || (soft.contains(w) && (word.hasSuffix(",") || isLast)) {
                fillers += 1
                // A comma that belonged to the filler moves to nothing; a full stop stays on the word before.
                if let end = word.last, [".", "!", "?"].contains(end), let last = kept.indices.last {
                    kept[last] = kept[last].trimmingCharacters(in: CharacterSet(charactersIn: ",")) + String(end)
                }
                continue
            }
            kept.append(word)
        }

        // 3. A word said twice in a row.
        var out: [String] = []
        for word in kept {
            if let last = out.last, bare(last) == bare(word), !doubles.contains(bare(word)) {
                out[out.count - 1] = word
                repeats += 1
                continue
            }
            out.append(word)
        }

        var text = out.joined(separator: " ")
        while text.hasPrefix(",") { text = String(text.dropFirst()).trimmingCharacters(in: .whitespaces) }
        if text.hasSuffix(",") { text.removeLast() }
        return CleanedSpeech(text: text, fillers: fillers, repeats: repeats, corrections: corrections)
    }

    /// The word without punctuation around it, lowercased.
    static func bare(_ word: String) -> String {
        word.trimmingCharacters(in: .punctuationCharacters).lowercased()
    }

    /// The word without punctuation around it, as said.
    static func stripped(_ word: String) -> String {
        word.trimmingCharacters(in: .punctuationCharacters)
    }

    /// Both capitalised, both numbers, or both lowercase.
    private static func sameShape(_ a: String, _ b: String) -> Bool {
        guard let fa = a.first, let fb = b.first else { return false }
        if fa.isNumber || fb.isNumber { return fa.isNumber && fb.isNumber }
        return fa.isUppercase == fb.isUppercase && a != b
    }
}
