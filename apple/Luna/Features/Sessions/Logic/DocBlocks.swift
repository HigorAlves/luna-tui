import Foundation

/// One block of a doc: what a comment pins to in Rendered, with the source
/// lines it covers in Source.
struct DocBlock: Identifiable, Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case heading(level: Int)
        case paragraph
        /// A list item; numbered ones carry their number.
        case item(number: Int?)
        /// A task list's item: ticked or not.
        case task(done: Bool)
        case code
        case quote
        case tableRow
        case rule
    }

    let kind: Kind
    /// Its text without its marker (`#`, `1.`, `-`, `>`); a fence's code inside.
    let body: String
    /// 1-based source lines.
    let lines: ClosedRange<Int>
    /// Where a comment points, unique in the doc and kept across versions:
    /// "Step 4" for a plan's step, else the heading path ("Risks › •1").
    let anchor: String
    var id: String { anchor }
}

/// A doc as blocks, and what moved between two versions. Pure, so a comment
/// is placed and its state decided the same way in every view.
enum DocBlocks {
    nonisolated static func parse(_ text: String) -> [DocBlock] {
        let lines = text.components(separatedBy: "\n")
        var blocks: [DocBlock] = []
        var section = ""
        var counters: [String: Int] = [:]
        var used: Set<String> = []
        var i = 0

        func anchor(_ kind: DocBlock.Kind) -> String {
            let head = section.isEmpty ? "Top" : section
            func next(_ key: String) -> Int { counters[key, default: 0] += 1; return counters[key]! }
            var a: String
            switch kind {
            case .heading: a = section
            case .item(let n?): a = section.lowercased().contains("step") ? "Step \(n)" : "\(head) › \(n)"
            case .item(nil), .task: a = "\(head) › •\(next("•"))"
            case .paragraph, .quote: a = "\(head) › ¶\(next("¶"))"
            case .code: a = "\(head) › code \(next("code"))"
            case .tableRow: a = "\(head) › row \(next("row"))"
            case .rule: a = "\(head) › rule \(next("rule"))"
            }
            var unique = a, n = 2
            while used.contains(unique) { unique = "\(a) (\(n))"; n += 1 }
            used.insert(unique)
            return unique
        }
        func add(_ kind: DocBlock.Kind, _ body: String, _ from: Int, _ to: Int) {
            blocks.append(DocBlock(kind: kind, body: body, lines: (from + 1)...(to + 1), anchor: anchor(kind)))
        }

        while i < lines.count {
            let line = lines[i]
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.isEmpty { i += 1; continue }
            if t.hasPrefix("```") || t.hasPrefix("~~~") {
                let fence = String(t.prefix(3)), start = i
                var body: [String] = []
                i += 1
                while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(fence) { body.append(lines[i]); i += 1 }
                add(.code, body.joined(separator: "\n"), start, min(i, lines.count - 1))
                i += 1
                continue
            }
            if let level = headingLevel(t) {
                section = t.dropFirst(level).trimmingCharacters(in: .whitespaces)
                counters = [:]
                add(.heading(level: level), section, i, i)
                i += 1
                continue
            }
            if t.allSatisfy({ "-*_ ".contains($0) }), t.filter({ $0 != " " }).count >= 3 { add(.rule, "", i, i); i += 1; continue }
            if t.hasPrefix("|") {
                // A table's separator row is drawn by the table, not commented on.
                if !t.allSatisfy({ "|-: ".contains($0) }) { add(.tableRow, t, i, i) }
                i += 1
                continue
            }
            if t.hasPrefix(">") { add(.quote, t.drop { $0 == ">" || $0 == " " }.description, i, i); i += 1; continue }
            if let (kind, rest) = item(t) {
                let start = i
                var body = [rest]
                i += 1
                // Continuation lines: indented, not a new item or block.
                while i < lines.count, lines[i].hasPrefix("  ") || lines[i].hasPrefix("\t"),
                      case let c = lines[i].trimmingCharacters(in: .whitespaces), !c.isEmpty, item(c) == nil {
                    body.append(c); i += 1
                }
                add(kind, body.joined(separator: "\n"), start, i - 1)
                continue
            }
            let start = i
            var body = [t]
            i += 1
            while i < lines.count, case let c = lines[i].trimmingCharacters(in: .whitespaces), !c.isEmpty,
                  headingLevel(c) == nil, item(c) == nil, !c.hasPrefix("```"), !c.hasPrefix("|"), !c.hasPrefix(">") {
                body.append(c); i += 1
            }
            add(.paragraph, body.joined(separator: "\n"), start, i - 1)
        }
        return blocks
    }

    nonisolated private static func headingLevel(_ t: String) -> Int? {
        let hashes = t.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes), t.dropFirst(hashes).first == " " else { return nil }
        return hashes
    }

    /// A list item's kind and its words after the marker.
    nonisolated private static func item(_ t: String) -> (DocBlock.Kind, String)? {
        for marker in ["- ", "* ", "+ "] where t.hasPrefix(marker) {
            let rest = String(t.dropFirst(2))
            if rest.hasPrefix("[ ] ") { return (.task(done: false), String(rest.dropFirst(4))) }
            if rest.lowercased().hasPrefix("[x] ") { return (.task(done: true), String(rest.dropFirst(4))) }
            return (.item(number: nil), rest)
        }
        let digits = t.prefix { $0.isNumber }
        guard !digits.isEmpty, digits.count < 4, let n = Int(digits) else { return nil }
        let after = t.dropFirst(digits.count)
        guard after.hasPrefix(". ") || after.hasPrefix(") ") else { return nil }
        return (.item(number: n), String(after.dropFirst(2)))
    }

    // MARK: - Versions

    /// A word of a changed block, as Show changes draws it.
    struct Word: Equatable, Sendable {
        enum Mark: Equatable, Sendable { case same, added, removed }
        let text: String
        let mark: Mark
    }

    /// A block of the newer version: unchanged, changed (its words marked) or new.
    struct Change: Identifiable, Equatable, Sendable {
        let block: DocBlock
        let isChanged: Bool
        let isNew: Bool
        let words: [Word]
        var id: String { block.anchor }
    }

    nonisolated static func compare(old: String, new: String) -> [Change] {
        let before = Dictionary(parse(old).map { ($0.anchor, $0) }, uniquingKeysWith: { a, _ in a })
        return parse(new).map { block in
            guard let was = before[block.anchor] else {
                return Change(block: block, isChanged: true, isNew: true, words: tokens(block.body).map { Word(text: $0, mark: .added) })
            }
            if was.body == block.body { return Change(block: block, isChanged: false, isNew: false, words: []) }
            return Change(block: block, isChanged: true, isNew: false, words: words(old: was.body, new: block.body))
        }
    }

    /// Anchors the older version had that the newer doesn't.
    nonisolated static func removed(old: String, new: String) -> [String] {
        let now = Set(parse(new).map(\.anchor))
        return parse(old).map(\.anchor).filter { !now.contains($0) }
    }

    /// Word by word, longest common run kept, the rest struck or added.
    nonisolated static func words(old: String, new: String) -> [Word] {
        let a = tokens(old), b = tokens(new)
        var table = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in stride(from: a.count - 1, through: 0, by: -1) {
            for j in stride(from: b.count - 1, through: 0, by: -1) {
                table[i][j] = a[i] == b[j] ? table[i + 1][j + 1] + 1 : max(table[i + 1][j], table[i][j + 1])
            }
        }
        var out: [Word] = []
        var i = 0, j = 0
        while i < a.count, j < b.count {
            if a[i] == b[j] { out.append(Word(text: a[i], mark: .same)); i += 1; j += 1 }
            else if table[i + 1][j] >= table[i][j + 1] { out.append(Word(text: a[i], mark: .removed)); i += 1 }
            else { out.append(Word(text: b[j], mark: .added)); j += 1 }
        }
        out += a[i...].map { Word(text: $0, mark: .removed) } + b[j...].map { Word(text: $0, mark: .added) }
        return out
    }

    nonisolated private static func tokens(_ s: String) -> [String] {
        s.split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }

    // MARK: - Comments

    /// Where a comment stands, read off the versions after the one it was made on.
    enum CommentState: Equatable, Sendable {
        /// Nothing moved under it yet.
        case open
        /// Its block changed in that version.
        case addressed(version: Int)
        /// Its block is gone: it keeps its old text.
        case outdated
    }

    /// `versions`: each version's whole text, oldest first; `madeOn` counts from 1.
    nonisolated static func state(anchor: String, madeOn: Int, versions: [String]) -> CommentState {
        guard versions.indices.contains(madeOn - 1),
              let original = parse(versions[madeOn - 1]).first(where: { $0.anchor == anchor }) else { return .outdated }
        for v in madeOn..<versions.count {
            guard let now = parse(versions[v]).first(where: { $0.anchor == anchor }) else { return .outdated }
            if now.body != original.body { return .addressed(version: v + 1) }
        }
        return .open
    }
}
