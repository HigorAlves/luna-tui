import Testing
import Foundation

/// No loop among the singletons' creations. A type's `static let shared` is made once, on first
/// use; if making it evaluates another singleton (an init default `x: T = .shared`, or `T.shared`
/// in the init's body) whose making comes back to the first, Swift's one-time initialisation
/// recurses and the app hangs at launch, in the test host too, before any test can say why.
/// Each edge of such a loop can look harmless on its own branch, so the whole graph is read here.
/// A lazy edge (`x: () -> T = { .shared }`) is not followed: it is evaluated on use, not on creation.
struct SingletonCycleTests {

    /// Each class's body, by name (a class's extensions in other files add no init edges that matter
    /// here: only the designated init and stored-property defaults run at creation).
    static func classBodies() throws -> [String: String] {
        let root = LunaSources.root
        guard let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return [:] }
        let head = try NSRegularExpression(pattern: #"(?:final\s+)?class\s+(\w+)[^{\n]*\{"#)
        var bodies: [String: String] = [:]
        for case let url as URL in walk where url.pathExtension == "swift" {
            let text = try String(contentsOf: url, encoding: .utf8)
            let ns = text as NSString
            for match in head.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                let name = ns.substring(with: match.range(at: 1))
                let start = match.range.location + match.range.length
                let end = Self.close(ns, from: start, open: "{", close: "}")
                bodies[name, default: ""] += ns.substring(with: NSRange(location: start, length: end - start))
            }
        }
        return bodies
    }

    /// The index just past the bracket that closes the one opened before `from`.
    static func close(_ s: NSString, from: Int, open: Character, close: Character) -> Int {
        let o = open.utf16.first!, c = close.utf16.first!
        var depth = 1, i = from
        while depth > 0 && i < s.length {
            let u = s.character(at: i)
            if u == o { depth += 1 } else if u == c { depth -= 1 }
            i += 1
        }
        return i
    }

    /// Singleton → the singletons its creation evaluates.
    static func edges() throws -> [String: Set<String>] {
        let bodies = try classBodies()
        let singletons = Set(bodies.filter { $0.value.range(of: #"static\s+(let|var)\s+shared\b"#, options: .regularExpression) != nil }.keys)
        let initHead = try NSRegularExpression(pattern: #"\binit\s*\("#)
        let eagerDefault = try NSRegularExpression(pattern: #"\w+\s*:\s*(\w+)\s*=\s*\.shared\b"#)
        let named = try NSRegularExpression(pattern: #"\b([A-Z]\w+)\.shared\b"#)
        let storedDefault = try NSRegularExpression(pattern: #"(?m)^\s*(?:@\w+\s+)*(?:private\s+|fileprivate\s+)?(?:let|var)\s+\w+\s*(?::\s*\w+)?\s*=\s*([A-Z]\w+)\.shared\b"#)
        var out: [String: Set<String>] = [:]
        for name in singletons {
            let body = bodies[name]! as NSString
            var found = Set<String>()
            func add(_ regex: NSRegularExpression, in range: NSRange) {
                for m in regex.matches(in: body as String, range: range) { found.insert(body.substring(with: m.range(at: 1))) }
            }
            for m in initHead.matches(in: body as String, range: NSRange(location: 0, length: body.length)) {
                let paramsStart = m.range.location + m.range.length
                let paramsEnd = close(body, from: paramsStart, open: "(", close: ")")
                add(eagerDefault, in: NSRange(location: paramsStart, length: paramsEnd - paramsStart))
                let brace = body.range(of: "{", range: NSRange(location: paramsEnd, length: body.length - paramsEnd))
                guard brace.location != NSNotFound else { continue }
                let bodyStart = brace.location + 1
                add(named, in: NSRange(location: bodyStart, length: close(body, from: bodyStart, open: "{", close: "}") - bodyStart))
            }
            add(storedDefault, in: NSRange(location: 0, length: body.length))
            out[name] = found.intersection(singletons).subtracting([name])
        }
        return out
    }

    @Test func noSingletonsCreationComesBackToItself() throws {
        let graph = try Self.edges()
        #expect(graph.count > 50, "the scan found the singletons")
        var loops: Set<String> = []
        func walk(_ node: String, _ path: [String]) {
            for next in graph[node] ?? [] {
                if let at = path.firstIndex(of: next) {
                    let loop = Array(path[at...])
                    let k = loop.indices.min { loop[$0] < loop[$1] }!
                    let turned = Array(loop[k...] + loop[..<k])
                    loops.insert((turned + [turned[0]]).joined(separator: " -> "))
                } else if path.count < 12 {
                    walk(next, path + [next])
                }
            }
        }
        for node in graph.keys { walk(node, [node]) }
        #expect(loops.isEmpty, "a singleton's creation comes back to itself (make one edge lazy, `{ .shared }`): \(loops.sorted().joined(separator: "; "))")
    }
}
