import Foundation

/// A reply you can act on (Labs: Session tools, the Ghostex study's pin 22):
/// `path:line[:col]` for a file under the session's folder, `#24` for a pull
/// request the poll knows, a board key or a set-up Jira project's key. Pure:
/// what is a link and where it points; opening is the click's (`ReplyLinksLive`).
enum ReplyLinks {
    enum Target: Equatable, Hashable, Sendable {
        case file(path: String, line: Int, column: Int?)
        case pull(Int)
        /// A board ticket's key or a Jira issue's: the board first, then Jira.
        case key(String)
    }

    /// A link found in a reply: the words it covers, and where it goes.
    struct Found: Equatable, Sendable {
        let text: String
        let target: Target
    }

    /// Where Settings → Sessions opens a file at its line.
    enum Editor: String, CaseIterable, Sendable {
        case automatic, xcode, cursor, vscode, zed

        var name: String {
            switch self {
            case .automatic: "The file's own app"
            case .xcode: "Xcode"
            case .cursor: "Cursor"
            case .vscode: "VS Code"
            case .zed: "Zed"
            }
        }

        nonisolated static func saved(_ raw: String?) -> Editor { raw.flatMap(Editor.init(rawValue:)) ?? .automatic }
    }

    nonisolated static let scheme = "luna-reply"

    // MARK: - Finding

    /// Every link in a reply's words, in reading order. `exists` is asked
    /// once per path, inside the folder only; `pulls` are the poll's numbers
    /// for the session's repository, `keyPrefixes` the board's projects and
    /// the Jira projects set up.
    nonisolated static func find(in text: String, folder: String, exists: (String) -> Bool,
                                 pulls: Set<Int>, keyPrefixes: Set<String>) -> [Found] {
        var out: [(String.Index, Found)] = []
        var seen = Set<String>()
        func add(_ at: String.Index, _ words: Substring, _ target: Target) {
            guard seen.insert(String(words)).inserted else { return }
            out.append((at, Found(text: String(words), target: target)))
        }
        let root = folder.hasSuffix("/") ? String(folder.dropLast()) : folder
        /// What may not stand right before a link (Swift's regexes have no lookbehind).
        func after(_ i: String.Index, _ banned: String) -> Bool {
            guard i > text.startIndex else { return true }
            let c = text[text.index(before: i)]
            return !(c.isLetter || c.isNumber || c == "_" || banned.contains(c))
        }
        for m in text.matches(of: #/(/?(?:[\w.@+-]+/)*[\w@+-][\w.@+-]*\.[A-Za-z0-9]+):(\d+)(?::(\d+))?(?![\w:])/#) {
            guard after(m.range.lowerBound, "./@+-") else { continue }
            let raw = String(m.output.1)
            guard !root.isEmpty, let line = Int(m.output.2), line > 0 else { continue }
            let full = ((raw.hasPrefix("/") ? raw : root + "/" + raw) as NSString).standardizingPath
            guard full.hasPrefix(root + "/"), exists(full) else { continue }
            add(m.range.lowerBound, m.output.0, .file(path: full, line: line, column: m.output.3.flatMap { Int($0) }))
        }
        for m in text.matches(of: #/#(\d{1,6})(?![\w;])/#) {
            guard after(m.range.lowerBound, "&#"), let n = Int(m.output.1), pulls.contains(n) else { continue }
            add(m.range.lowerBound, m.output.0, .pull(n))
        }
        for m in text.matches(of: #/([A-Z][A-Z0-9]+)-(\d+)(?![\w-])/#)
        where after(m.range.lowerBound, "-") && keyPrefixes.contains(String(m.output.1)) {
            add(m.range.lowerBound, m.output.0, .key(String(m.output.0)))
        }
        return out.sorted { $0.0 < $1.0 }.map(\.1)
    }

    // MARK: - As links

    /// The words with their links: each found text, wherever it stands, unless it is a link already.
    nonisolated static func linked(_ text: AttributedString, found: [Found]) -> AttributedString {
        var out = text
        for f in found {
            let url = url(for: f.target)
            var from = out.startIndex
            while from < out.endIndex, let r = out[from...].range(of: f.text) {
                if out[r].runs.allSatisfy({ $0.link == nil }) { out[r].link = url }
                from = r.upperBound
            }
        }
        return out
    }

    nonisolated static func url(for target: Target) -> URL {
        var c = URLComponents()
        c.scheme = scheme
        switch target {
        case .file(let path, let line, let column):
            c.host = "file"
            c.queryItems = [URLQueryItem(name: "path", value: path), URLQueryItem(name: "line", value: String(line))]
                + (column.map { [URLQueryItem(name: "col", value: String($0))] } ?? [])
        case .pull(let n):
            c.host = "pull"
            c.queryItems = [URLQueryItem(name: "n", value: String(n))]
        case .key(let key):
            c.host = "key"
            c.queryItems = [URLQueryItem(name: "k", value: key)]
        }
        return c.url!
    }

    nonisolated static func target(from url: URL) -> Target? {
        guard url.scheme == scheme, let c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        func value(_ name: String) -> String? { c.queryItems?.first { $0.name == name }?.value }
        switch c.host {
        case "file":
            guard let path = value("path"), let line = value("line").flatMap(Int.init) else { return nil }
            return .file(path: path, line: line, column: value("col").flatMap(Int.init))
        case "pull": return value("n").flatMap(Int.init).map(Target.pull)
        case "key": return value("k").map(Target.key)
        default: return nil
        }
    }

    // MARK: - The editor

    /// The editor's own URL for a file at its line; nil for Xcode (`xed`) and the file's own app.
    nonisolated static func editorURL(_ editor: Editor, path: String, line: Int, column: Int?) -> URL? {
        let scheme: String
        switch editor {
        case .cursor: scheme = "cursor"
        case .vscode: scheme = "vscode"
        case .zed: scheme = "zed"
        case .xcode, .automatic: return nil
        }
        let encoded = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path
        return URL(string: "\(scheme)://file\(encoded):\(line)" + (column.map { ":\($0)" } ?? ""))
    }

    /// Xcode at the line, by its own `xed`.
    nonisolated static func xedArguments(path: String, line: Int) -> [String] { ["--line", String(line), path] }
}
