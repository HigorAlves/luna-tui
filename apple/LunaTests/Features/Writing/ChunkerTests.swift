import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// Long text goes to the on-device model a piece at a time. Every piece fits,
/// and each one's offset puts its fixes back in the right place.
struct ChunkerTests {

    @Test func shortTextIsOneChunk() {
        let chunks = Chunker.chunks("hello there", budget: 100)
        #expect(chunks == [Chunk(text: "hello there", offset: 0)])
    }

    @Test func paragraphsFitAndReassemble() {
        let text = (1...6).map { "Paragraph \($0) has some words in it. And a second sentence here." }
            .joined(separator: "\n\n")
        let chunks = Chunker.chunks(text, budget: 140)
        #expect(chunks.count > 1)
        #expect(chunks.allSatisfy { ($0.text as NSString).length <= 140 })
        #expect(chunks.map(\.text).joined() == text)
        let ns = text as NSString
        #expect(chunks.allSatisfy { ns.substring(with: NSRange(location: $0.offset, length: ($0.text as NSString).length)) == $0.text })
    }

    @Test func aLongParagraphSplitsBySentence() {
        let text = Array(repeating: "This sentence is about forty characters.", count: 6).joined(separator: " ")
        let chunks = Chunker.chunks(text, budget: 100)
        #expect(chunks.allSatisfy { ($0.text as NSString).length <= 100 })
        #expect(chunks.map(\.text).joined() == text)
    }

    @Test func aSentenceLongerThanTheBudgetIsCut() {
        let text = String(repeating: "a", count: 250)
        let chunks = Chunker.chunks(text, budget: 100)
        #expect(chunks.map { ($0.text as NSString).length } == [100, 100, 50])
    }
}
