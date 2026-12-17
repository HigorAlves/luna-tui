import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// Live pages (Labs: Session tools, GxLivePage pin 47): an agent's
/// `page_show` options stored under Application Support/Luna/pages/<session>/,
/// never the project; shown in a sandboxed web view (no network, no file
/// URLs, no navigation away, `pick` the only bridge); Pick sends "I picked
/// <name>" only from Luna's own button; removed with the session for good.
@MainActor
@Suite(.timeLimit(.minutes(1)), .tags(.ui))
struct LivePagesTests {
    private func temp() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("livepages-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    final class Sent: @unchecked Sendable { var lines: [(UUID, String)] = [] }

    private let three = #"""
    {"title":"How the held card leaves","options":[
      {"name":"A · Fade","html":"<html><body><h1>Fade</h1><button onclick=\"webkit.messageHandlers.pick.postMessage('A · Fade')\">Pick</button></body></html>","recommended":true},
      {"name":"B · Say it","html":"<p>Say it</p>"},
      {"name":"C · Wait for a click","html":"<p>Wait</p>"}]}
    """#

    @Test func theToolIsListedOnlyWithSessionTools() {
        #expect(LunaMCPHost.tools(ticket: false, sessionTools: true).contains { $0["name"] as? String == "page_show" })
        #expect(!LunaMCPHost.tools(ticket: false, sessionTools: false).contains { $0["name"] as? String == "page_show" })
        #expect(ClaudeProtocol.lunaTools.contains("mcp__luna__page_show"))
    }

    @Test func optionsParseAndRefuse() throws {
        let page = try LivePages.parse(three).get()
        #expect(page.title == "How the held card leaves")
        #expect(page.options.map(\.name) == ["A · Fade", "B · Say it", "C · Wait for a click"])
        #expect(page.options.map(\.recommended) == [true, false, false])
        #expect((try? LivePages.parse(#"{"title":"t","options":[]}"#).get()) == nil)
        let five = ModBridge.json(["title": "t", "options": (1...5).map { ["name": "O\($0)", "html": "<p></p>"] }])
        #expect((try? LivePages.parse(five).get()) == nil, "four options at most")
        #expect((try? LivePages.parse(#"{"title":"t","options":[{"name":"A","html":""}]}"#).get()) == nil)
        #expect((try? LivePages.parse(#"{"title":"t","options":[{"name":"A","html":"x"},{"name":"a","html":"y"}]}"#).get()) == nil)
        let big = ModBridge.json(["title": "t", "options": [["name": "A", "html": String(repeating: "x", count: LivePages.htmlLimit + 1)]]])
        #expect((try? LivePages.parse(big).get()) == nil)
        #expect((try? LivePages.parse(#"{"options":[{"name":"A","html":"x"}]}"#).get()) == nil, "a page needs a title")
    }

    @Test func pagesLiveUnderApplicationSupportNeverTheProject() throws {
        let support = URL(fileURLWithPath: "/Users/u/Library/Application Support")
        #expect(LivePages.root(appSupport: support).path == "/Users/u/Library/Application Support/Luna/pages")
        let session = UUID()
        let folder = LivePages.folder(root: LivePages.root(appSupport: support), session: session)
        #expect(folder.path == "/Users/u/Library/Application Support/Luna/pages/\(session.uuidString)")

        let root = temp(), project = temp()
        let store = LivePageStore(root: root, send: { _, _ in })
        let reply = store.show(session: session, json: three)
        #expect(!reply.isError)
        let page = try #require(store.pages(for: session).first)
        #expect(page.options.count == 3)
        let html = try #require(store.html(page, option: "A · Fade"))
        #expect(html.contains("<h1>Fade</h1>"))
        let files = try FileManager.default.subpathsOfDirectory(atPath: root.path)
        #expect(files.contains { $0.hasSuffix(".html") })
        #expect(try FileManager.default.contentsOfDirectory(atPath: project.path).isEmpty, "never the project")
        // Another launch reads them back.
        let again = LivePageStore(root: root, send: { _, _ in })
        #expect(again.pages(for: session).map(\.title) == ["How the held card leaves"])
    }

    @Test func theContentRulesBlockEveryRemoteLoad() throws {
        let rules = try #require(try JSONSerialization.jsonObject(with: Data(LivePages.contentRules.utf8)) as? [[String: Any]])
        let first = try #require(rules.first)
        #expect((first["trigger"] as? [String: Any])?["url-filter"] as? String == ".*")
        #expect((first["action"] as? [String: Any])?["type"] as? String == "block")
        let remote = ["https://example.com/a.js", "http://x.test/", "ws://x.test/s", "wss://x.test/s", "file:///etc/passwd",
                      "ftp://x.test/f", "//cdn.test/x.js"]
        for rule in rules.dropFirst() {
            #expect((rule["action"] as? [String: Any])?["type"] as? String == "ignore-previous-rules")
            let filter = try #require((rule["trigger"] as? [String: Any])?["url-filter"] as? String)
            let regex = try NSRegularExpression(pattern: filter, options: [.caseInsensitive])
            for url in remote {
                #expect(regex.firstMatch(in: url, range: NSRange(url.startIndex..., in: url)) == nil, "\(filter) lets \(url) through")
            }
        }
    }

    @Test func aDocumentCarriesItsOwnPolicy() {
        let doc = LivePages.document("<!doctype html><html><body>x</body></html>")
        #expect(doc.hasPrefix("<!doctype html>"), "the doctype stays first")
        #expect(doc.contains("default-src 'none'"))
        #expect(doc.contains("connect-src 'none'"))
        #expect(doc.contains("<body>x</body>"))
        #expect(LivePages.document("<p>hi</p>").contains("Content-Security-Policy"))
    }

    @Test func noNavigationButTheFirstLoad() {
        let blank = URL(string: "about:blank")
        #expect(LivePages.allowsNavigation(to: blank, initialDone: false, mainFrame: true))
        #expect(LivePages.allowsNavigation(to: nil, initialDone: false, mainFrame: true))
        #expect(!LivePages.allowsNavigation(to: blank, initialDone: true, mainFrame: true), "nothing after the first load")
        #expect(!LivePages.allowsNavigation(to: URL(string: "https://example.com"), initialDone: false, mainFrame: true))
        #expect(!LivePages.allowsNavigation(to: URL(fileURLWithPath: "/etc/passwd"), initialDone: false, mainFrame: true))
        #expect(!LivePages.allowsNavigation(to: blank, initialDone: false, mainFrame: false), "no frames of its own")
    }

    @Test func pickSendsOnlyFromTheButton() async throws {
        let names = ["A · Fade", "B · Say it"]
        #expect(LivePages.pick("A · Fade", fromButton: false, options: names) == .highlight("A · Fade"))
        #expect(LivePages.pick("A · Fade", fromButton: true, options: names) == .send("I picked A · Fade"))
        #expect(LivePages.pick("Z", fromButton: true, options: names) == .nothing)
        #expect(LivePages.pick("Z", fromButton: false, options: names) == .nothing)

        let sent = Sent()
        let store = LivePageStore(root: temp(), send: { sent.lines.append(($0, $1)) })
        let session = UUID()
        _ = store.show(session: session, json: three)
        let page = try #require(store.pages(for: session).first)
        store.scriptPicked(page.id, name: "B · Say it")
        #expect(sent.lines.isEmpty, "the page's own script sends nothing")
        #expect(store.highlighted[page.id] == "B · Say it")
        await store.pick(page.id, name: "A · Fade")
        #expect(sent.lines.map(\.1) == ["I picked A · Fade"])
        #expect(sent.lines.first?.0 == session)
        #expect(store.pages(for: session).first?.picked == "A · Fade")
    }

    @Test func pagesGoWhenTheirSessionIsDeletedForGood() async throws {
        let root = temp()
        let store = LivePageStore(root: root, send: { _, _ in })
        let session = UUID()
        _ = store.show(session: session, json: three)
        store.remove(session: session)
        #expect(!FileManager.default.fileExists(atPath: LivePages.folder(root: root, session: session).path))
        #expect(store.pages(for: session).isEmpty)

        final class Gone { var ids: [UUID] = [] }
        let gone = Gone()
        let sessions = AgentSessionStore(makeTransport: { _, _, _, _, _ in FakeTransport() }, keepsClosed: { true })
        sessions.onDeleted = { gone.ids.append($0) }
        let id = try await sessions.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp"))
        sessions.close(id)
        #expect(gone.ids.isEmpty, "closed to Previous: kept, with Restore")
        sessions.deleteForGood(id)
        #expect(gone.ids == [id])
        let flagOff = AgentSessionStore(makeTransport: { _, _, _, _, _ in FakeTransport() }, keepsClosed: { false })
        flagOff.onDeleted = { gone.ids.append($0) }
        let other = try await flagOff.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp"))
        flagOff.close(other)
        #expect(gone.ids == [id, other], "a close that deletes takes its pages too")
    }
}
