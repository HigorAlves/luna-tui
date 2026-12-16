import Foundation

/// A small lexer for colouring code in diffs and code blocks: no grammar, no dependency, one pass a line. It knows the words, strings,
/// comments and numbers of the languages Luna's users read most, and says nothing of anything else (an unknown file is plain). A diff
/// hunk is a fragment, so a line starts in the normal state unless the caller carries one (`block`). Pure.
public enum SyntaxLanguage: String, Sendable, CaseIterable {
    case swift, javascript, typescript, python, go, rust, java, kotlin, ruby, c, cpp, objectiveC, csharp, php
    case json, yaml, toml, markdown, shell, css, html, sql, dockerfile, makefile, env, plain

    /// By file name first (Dockerfile, Makefile, .env), then by extension.
    public nonisolated static func forPath(_ path: String?) -> SyntaxLanguage {
        guard let path, !path.isEmpty else { return .plain }
        let name = (path as NSString).lastPathComponent.lowercased()
        if name == "dockerfile" || name.hasPrefix("dockerfile.") { return .dockerfile }
        if name == "makefile" || name == "gnumakefile" || name.hasSuffix(".mk") { return .makefile }
        if name == ".env" || name.hasPrefix(".env.") || name.hasSuffix(".env") { return .env }
        switch (name as NSString).pathExtension {
        case "swift": return .swift
        case "js", "jsx", "mjs", "cjs": return .javascript
        case "ts", "tsx", "mts", "cts": return .typescript
        case "py", "pyi": return .python
        case "go": return .go
        case "rs": return .rust
        case "java": return .java
        case "kt", "kts": return .kotlin
        case "rb", "rake": return .ruby
        case "c", "h": return .c
        case "cc", "cpp", "cxx", "hpp", "hh", "hxx": return .cpp
        case "m", "mm": return .objectiveC
        case "cs": return .csharp
        case "php": return .php
        case "json", "jsonc", "json5": return .json
        case "yaml", "yml": return .yaml
        case "toml": return .toml
        case "md", "markdown", "mdx": return .markdown
        case "sh", "zsh", "bash", "fish": return .shell
        case "css", "scss", "sass", "less": return .css
        case "html", "htm", "xml", "svg", "xhtml", "plist": return .html
        case "sql": return .sql
        default: return .plain
        }
    }

    /// By a code fence's name ("ts", "bash", "yml"); nil or unknown is plain.
    public nonisolated static func named(_ name: String?) -> SyntaxLanguage {
        switch name?.lowercased().split(separator: " ").first.map(String.init) {
        case "swift": .swift
        case "js", "jsx", "javascript", "node": .javascript
        case "ts", "tsx", "typescript": .typescript
        case "py", "python": .python
        case "go", "golang": .go
        case "rs", "rust": .rust
        case "java": .java
        case "kt", "kotlin": .kotlin
        case "rb", "ruby": .ruby
        case "c", "h": .c
        case "cpp", "c++", "cc", "hpp": .cpp
        case "objc", "objective-c", "m": .objectiveC
        case "cs", "csharp", "c#": .csharp
        case "php": .php
        case "json", "jsonc": .json
        case "yaml", "yml": .yaml
        case "toml": .toml
        case "md", "markdown": .markdown
        case "sh", "shell", "zsh", "bash", "console": .shell
        case "css", "scss", "less": .css
        case "html", "xml", "svg": .html
        case "sql": .sql
        case "dockerfile", "docker": .dockerfile
        case "make", "makefile": .makefile
        case "env", "dotenv": .env
        default: .plain
        }
    }
}

public enum SyntaxKind: Sendable { case plain, keyword, string, comment, number, type, function, property, op, tag, attribute }

public struct SyntaxRun: Equatable, Sendable {
    public let kind: SyntaxKind
    /// Characters, not bytes, in the line.
    public let range: Range<Int>

    public init(kind: SyntaxKind, range: Range<Int>) {
        self.kind = kind
        self.range = range
    }
}

/// What a line carries to the next: nothing, a block comment's closer, or a multi-line string's.
public enum SyntaxState: Equatable, Sendable { case normal, block(String) }

public enum SyntaxHighlighter {
    /// A longer line is left plain: nobody reads it as code and a minified bundle must not stall a scroll.
    public nonisolated static let longestLine = 2_000

    private struct Spec {
        var keywords: Set<String> = []
        var types: Set<String> = []
        var lineComments: [String] = ["//"]
        var block: (open: String, close: String)? = ("/*", "*/")
        var quotes: [Character] = ["\"", "'"]
        var capitalIsType = true
        var calls = true
        var triple = false
        var directive = false
        var vars = false
        var ignoreCase = false
    }

    private static func words(_ s: String) -> Set<String> { Set(s.split(separator: " ").map(String.init)) }

    private static let swiftWords = words("import let var func class struct enum protocol extension init deinit if else guard switch case default for while repeat return break continue defer do try catch throw throws rethrows async await in is as nil true false self Self super static final private fileprivate internal public open override mutating nonmutating lazy weak unowned where typealias associatedtype some any inout actor nonisolated @MainActor @Observable @State")
    private static let jsWords = words("import export from default const let var function class extends new return if else for while do switch case break continue throw try catch finally async await yield typeof instanceof in of delete void this super null undefined true false static get set interface type enum implements public private protected readonly abstract declare namespace as satisfies keyof")
    private static let pyWords = words("import from as def class return if elif else for while in not and or is None True False try except finally raise with lambda yield pass break continue global nonlocal async await del assert")
    private static let goWords = words("package import func var const type struct interface map chan go defer return if else for range switch case default break continue fallthrough select nil true false")
    private static let rustWords = words("use mod pub fn let mut const static struct enum impl trait type where for while loop if else match return break continue move ref self Self super crate as in async await dyn unsafe true false")
    private static let javaWords = words("import package class interface enum extends implements new return if else for while do switch case default break continue throw throws try catch finally static final public private protected abstract void this super null true false instanceof synchronized volatile fun val var when object companion data sealed override suspend internal open")
    private static let rubyWords = words("require require_relative def class module end if elsif else unless case when while until for in do begin rescue ensure return yield self nil true false and or not then lambda proc attr_accessor attr_reader attr_writer include extend")
    private static let cWords = words("include define ifdef ifndef endif if else for while do switch case default break continue return struct union enum typedef static const extern void sizeof inline volatile unsigned signed class public private protected new delete template typename namespace using virtual override nullptr true false NULL auto @interface @implementation @end @property @selector")
    private static let csWords = words("using namespace class struct interface enum new return if else for foreach while do switch case default break continue throw try catch finally static readonly public private protected internal abstract virtual override async await var null true false this base void string int bool in is as out ref")
    private static let phpWords = words("namespace use class interface trait extends implements function public private protected static abstract final return if else elseif for foreach while do switch case default break continue throw try catch finally new echo null true false this self parent as array")
    private static let sqlWords = words("SELECT FROM WHERE AND OR NOT NULL INSERT INTO VALUES UPDATE SET DELETE CREATE TABLE ALTER DROP INDEX JOIN LEFT RIGHT INNER OUTER FULL ON GROUP BY ORDER HAVING LIMIT OFFSET AS DISTINCT UNION ALL CASE WHEN THEN ELSE END PRIMARY KEY FOREIGN REFERENCES DEFAULT CONSTRAINT UNIQUE IN IS LIKE BETWEEN EXISTS WITH RETURNING")
    private static let shellWords = words("if then else elif fi for while until do done case esac function in return exit export local readonly set unset source alias echo cd test select time")
    private static let dockerWords = words("FROM RUN CMD LABEL EXPOSE ENV ADD COPY ENTRYPOINT VOLUME USER WORKDIR ARG ONBUILD STOPSIGNAL HEALTHCHECK SHELL AS")
    private static let literals = words("true false null nil None True False yes no on off")

    private static func spec(_ language: SyntaxLanguage) -> Spec {
        switch language {
        case .swift: Spec(keywords: swiftWords)
        case .javascript, .typescript: Spec(keywords: jsWords, quotes: ["\"", "'", "`"])
        case .python: Spec(keywords: pyWords, lineComments: ["#"], block: nil, triple: true)
        case .go: Spec(keywords: goWords, quotes: ["\"", "'", "`"])
        case .rust: Spec(keywords: rustWords)
        case .java, .kotlin: Spec(keywords: javaWords)
        case .ruby: Spec(keywords: rubyWords, lineComments: ["#"], block: nil)
        case .c, .cpp, .objectiveC: Spec(keywords: cWords, directive: true)
        case .csharp: Spec(keywords: csWords)
        case .php: Spec(keywords: phpWords, lineComments: ["//", "#"], vars: true)
        case .sql: Spec(keywords: sqlWords, lineComments: ["--"], capitalIsType: false, ignoreCase: true)
        case .shell: Spec(keywords: shellWords, lineComments: ["#"], block: nil, capitalIsType: false, vars: true)
        case .dockerfile: Spec(keywords: dockerWords, lineComments: ["#"], block: nil, capitalIsType: false, vars: true)
        case .makefile: Spec(keywords: words("ifeq ifneq ifdef ifndef else endif include define endef export .PHONY"), lineComments: ["#"], block: nil, capitalIsType: false, vars: true)
        case .env: Spec(lineComments: ["#"], block: nil, capitalIsType: false, calls: false)
        case .yaml, .toml: Spec(lineComments: ["#"], block: nil, capitalIsType: false, calls: false)
        case .json: Spec(lineComments: ["//"], capitalIsType: false, calls: false)
        case .css: Spec(lineComments: [], capitalIsType: false)
        case .html, .markdown, .plain: Spec(lineComments: [], block: nil, capitalIsType: false, calls: false)
        }
    }

    /// The runs of one line, and what it leaves open. Only what is not plain is a run.
    public nonisolated static func tokens(_ line: String, _ language: SyntaxLanguage, state: SyntaxState = .normal) -> (runs: [SyntaxRun], state: SyntaxState) {
        guard language != .plain, line.count <= longestLine else { return ([], state) }
        let c = Array(line)
        switch language {
        case .markdown: return (markdown(c), .normal)
        case .html: return html(c, state)
        default: return code(c, language, spec(language), state)
        }
    }

    private static func isIdentStart(_ ch: Character) -> Bool { ch.isLetter || ch == "_" || ch == "$" || ch == "@" }
    private static func isIdent(_ ch: Character) -> Bool { ch.isLetter || ch.isNumber || ch == "_" || ch == "$" }
    private static let opChars = Set("+-*/%=<>!&|^~?:;,.(){}[]\\")

    private static func has(_ c: [Character], _ at: Int, _ s: String) -> Bool {
        let t = Array(s)
        guard at + t.count <= c.count else { return false }
        for k in 0..<t.count where c[at + k] != t[k] { return false }
        return true
    }

    private static func find(_ c: [Character], from: Int, _ s: String) -> Int? {
        var i = from
        while i < c.count { if has(c, i, s) { return i }; i += 1 }
        return nil
    }

    private static func code(_ c: [Character], _ language: SyntaxLanguage, _ spec: Spec, _ start: SyntaxState) -> (runs: [SyntaxRun], state: SyntaxState) {
        var runs: [SyntaxRun] = []
        var i = 0
        var state = SyntaxState.normal
        if case .block(let close) = start {
            if let end = find(c, from: 0, close) { runs.append(.init(kind: .comment, range: 0..<(end + close.count))); i = end + close.count }
            else { return ([.init(kind: .comment, range: 0..<c.count)], start) }
        }
        let firstNonSpace = c.firstIndex { !$0.isWhitespace } ?? c.count
        func add(_ k: SyntaxKind, _ a: Int, _ b: Int) { if b > a { runs.append(.init(kind: k, range: a..<b)) } }
        func nextSignificant(_ from: Int) -> Character? { var j = from; while j < c.count, c[j] == " " { j += 1 }; return j < c.count ? c[j] : nil }
        // A key before its colon in the line-shaped formats.
        if [.yaml, .toml, .env, .json, .makefile].contains(language), let key = keyEnd(c, language, from: i) {
            add(language == .makefile ? .function : language == .json ? .property : .property, key.start, key.end)
            i = key.end
        }
        if language == .dockerfile, i == firstNonSpace {
            var j = i; while j < c.count, c[j].isLetter { j += 1 }
            if j > i, spec.keywords.contains(String(c[i..<j])) { add(.keyword, i, j); i = j }
        }
        while i < c.count {
            let ch = c[i]
            if ch.isWhitespace { i += 1; continue }
            if let lc = spec.lineComments.first(where: { has(c, i, $0) }), !(lc == "#" && language == .shell && i > 0 && !c[i - 1].isWhitespace && c[i - 1] != ";") {
                add(.comment, i, c.count); i = c.count; break
            }
            if let b = spec.block, has(c, i, b.open) {
                if let end = find(c, from: i + b.open.count, b.close) { add(.comment, i, end + b.close.count); i = end + b.close.count; continue }
                add(.comment, i, c.count); state = .block(b.close); i = c.count; break
            }
            if spec.directive, ch == "#", i == firstNonSpace {
                var j = i + 1; while j < c.count, c[j].isLetter { j += 1 }
                add(.keyword, i, j); i = j; continue
            }
            if spec.triple, (has(c, i, "\"\"\"") || has(c, i, "'''")) {
                let q = String(c[i..<(i + 3)])
                if let end = find(c, from: i + 3, q) { add(.string, i, end + 3); i = end + 3 } else { add(.string, i, c.count); i = c.count }
                continue
            }
            if spec.quotes.contains(ch) {
                var j = i + 1
                while j < c.count, c[j] != ch { j += c[j] == "\\" ? 2 : 1 }
                let end = min(j + 1, c.count)
                // A string that is a JSON key.
                add(language == .json && nextSignificant(end) == ":" ? .property : .string, i, end); i = end; continue
            }
            if ch.isNumber || (ch == "." && i + 1 < c.count && c[i + 1].isNumber) {
                var j = i + 1; while j < c.count, c[j].isLetter || c[j].isNumber || c[j] == "_" || c[j] == "." { j += 1 }
                add(.number, i, j); i = j; continue
            }
            if language == .css, ch == "#", i + 1 < c.count, c[i + 1].isHexDigit {
                var j = i + 1; while j < c.count, c[j].isHexDigit { j += 1 }
                add(.number, i, j); i = j; continue
            }
            if spec.vars, ch == "$" {
                var j = i + 1
                if j < c.count, c[j] == "{" || c[j] == "(" { j += 1 }
                while j < c.count, isIdent(c[j]) { j += 1 }
                add(.property, i, j); i = j; continue
            }
            if isIdentStart(ch) || (language == .css && (ch == "-" || ch == "." || ch == "@") && i + 1 < c.count && isIdentStart(c[i + 1])) {
                var j = i + 1
                while j < c.count, isIdent(c[j]) || (language == .css && c[j] == "-") { j += 1 }
                let word = String(c[i..<j]), probe = spec.ignoreCase ? word.uppercased() : word
                let call = spec.calls && nextSignificant(j) == "("
                let prev: Character? = i > 0 ? c[i - 1] : nil
                if language == .json || language == .yaml || language == .toml || language == .env {
                    add(literals.contains(word) ? .keyword : .plain, i, j)
                } else if language == .css {
                    if ch == "@" { add(.keyword, i, j) }
                    else if ch == "." { add(.type, i, j) }
                    else if nextSignificant(j) == ":" && !c.contains("{") { add(.property, i, j) }
                    else { add(.plain, i, j) }
                } else if spec.keywords.contains(probe) { add(.keyword, i, j) }
                else if call { add(.function, i, j) }
                else if prev == ".", i > 1 { add(.property, i, j) }
                else if spec.capitalIsType, ch.isUppercase, word.count > 1, word.contains(where: \.isLowercase) { add(.type, i, j) }
                i = j; continue
            }
            if opChars.contains(ch) {
                var j = i + 1; while j < c.count, opChars.contains(c[j]), !spec.lineComments.contains(where: { has(c, j, $0) }), !(spec.block.map { has(c, j, $0.open) } ?? false) { j += 1 }
                add(.op, i, j); i = j; continue
            }
            i += 1
        }
        return (runs, state)
    }

    /// `key:` / `key =` / `"key":` at the start of a line, past an indent and a list dash; nil when the line isn't one.
    private static func keyEnd(_ c: [Character], _ language: SyntaxLanguage, from: Int) -> (start: Int, end: Int)? {
        var i = from
        while i < c.count, c[i] == " " || c[i] == "\t" { i += 1 }
        if language == .yaml, i < c.count, c[i] == "-", i + 1 < c.count, c[i + 1] == " " { i += 2 }
        if language == .toml, i < c.count, c[i] == "[" { return nil }
        if language == .json { return nil }
        let start = i
        if i < c.count, c[i] == "\"" || c[i] == "'" { return nil }
        while i < c.count, isIdent(c[i]) || c[i] == "-" || c[i] == "." || c[i] == "/" || (language == .makefile && (c[i] == "%" || c[i] == "$")) { i += 1 }
        guard i > start else { return nil }
        var j = i
        while j < c.count, c[j] == " " { j += 1 }
        guard j < c.count else { return nil }
        let sep: Set<Character> = language == .yaml ? [":"] : language == .makefile ? [":"] : ["="]
        guard sep.contains(c[j]) else { return nil }
        if language == .makefile, j + 1 < c.count, c[j + 1] == "=" { return (start, i) }
        return (start, i)
    }

    private static func markdown(_ c: [Character]) -> [SyntaxRun] {
        var runs: [SyntaxRun] = []
        let t = String(c).trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("#") { return [.init(kind: .keyword, range: 0..<c.count)] }
        if t.hasPrefix("```") || t.hasPrefix("~~~") { return [.init(kind: .comment, range: 0..<c.count)] }
        if t.hasPrefix(">") { return [.init(kind: .comment, range: 0..<c.count)] }
        var i = 0
        if let d = c.firstIndex(where: { !$0.isWhitespace }), "-*+".contains(c[d]), d + 1 < c.count, c[d + 1] == " " { runs.append(.init(kind: .op, range: d..<(d + 1))); i = d + 1 }
        while i < c.count {
            if c[i] == "`", let end = c[(i + 1)...].firstIndex(of: "`") { runs.append(.init(kind: .string, range: i..<(end + 1))); i = end + 1; continue }
            if c[i] == "[", let close = c[(i + 1)...].firstIndex(of: "]"), close + 1 < c.count, c[close + 1] == "(", let end = c[(close + 2)...].firstIndex(of: ")") {
                runs.append(.init(kind: .function, range: i..<(close + 1))); runs.append(.init(kind: .comment, range: (close + 1)..<(end + 1))); i = end + 1; continue
            }
            i += 1
        }
        return runs
    }

    private static func html(_ c: [Character], _ start: SyntaxState) -> (runs: [SyntaxRun], state: SyntaxState) {
        var runs: [SyntaxRun] = []
        var i = 0
        if case .block(let close) = start {
            if let end = find(c, from: 0, close) { runs.append(.init(kind: .comment, range: 0..<(end + close.count))); i = end + close.count }
            else { return ([.init(kind: .comment, range: 0..<c.count)], start) }
        }
        while i < c.count {
            if has(c, i, "<!--") {
                if let end = find(c, from: i + 4, "-->") { runs.append(.init(kind: .comment, range: i..<(end + 3))); i = end + 3; continue }
                runs.append(.init(kind: .comment, range: i..<c.count)); return (runs, .block("-->"))
            }
            if c[i] == "<", i + 1 < c.count, c[i + 1].isLetter || c[i + 1] == "/" || c[i + 1] == "?" || c[i + 1] == "!" {
                var j = i + 1; if c[j] == "/" || c[j] == "?" || c[j] == "!" { j += 1 }
                runs.append(.init(kind: .op, range: i..<j))
                let nameStart = j
                while j < c.count, isIdent(c[j]) || c[j] == "-" || c[j] == ":" || c[j] == "." { j += 1 }
                runs.append(.init(kind: .tag, range: nameStart..<j))
                while j < c.count, c[j] != ">" {
                    if c[j] == "\"" || c[j] == "'" {
                        let q = c[j]; var k = j + 1; while k < c.count, c[k] != q { k += 1 }
                        let end = min(k + 1, c.count); runs.append(.init(kind: .string, range: j..<end)); j = end; continue
                    }
                    if isIdentStart(c[j]) {
                        var k = j + 1; while k < c.count, isIdent(c[k]) || c[k] == "-" || c[k] == ":" { k += 1 }
                        runs.append(.init(kind: .attribute, range: j..<k)); j = k; continue
                    }
                    j += 1
                }
                if j < c.count { runs.append(.init(kind: .op, range: j..<(j + (c[max(j - 1, 0)] == "/" ? 1 : 1)))); j += 1 }
                i = j; continue
            }
            if c[i] == "&", let end = c[i...].firstIndex(of: ";"), end - i < 10 { runs.append(.init(kind: .number, range: i..<(end + 1))); i = end + 1; continue }
            i += 1
        }
        return (runs, .normal)
    }
}
