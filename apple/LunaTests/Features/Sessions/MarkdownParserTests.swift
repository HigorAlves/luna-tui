import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// The block parser. Everything Claude writes goes through this, so a wrong
/// rule does not error — it quietly renders structure as punctuation.
struct MarkdownParserTests {

    // MARK: - Code

    @Test func fencedCodeIsOneBlockWithItsLanguage() {
        let blocks = MarkdownParser.parse("""
        before
        ```swift
        let x = 1
        let y = 2
        ```
        after
        """)
        #expect(blocks.count == 3)
        #expect(blocks[1] == .code(language: "swift", code: "let x = 1\nlet y = 2"))
    }

    @Test func codeWithoutALanguageStillParses() {
        let blocks = MarkdownParser.parse("```\nplain\n```")
        #expect(blocks == [.code(language: nil, code: "plain")])
    }

    /// A truncated reply can end mid-fence; the rest must not become prose.
    @Test func anUnterminatedFenceRunsToTheEnd() {
        let blocks = MarkdownParser.parse("```swift\nlet x = 1\nlet y = 2")
        #expect(blocks == [.code(language: "swift", code: "let x = 1\nlet y = 2")])
    }

    @Test func markdownInsideCodeIsNotInterpreted() {
        let blocks = MarkdownParser.parse("```\n# not a heading\n- not a bullet\n```")
        #expect(blocks == [.code(language: nil, code: "# not a heading\n- not a bullet")])
    }

    @Test func blankLinesInsideCodeAreKept() {
        let blocks = MarkdownParser.parse("```\na\n\nb\n```")
        #expect(blocks == [.code(language: nil, code: "a\n\nb")])
    }

    // MARK: - Headings

    @Test func headingsCarryTheirLevel() {
        #expect(MarkdownParser.parse("# One") == [.heading(level: 1, text: "One")])
        #expect(MarkdownParser.parse("### Three") == [.heading(level: 3, text: "Three")])
    }

    @Test func aHashWithoutASpaceIsNotAHeading() {
        #expect(MarkdownParser.parse("#hashtag") == [.paragraph("#hashtag")])
    }

    // MARK: - Lists

    @Test func bulletsGroupIntoOneBlock() {
        let blocks = MarkdownParser.parse("- one\n- two\n- three")
        #expect(blocks == [.bullets(["one", "two", "three"])])
    }

    @Test func allThreeBulletMarkersWork() {
        #expect(MarkdownParser.parse("- a\n* b\n+ c") == [.bullets(["a", "b", "c"])])
    }

    @Test func numberedListsGroupAndKeepOrder() {
        #expect(MarkdownParser.parse("1. first\n2. second") == [.numbered(["first", "second"])])
        #expect(MarkdownParser.parse("1) a\n2) b") == [.numbered(["a", "b"])])
    }

    @Test func switchingListStyleStartsANewBlock() {
        let blocks = MarkdownParser.parse("- a\n1. b")
        #expect(blocks == [.bullets(["a"]), .numbered(["b"])])
    }

    /// `*emphasis*` and `---` both start with list-ish characters.
    @Test func emphasisAndRulesAreNotBullets() {
        #expect(MarkdownParser.parse("*emphasised*") == [.paragraph("*emphasised*")])
        #expect(MarkdownParser.parse("---") == [.rule])
    }

    // MARK: - Quotes, rules, tables

    @Test func blockquotesAreRecognised() {
        #expect(MarkdownParser.parse("> quoted") == [.quote("quoted")])
    }

    @Test func tableRowsStayTogetherAndVerbatim() {
        let md = "| a | b |\n|---|---|\n| 1 | 2 |"
        #expect(MarkdownParser.parse(md) == [.table(["| a | b |", "|---|---|", "| 1 | 2 |"])])
    }

    /// Prose often contains a pipe; a table row has one at both ends.
    @Test func proseContainingAPipeIsNotATable() {
        #expect(MarkdownParser.parse("run a | b to pipe") == [.paragraph("run a | b to pipe")])
    }

    // MARK: - Paragraphs

    @Test func blankLinesSeparateParagraphs() {
        let blocks = MarkdownParser.parse("first para\n\nsecond para")
        #expect(blocks == [.paragraph("first para"), .paragraph("second para")])
    }

    @Test func softWrappedLinesStayInOneParagraph() {
        #expect(MarkdownParser.parse("one\ntwo") == [.paragraph("one\ntwo")])
    }

    @Test func emptyInputProducesNothing() {
        #expect(MarkdownParser.parse("").isEmpty)
        #expect(MarkdownParser.parse("\n\n  \n").isEmpty)
    }

    // MARK: - Inline

    @Test func inlineMarkupIsStrippedFromTheRenderedText() {
        let bold = MarkdownParser.inline("a **bold** word")
        #expect(String(bold.characters) == "a bold word", "markers must not survive as punctuation")

        let code = MarkdownParser.inline("use `let x` here")
        #expect(String(code.characters) == "use let x here")
    }

    @Test func inlineKeepsSoftLineBreaks() {
        let s = MarkdownParser.inline("line one\nline two")
        #expect(String(s.characters).contains("\n"), "the full parser would collapse this")
    }

    @Test func inlineFallsBackRatherThanLosingText() {
        let weird = "unclosed **bold and a [link"
        #expect(!String(MarkdownParser.inline(weird).characters).isEmpty)
    }

    // MARK: - A real reply

    @Test func aTypicalReplyParsesIntoTheRightShape() {
        let blocks = MarkdownParser.parse("""
        ## The fix

        Two things changed:

        - the container now fills
        - markdown renders

        ```swift
        let isTall = true
        ```

        > worth knowing
        """)
        // heading, paragraph, bullets, code, quote — blank lines separate, they
        // do not themselves become blocks.
        #expect(blocks.count == 5)
        #expect(blocks[0] == .heading(level: 2, text: "The fix"))
        #expect(blocks[1] == .paragraph("Two things changed:"))
        #expect(blocks[2] == .bullets(["the container now fills", "markdown renders"]))
        #expect(blocks[3] == .code(language: "swift", code: "let isTall = true"))
        #expect(blocks[4] == .quote("worth knowing"))
    }
}

/// GitHub-style tables as a grid (Labs: Session tools, pin 22).
struct MarkdownTableTests {
    @Test func aTableWithItsRuleIsAGrid() throws {
        let rows = ["| Event | Releases | Since |", "|---|:--:|---:|", "| `Stop` | Yes, unless | 0.1.9 |", "| UserPromptSubmit | Yes |"]
        let grid = try #require(MarkdownParser.tableCells(rows))
        #expect(grid.header == ["Event", "Releases", "Since"])
        #expect(grid.rows == [["`Stop`", "Yes, unless", "0.1.9"], ["UserPromptSubmit", "Yes", ""]], "a short row is padded")
    }

    @Test func rowsWithoutTheRuleStayAsTheyWere() {
        #expect(MarkdownParser.tableCells(["| a | b |", "| c | d |"]) == nil)
        #expect(MarkdownParser.tableCells(["| a |"]) == nil)
    }
}
