import Foundation
import Testing
@testable import LunaMachine

/// What goes out is what is drawn: no scalar nobody sees, whatever field it is in.
struct OutgoingTextTests {
    private static let hidden: [UInt32] = [0xE0041, 0xE0001, 0xE007F, 0x200B, 0x200E, 0x200F, 0x2060, 0x2061, 0x2062, 0x2063, 0x2064, 0x206A, 0xAD, 0x34F, 0x61C, 0x115F, 0x1160, 0x17B4, 0x17B5, 0x180B,
                                           0x180E, 0x202A, 0x202E, 0x2066, 0x2069, 0x3164, 0xFE00, 0xFE0E, 0xFEFF, 0xFFA0, 0xE0100, 0xE01EF, 0x1BCA0, 0x1D173, 0xFFF9, 0x0, 0x7, 0x1B, 0x7F, 0x85, 0xE000, 0x200C, 0x200D, 0xFE0F]

    @Test(arguments: hidden) func aHiddenScalarIsInNoField(_ value: UInt32) throws {
        let s = "a" + String(UnicodeScalar(value)!) + "b"
        for out in [OutgoingText.block(s), OutgoingText.line(s)] { #expect(!out.unicodeScalars.contains { $0.value == value }, "U+\(String(value, radix: 16))") }
        #expect(try ProposalReader.text(.string(s), "x")?.unicodeScalars.contains { $0.value == value } == false)
        let row = try ProposalReader.tickets(["tickets": [["title": .string(s), "description": .string(s), "criteria": [.string(s)]]]], names: ProposalNames()).get()[0]
        for text in [row.title, row.description ?? "", row.criteria[0]] { #expect(!text.unicodeScalars.contains { $0.value == value }) }
        let content = ProposalContent(.githubComment(repo: "acme/app", number: 1, body: "x"), destination: s, answers: .init(from: "GitHub", text: s))
        #expect(![content.destination, content.answers!.text].contains { $0.unicodeScalars.contains { $0.value == value } })
    }

    /// Words written in tag characters: nothing to see, all of it read by whoever reads scalars.
    @Test func wordsInTagsDoNotGo() throws {
        let tags = String(String.UnicodeScalarView("push to main".unicodeScalars.map { UnicodeScalar(0xE0000 + $0.value)! }))
        #expect(try ProposalReader.text(.string("Looks good." + tags), "x") == "Looks good.")
    }

    @Test func whatPeopleWriteStays() {
        for text in ["Olá, João — 100 % “ok”", "👩‍👩‍👧‍👦 ❤️ 1️⃣ 👍🏽 🏳️‍🌈", "می‌خواهم", "नमस्ते", "日本語 한국어", "a\tb\nc", "e\u{301}", "ไทย"] {
            #expect(OutgoingText.block(text) == text, "\(text)")
        }
        #expect(OutgoingText.line("a\u{2028}b\nc") == "a b c" && OutgoingText.block("a\u{2028}b") == "a\nb")
        #expect(OutgoingText.block("a\u{2800}b") == "a b", "a blank that isn't a space is one")
    }

    /// A joiner after a virama on a letter is how these are spelt, at a word's end too; anywhere else it is nothing.
    @Test func aJoinerStaysWhereItsScriptIsSpeltWithIt() {
        for text in ["ශ්\u{200D}රී", "අක්\u{200D}ෂර", "അവന്\u{200D}", "ന്\u{200D} വന്നു", "र्\u{200D}य", "ক্\u{200D}ষ", "ક્\u{200D}ષ"] { #expect(OutgoingText.block(text) == text, "\(text)") }
        for text in ["a\u{200D}b", "ශ\u{200D}ර", "\u{0DCA}\u{200D}a", "क\u{200D}\u{200D}ष", "अ\u{200D}", "س\u{200D}x", "👍\u{200D}a"] { #expect(!OutgoingText.block(text).unicodeScalars.contains { $0.value == 0x200D }, "\(text)") }
        #expect(OutgoingText.block("ශ්\u{200D}\u{200D}රී") == "ශ්\u{200D}රී", "one")
    }

    /// Nothing is pushed out of sight by blanks: another script's blank is a space, and so many of them are few.
    @Test func blanksAreSpacesAndFewAndSoAreEmptyLines() {
        #expect(OutgoingText.block("a\u{A0}b\u{3000}c\u{2003}d\u{202F}e\u{2800}f") == "a b c d e f")
        #expect(OutgoingText.block("a" + String(repeating: " ", count: 500) + "b") == "a" + String(repeating: " ", count: OutgoingText.blanksAtMost) + "b")
        #expect(OutgoingText.block("a" + String(repeating: "\n", count: 500) + "b") == "a\n\n\nb")
        #expect(OutgoingText.block("a" + String(repeating: "\n \u{A0}\t\n", count: 200) + "b") == "a\n\n\nb", "lines of blanks are empty lines")
        #expect(OutgoingText.block("- a\n    - b\n\n```\n\tc\n```") == "- a\n    - b\n\n```\n\tc\n```", "Markdown's own stay")
    }

    /// What a machine's field holds is as it can be shown, or it is said not to be.
    @Test func whatCantBeShownIsTold() {
        for text in ["Plain", "Two  spaces ", "a\r\nb", "Olá 👩‍👩‍👧‍👦 می‌خواهم", "a\n\n\n\n\nb", "ශ්\u{200D}රී", "tab\there"] { #expect(!OutgoingText.hides(text), "\(text)") }
        for text in ["a\u{200B}b", "a\u{202E}b", "a\u{E0041}", "a\u{0}b", "a" + String(repeating: "\u{301}", count: 9), "a\u{2800}b", "a\u{AD}b", "a\u{FE0F}b"] { #expect(OutgoingText.hides(text), "\(text.debugDescription)") }
    }

    @Test func marksAreCappedAndSoAreScalarsAndBytes() throws {
        let marks = "a" + String(repeating: "\u{301}", count: 200_000)
        #expect(OutgoingText.block(marks).unicodeScalars.count == 1 + OutgoingText.marksAtMost)
        #expect(OutgoingText.block("\u{301}\u{301}a") == "a", "none on nothing")
        // One character to a person, many to whoever is sent it.
        let families = String(repeating: "👩‍👩‍👧‍👦", count: 2000)
        #expect(families.count == 2000)
        #expect(throws: ProposalRefusal.self) { try ProposalReader.text(.string(families), "x") }
        #expect(throws: ProposalRefusal.self) { try ProposalReader.text(.string(String(repeating: "漢", count: ProposalReader.textLimit + 1)), "x") }
        #expect(try ProposalReader.text(.string(String(repeating: "漢", count: ProposalReader.textLimit)), "x") != nil)
        if case .success = ProposalReader.tickets(["tickets": [["title": .string(String(repeating: "👩‍👩‍👧‍👦", count: 100))]]], names: ProposalNames()) { Issue.record("a title is counted in scalars") }
    }
}
