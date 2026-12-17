import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// A reply you can act on (Labs: Session tools, pin 22): `path:line`, `#24`,
/// board keys and set-up Jira keys found in a reply's words, each opening
/// where it lives, and only from a click.
struct ReplyLinksTests {
    private let files: Set<String> = ["/repo/apple/Luna/Services/HookServer.swift", "/repo/plugin/luna/hooks/register.js"]
    private func found(_ text: String, pulls: Set<Int> = [24], keys: Set<String> = ["LUNA"]) -> [ReplyLinks.Found] {
        ReplyLinks.find(in: text, folder: "/repo", exists: { files.contains($0) }, pulls: pulls, keyPrefixes: keys)
    }

    @Test func aPathAndLineIsALinkWhenTheFileIsThere() {
        let f = found("See apple/Luna/Services/HookServer.swift:413 and plugin/luna/hooks/register.js:88:5, not nope/Gone.swift:3.")
        #expect(f.map(\.target) == [.file(path: "/repo/apple/Luna/Services/HookServer.swift", line: 413, column: nil),
                                    .file(path: "/repo/plugin/luna/hooks/register.js", line: 88, column: 5)])
        #expect(f.first?.text == "apple/Luna/Services/HookServer.swift:413")
    }

    @Test func aBareFileNameIsFoundUnderTheFolderOnlyByItsPath() {
        // Relative to the session's folder, or absolute inside it.
        #expect(found("/repo/plugin/luna/hooks/register.js:1").map(\.target) == [.file(path: "/repo/plugin/luna/hooks/register.js", line: 1, column: nil)])
        #expect(found("/etc/hosts:1").isEmpty, "outside the folder")
        #expect(found("../repo/x.swift:2").isEmpty)
    }

    @Test func numbersAndKeysLinkOnlyWhenKnown() {
        let f = found("Same bug as #24, not #25; LUNA-37 tracked it, PLAT-9 too, and a time 10:30.")
        #expect(f.map(\.target) == [.pull(24), .key("LUNA-37")])
        let jira = found("PLAT-9 is Jira's", keys: ["LUNA", "PLAT"])
        #expect(jira.map(\.target) == [.key("PLAT-9")], "a Jira key only for a set-up project")
        #expect(found("color #24ff00 and a&#24;").isEmpty, "not a hex colour or an entity")
    }

    @Test func aLinkRoundTripsThroughItsURL() {
        for t: ReplyLinks.Target in [.file(path: "/repo/a b.swift", line: 3, column: 7), .pull(24), .key("LUNA-37")] {
            #expect(ReplyLinks.target(from: ReplyLinks.url(for: t)) == t)
        }
        #expect(ReplyLinks.target(from: URL(string: "https://example.com")!) == nil)
    }

    @Test func theWordsGetTheirLinks() {
        let text = AttributedString("in HookServer.swift:413 and `register.js:88` see #24")
        let out = ReplyLinks.linked(text, found: [
            ReplyLinks.Found(text: "register.js:88", target: .file(path: "/repo/register.js", line: 88, column: nil)),
            ReplyLinks.Found(text: "#24", target: .pull(24))])
        let links = out.runs.compactMap { run in run.link.map { (String(out[run.range].characters), $0) } }
        #expect(links.map(\.0) == ["register.js:88", "#24"])
        #expect(links.last?.1 == ReplyLinks.url(for: .pull(24)))
    }

    @Test func theEditorOpensTheLine() {
        #expect(ReplyLinks.editorURL(.vscode, path: "/repo/a.swift", line: 4, column: 2)?.absoluteString == "vscode://file/repo/a.swift:4:2")
        #expect(ReplyLinks.editorURL(.cursor, path: "/repo/a.swift", line: 4, column: nil)?.absoluteString == "cursor://file/repo/a.swift:4")
        #expect(ReplyLinks.editorURL(.zed, path: "/repo/a b.swift", line: 1, column: nil)?.absoluteString == "zed://file/repo/a%20b.swift:1")
        #expect(ReplyLinks.editorURL(.xcode, path: "/repo/a.swift", line: 4, column: nil) == nil, "Xcode goes by xed")
        #expect(ReplyLinks.xedArguments(path: "/repo/a.swift", line: 4) == ["--line", "4", "/repo/a.swift"])
        #expect(ReplyLinks.Editor.saved("nonsense") == .automatic)
        #expect(ReplyLinks.Editor.saved("zed") == .zed)
    }
}

/// Found once per finished reply, never per redraw.
@MainActor
struct ReplyLinkCacheTests {
    @Test func aReplyIsLookedAtOnce() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "replylinks-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try "x".write(to: folder.appending(path: "a.swift"), atomically: true, encoding: .utf8)
        let cache = ReplyLinkCache(limit: 4)
        let text = "The fix is in `a.swift:3`, see a.swift:3."
        let doc = MarkdownDocument(text)
        let runs = cache.runs(of: doc, text: text, folder: folder)
        _ = cache.runs(of: doc, text: text, folder: folder)
        #expect(cache.findCount == 1)
        let linked = try #require(runs.values.first)
        #expect(linked.runs.contains { $0.link.flatMap(ReplyLinks.target(from:)) == .file(path: folder.appending(path: "a.swift").path, line: 3, column: nil) })
    }
}
