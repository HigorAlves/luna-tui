import SwiftUI

// MARK: - Blocks

/// One structural piece of a markdown document.
///
/// Deliberately shallow: Claude's replies in a notch-sized panel are
/// paragraphs, lists, fenced code and the occasional table. Nested lists and
/// reference links are not worth the parser they would cost here.
public enum MarkdownBlock: Equatable, Identifiable {
    case heading(level: Int, text: String)
    case paragraph(String)
    case bullets([String])
    case numbered([String])
    case code(language: String?, code: String)
    case quote(String)
    /// Kept verbatim and monospaced — wrapping a table destroys its alignment.
    case table([String])
    case rule

    public var id: String {
        switch self {
        case .heading(let l, let t): return "h\(l)-\(t)"
        case .paragraph(let t):      return "p-\(t)"
        case .bullets(let i):        return "ul-\(i.joined())"
        case .numbered(let i):       return "ol-\(i.joined())"
        case .code(let lang, let c): return "code-\(lang ?? "")-\(c)"
        case .quote(let t):          return "q-\(t)"
        case .table(let r):          return "tbl-\(r.joined())"
        case .rule:                  return "hr"
        }
    }
}

// MARK: - Parser

public enum MarkdownParser {

    /// Splits markdown into blocks. Pure, and the only place the rules live.
    public static func parse(_ text: String) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var paragraph: [String] = []
        var bullets: [String] = []
        var numbered: [String] = []
        var table: [String] = []

        func flushParagraph() {
            guard !paragraph.isEmpty else { return }
            blocks.append(.paragraph(paragraph.joined(separator: "\n")))
            paragraph = []
        }
        func flushLists() {
            if !bullets.isEmpty { blocks.append(.bullets(bullets)); bullets = [] }
            if !numbered.isEmpty { blocks.append(.numbered(numbered)); numbered = [] }
        }
        func flushTable() {
            if !table.isEmpty { blocks.append(.table(table)); table = [] }
        }
        func flushAll() { flushParagraph(); flushLists(); flushTable() }

        let lines = text.components(separatedBy: "\n")
        var i = 0
        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            // Fenced code. An unterminated fence runs to the end rather than
            // swallowing the rest as prose.
            if trimmed.hasPrefix("```") {
                flushAll()
                let language = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                var body: [String] = []
                i += 1
                while i < lines.count,
                      !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    body.append(lines[i])
                    i += 1
                }
                i += 1   // closing fence
                blocks.append(.code(language: language.isEmpty ? nil : language,
                                    code: body.joined(separator: "\n")))
                continue
            }

            if trimmed.isEmpty {
                flushAll()
                i += 1
                continue
            }

            // Horizontal rule before heading: "---" is not a heading.
            if trimmed == "---" || trimmed == "***" || trimmed == "___" {
                flushAll()
                blocks.append(.rule)
                i += 1
                continue
            }

            if trimmed.hasPrefix("#") {
                let hashes = trimmed.prefix { $0 == "#" }.count
                if hashes <= 6, trimmed.dropFirst(hashes).hasPrefix(" ") {
                    flushAll()
                    blocks.append(.heading(
                        level: hashes,
                        text: String(trimmed.dropFirst(hashes)).trimmingCharacters(in: .whitespaces)
                    ))
                    i += 1
                    continue
                }
            }

            if trimmed.hasPrefix("> ") || trimmed == ">" {
                flushAll()
                blocks.append(.quote(String(trimmed.dropFirst(1)).trimmingCharacters(in: .whitespaces)))
                i += 1
                continue
            }

            // A table row needs a pipe at both ends to avoid eating prose that
            // merely contains a pipe.
            if trimmed.hasPrefix("|") && trimmed.hasSuffix("|") && trimmed.count > 2 {
                flushParagraph(); flushLists()
                table.append(trimmed)
                i += 1
                continue
            }

            if let item = bulletItem(trimmed) {
                flushParagraph(); flushTable()
                if !numbered.isEmpty { blocks.append(.numbered(numbered)); numbered = [] }
                bullets.append(item)
                i += 1
                continue
            }

            if let item = numberedItem(trimmed) {
                flushParagraph(); flushTable()
                if !bullets.isEmpty { blocks.append(.bullets(bullets)); bullets = [] }
                numbered.append(item)
                i += 1
                continue
            }

            flushLists(); flushTable()
            paragraph.append(trimmed)
            i += 1
        }

        flushAll()
        return blocks
    }

    /// `- item`, `* item`, `+ item` — but not `*emphasis*` or a `---` rule.
    public static func bulletItem(_ line: String) -> String? {
        for marker in ["- ", "* ", "+ "] where line.hasPrefix(marker) {
            let rest = String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            return rest.isEmpty ? nil : rest
        }
        return nil
    }

    /// `1. item`, `12) item`.
    public static func numberedItem(_ line: String) -> String? {
        let digits = line.prefix { $0.isNumber }
        guard !digits.isEmpty, digits.count <= 3 else { return nil }
        let rest = line.dropFirst(digits.count)
        guard rest.hasPrefix(". ") || rest.hasPrefix(") ") else { return nil }
        let item = String(rest.dropFirst(2)).trimmingCharacters(in: .whitespaces)
        return item.isEmpty ? nil : item
    }

    /// A GitHub-style table as a grid (Labs: Session tools): the header, then
    /// the rows padded to its width. Nil without the `|---|` rule under the
    /// header: such rows stay as they were written.
    public static func tableCells(_ rows: [String]) -> (header: [String], rows: [[String]])? {
        guard rows.count >= 2 else { return nil }
        func cells(_ row: String) -> [String] {
            var inner = row.trimmingCharacters(in: .whitespaces)
            if inner.hasPrefix("|") { inner.removeFirst() }
            if inner.hasSuffix("|") { inner.removeLast() }
            return inner.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
        }
        let rule = cells(rows[1])
        guard rule.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0 == "-" || $0 == ":" } && $0.contains("-") }) else { return nil }
        let header = cells(rows[0])
        let body = rows.dropFirst(2).map { row -> [String] in
            let c = cells(row)
            return Array((c + Array(repeating: "", count: max(0, header.count - c.count))).prefix(header.count))
        }
        return (header, Array(body))
    }

    /// Inline markdown — bold, italic, code spans, links.
    ///
    /// `inlineOnlyPreservingWhitespace` is what keeps soft line breaks; the
    /// full parser collapses them into one run.
    public static func inline(_ text: String) -> AttributedString {
        (try? AttributedString(
            markdown: text,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        )) ?? AttributedString(text)
    }
}

// MARK: - Parsed once

/// A text parsed: its blocks, and each run of inline markdown in them.
public struct MarkdownDocument {
    /// A table's cells, worked out with the document (`MarkdownParser.tableCells`).
    public struct Grid {
        public let header: [String]
        public let rows: [[String]]

        public init(header: [String], rows: [[String]]) {
            self.header = header
            self.rows = rows
        }
    }

    public let blocks: [MarkdownBlock]
    private let runs: [String: AttributedString]
    private let grids: [String: Grid]

    public init(_ text: String) {
        blocks = MarkdownParser.parse(text)
        var runs: [String: AttributedString] = [:]
        var grids: [String: Grid] = [:]
        for block in blocks {
            switch block {
            case .heading(_, let run), .paragraph(let run), .quote(let run):
                runs[run] = MarkdownParser.inline(run)
            case .bullets(let items), .numbered(let items):
                for item in items { runs[item] = MarkdownParser.inline(item) }
            case .table(let rows):
                if let cells = MarkdownParser.tableCells(rows) {
                    grids[rows.joined(separator: "\n")] = Grid(header: cells.header, rows: cells.rows)
                    for cell in cells.header + cells.rows.joined() where runs[cell] == nil { runs[cell] = MarkdownParser.inline(cell) }
                }
            case .code, .rule:
                break
            }
        }
        self.runs = runs
        self.grids = grids
    }

    /// Every run of inline markdown in the document: what a reply's links are looked for in.
    public var runTexts: [String] { Array(runs.keys) }

    /// A table's grid, nil when its rows have no rule under the header.
    public func grid(_ rows: [String]) -> Grid? { grids[rows.joined(separator: "\n")] }

    /// A run of this document's inline markdown, attributed.
    public func inline(_ run: String) -> AttributedString {
        runs[run] ?? MarkdownParser.inline(run)
    }
}

/// Documents by their text, so a message is parsed once however often its
/// bubble's body runs. It used to be parsed there, block by block: a session
/// shows forty bubbles, and every hook event ran every one of them again.
@MainActor
public final class MarkdownCache {
    /// Room for two sessions' threads; the oldest text goes first.
    public static let shared = MarkdownCache(limit: 2 * 40) // twice the thread's kept messages (`ConversationReader.maxMessages`)

    private let limit: Int
    private var documents: [String: MarkdownDocument] = [:]
    /// The cached texts, oldest first.
    private var order: [String] = []
    /// Texts parsed so far: a hit does not count.
    public private(set) var parseCount = 0

    public init(limit: Int) {
        self.limit = max(1, limit)
    }

    /// `keep` is false for a reply still being written: a new text at every
    /// beat, each of which would push a finished bubble out and have the
    /// thread parse itself again as the reply went on.
    public func document(for text: String, keep: Bool = true) -> MarkdownDocument {
        if let hit = documents[text] { return hit }
        parseCount += 1
        let document = MarkdownDocument(text)
        guard keep else { return document }
        documents[text] = document
        order.append(text)
        if order.count > limit { documents[order.removeFirst()] = nil }
        return document
    }
}

// MARK: - View

/// Renders markdown at a size that suits the island.
///
/// Sizes scale from `baseSize` so the same view works in a 10pt message bubble
/// and anywhere larger later.
public struct MarkdownView: View {
    public let text: String
    public var baseSize: CGFloat = 10
    public var tint: Color = .white
    /// Room between lines of a paragraph; the island keeps none, the Agents window a fifth of the size.
    public var lineSpacing: CGFloat = 0
    /// The code block's fill; nil keeps the island's black wash.
    public var codeFill: Color? = nil
    /// Still being written: parsed for this pass, not kept in the cache.
    public var streaming = false
    /// Find in the thread (Labs: Session tools): every match tinted, the `findCurrent`th solid.
    public var find: String? = nil
    public var findCurrent: Int? = nil
    /// The window's code blocks (Labs: Session tools): a header with the language and file, Wrap and Copy.
    public var codeTools = false
    /// The session's folder (Labs: Session tools): `path:line`, `#24` and keys become links, found once
    /// per finished reply (`ReplyLinkCache`) and opened only from a click (`ReplyLinksLive`). Nil, none.
    public var linksIn: URL? = nil
    /// The session's folder for a shell fence's Run in terminal (Labs: Session tools); nil hides it.
    public var runIn: URL? = nil

    public init(text: String, baseSize: CGFloat = 10, tint: Color = .white, lineSpacing: CGFloat = 0, codeFill: Color? = nil, streaming: Bool = false, find: String? = nil, findCurrent: Int? = nil, codeTools: Bool = false, linksIn: URL? = nil, runIn: URL? = nil) {
        self.text = text
        self.baseSize = baseSize
        self.tint = tint
        self.lineSpacing = lineSpacing
        self.codeFill = codeFill
        self.streaming = streaming
        self.find = find
        self.findCurrent = findCurrent
        self.codeTools = codeTools
        self.linksIn = linksIn
        self.runIn = runIn
    }

    public var body: some View {
        let document = MarkdownCache.shared.document(for: text, keep: !streaming)
        let linked = linksIn.map { streaming ? [:] : MarkdownHooks.linkRuns(document, text, $0) } ?? [:]
        let page = Page(document: document, linked: linked)
        content(page)
            .environment(\.openURL, OpenURLAction { url in
                guard let folder = linksIn, MarkdownHooks.openLink(url, folder) else { return .systemAction }
                return .handled
            })
    }

    /// The document, with its runs' links where it has them.
    public struct Page {
        public let document: MarkdownDocument
        public let linked: [String: AttributedString]

        public init(document: MarkdownDocument, linked: [String: AttributedString]) {
            self.document = document
            self.linked = linked
        }
        public func inline(_ run: String) -> AttributedString { linked[run] ?? document.inline(run) }
    }

    @ViewBuilder private func content(_ page: Page) -> some View {
        let document = page.document
        let starts = find == nil ? [] : Self.findStarts(document, query: find)
        VStack(alignment: .leading, spacing: max(5, baseSize * 0.5)) {
            ForEach(Array(document.blocks.enumerated()), id: \.element.id) { i, block in
                let start = starts.isEmpty ? 0 : starts[i]
                switch block {
                case .heading(let level, let text):
                    Text(lit(page.inline(text), from: start))
                        .font(.system(size: headingSize(level), weight: .semibold))
                        .foregroundStyle(tint.opacity(0.95))
                        .fixedSize(horizontal: false, vertical: true)

                case .paragraph(let text):
                    Text(lit(page.inline(text), from: start))
                        .font(.system(size: baseSize))
                        .lineSpacing(lineSpacing)
                        .foregroundStyle(tint.opacity(0.78))
                        .fixedSize(horizontal: false, vertical: true)

                case .bullets(let items):
                    list(items.map { (marker: "•", text: $0) }, in: page, from: start)

                case .numbered(let items):
                    list(items.enumerated().map { (marker: "\($0.offset + 1).", text: $0.element) }, in: page, from: start)

                case .code(let language, let code):
                    codeBlock(language: language, code: code, from: start)

                case .quote(let text):
                    HStack(alignment: .top, spacing: 6) {
                        RoundedRectangle(cornerRadius: 1)
                            .fill(tint.opacity(0.25))
                            .frame(width: 2)
                        Text(lit(page.inline(text), from: start))
                            .font(.system(size: baseSize))
                            .foregroundStyle(tint.opacity(0.6))
                            .fixedSize(horizontal: false, vertical: true)
                    }

                case .table(let rows) where codeTools && document.grid(rows) != nil:
                    TableGrid(grid: document.grid(rows)!, inline: page.inline, size: baseSize, tint: tint)

                case .table(let rows):
                    // Scrolls rather than wrapping — wrapping a table makes it
                    // unreadable.
                    ScrollView(.horizontal, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 1) {
                            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                                Text(row)
                                    .font(.system(size: baseSize - 1, design: .monospaced))
                                    .foregroundStyle(tint.opacity(0.7))
                            }
                        }
                    }

                case .rule:
                    Rectangle()
                        .fill(tint.opacity(0.12))
                        .frame(height: 1)
                        .padding(.vertical, 1)
                }
            }
        }
    }

    private func headingSize(_ level: Int) -> CGFloat {
        switch level {
        case 1:  return baseSize + 3
        case 2:  return baseSize + 2
        default: return baseSize + 1
        }
    }

    /// Where each block's matches start counting, so the current one is lit wherever it falls.
    public nonisolated static func findStarts(_ document: MarkdownDocument, query: String?) -> [Int] {
        var starts: [Int] = [], n = 0
        for block in document.blocks {
            starts.append(n)
            switch block {
            case .heading(_, let run), .paragraph(let run), .quote(let run):
                n += FindHighlight.count(String(document.inline(run).characters), query: query)
            case .bullets(let items), .numbered(let items):
                n += items.reduce(0) { $0 + FindHighlight.count(String(document.inline($1).characters), query: query) }
            case .code(_, let code):
                n += FindHighlight.count(code, query: query)
            case .table, .rule:
                break
            }
        }
        return starts
    }

    private func lit(_ text: AttributedString, from start: Int) -> AttributedString {
        guard find != nil else { return text }
        return FindHighlight.apply(text, query: find, current: findCurrent.map { $0 - start }).text
    }

    private func list(_ items: [(marker: String, text: String)], in page: Page, from start: Int = 0) -> some View {
        let document = page.document
        // Each item's matches count on from the ones before it.
        let starts = items.reduce(into: [start]) { $0.append($0.last! + FindHighlight.count(String(document.inline($1.text).characters), query: find)) }
        return VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(items.enumerated()), id: \.offset) { i, item in
                HStack(alignment: .top, spacing: 5) {
                    Text(item.marker)
                        .font(.system(size: baseSize, weight: .semibold))
                        .foregroundStyle(tint.opacity(0.4))
                        .frame(minWidth: 10, alignment: .trailing)
                    Text(lit(page.inline(item.text), from: starts[i]))
                        .font(.system(size: baseSize))
                        .foregroundStyle(tint.opacity(0.78))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    @ViewBuilder private func codeBlock(language: String?, code: String, from start: Int = 0) -> some View {
        if codeTools, language?.lowercased() == "mermaid" {
            // Drawn on the Mac when Luna reads it, and only once finished; else the code, saying why.
            if !streaming, let diagram = MermaidCache.shared.diagram(code) {
                MermaidView(diagram: diagram, size: baseSize)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    CodeBlockCard(fence: CodeFence.parse(language), code: code, text: lit(SyntaxText.attributed(block: code, language: .named(language)), from: start), size: baseSize - 1)
                    if !streaming {
                        Label(MermaidFlow.unsupported, systemImage: "exclamationmark.circle").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
            }
        } else if codeTools {
            let folder = runIn
            let command = folder != nil && !streaming && MarkdownHooks.terminalOffers(language)
                ? MarkdownHooks.terminalCommand(code, language) : nil
            CodeBlockCard(fence: CodeFence.parse(language), code: code, text: lit(SyntaxText.attributed(block: code, language: .named(language)), from: start), size: baseSize - 1,
                          run: command.flatMap { c in folder.map { f in { MarkdownHooks.runInTerminal(c, f) } } })
        } else {
            plainCodeBlock(language: language, code: code, from: start)
        }
    }

    private func plainCodeBlock(language: String?, code: String, from start: Int) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if let language {
                Text(language.uppercased())
                    .font(.system(size: baseSize - 3, weight: .bold))
                    .tracking(0.5)
                    .foregroundStyle(tint.opacity(0.3))
            }
            ScrollView(.horizontal, showsIndicators: false) {
                Text(lit(AttributedString(code), from: start))
                    .font(.system(size: baseSize - 1, design: .monospaced))
                    .foregroundStyle(tint.opacity(0.8))
                    .textSelection(.enabled)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 5)
            }
            .background(
                RoundedRectangle(cornerRadius: 5)
                    .fill(codeFill ?? Color.black.opacity(0.28))
            )
        }
    }
}

/// A code block in the window (Labs: Session tools), as the thread study draws it: a raised card,
/// its header naming the language and the file and line, Wrap and Copy.
public struct CodeBlockCard: View {
    public let fence: CodeFence
    public let code: String
    /// The code as drawn, find's matches lit.
    public let text: AttributedString
    public let size: CGFloat
    /// Run in terminal (Labs: Session tools): types the command into your terminal; ↩ is yours. Nil hides it.
    public var run: (() -> Void)? = nil

    public init(fence: CodeFence, code: String, text: AttributedString, size: CGFloat, run: (() -> Void)? = nil) {
        self.fence = fence
        self.code = code
        self.text = text
        self.size = size
        self.run = run
    }
    @State private var wrap = false
    @State private var copied = false

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                Text(fence.header).font(.system(size: 11.5, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 8)
                if let run {
                    button("Run in terminal", "apple.terminal", help: "Types the command into your terminal in the session's folder; you press ↩ there", action: run)
                }
                button(wrap ? "Unwrap" : "Wrap", "arrow.turn.down.left", help: "Wrap long lines") { wrap.toggle() }
                button(copied ? "Copied" : "Copy", copied ? "checkmark" : "doc.on.doc", help: "Copy the code") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                    copied = true
                }
            }
            .foregroundStyle(.secondary)
            .padding(.leading, 12).padding(.trailing, 6)
            .frame(height: 30)
            .overlay(alignment: .bottom) { Rectangle().fill(Color.primary.opacity(0.06)).frame(height: 1) }
            Group {
                if wrap {
                    body(of: text).fixedSize(horizontal: false, vertical: true)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) { body(of: text) }
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
        }
        .background(WindowChrome.raised, in: .rect(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
    }

    private func body(of text: AttributedString) -> some View {
        Text(text).font(.system(size: size, design: .monospaced)).lineSpacing(3).textSelection(.enabled)
    }

    private func button(_ title: String, _ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).font(.system(size: 11.5))
                .padding(.horizontal, 7).frame(height: 22).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

/// A GitHub-style table as a grid (Labs: Session tools): the header over a
/// rule, a hairline under each row; it scrolls sideways rather than wrapping.
public struct TableGrid: View {
    public let grid: MarkdownDocument.Grid
    public let inline: (String) -> AttributedString
    public let size: CGFloat
    public let tint: Color

    public init(grid: MarkdownDocument.Grid, inline: @escaping (String) -> AttributedString, size: CGFloat, tint: Color) {
        self.grid = grid
        self.inline = inline
        self.size = size
        self.tint = tint
    }

    public var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow {
                    ForEach(Array(grid.header.enumerated()), id: \.offset) { _, cell in
                        Text(inline(cell)).font(.system(size: size - 1, weight: .semibold)).foregroundStyle(tint.opacity(0.7))
                            .padding(.horizontal, 10).padding(.vertical, 5)
                    }
                }
                Rectangle().fill(tint.opacity(0.12)).frame(height: 1).gridCellUnsizedAxes(.horizontal)
                ForEach(Array(grid.rows.enumerated()), id: \.offset) { _, row in
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                            Text(inline(cell)).font(.system(size: size - 1)).foregroundStyle(tint.opacity(0.8))
                                .textSelection(.enabled)
                                .padding(.horizontal, 10).padding(.vertical, 5)
                        }
                    }
                    Rectangle().fill(tint.opacity(0.05)).frame(height: 1).gridCellUnsizedAxes(.horizontal)
                }
            }
        }
    }
}
