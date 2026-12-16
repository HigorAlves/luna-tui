import Testing
import LunaCore
import Foundation
@testable import Luna
import LunaDesign
@testable import BuddyEngine

/// Chat (docs/design/island/island-redesign.html, "Chat").
@MainActor
@Suite(.serialized)
struct ChatTests {

    /// The prompt once named a different assistant and owner.
    @Test(arguments: [BuddyID.luna, .miso, .memo])
    func thePromptNamesTheBuddyAndTheUser(_ buddy: BuddyID) {
        let prompt = ClaudeService.systemPrompt(buddy: buddy, userName: "Higor")
        #expect(prompt.contains("You are \(buddy.displayName)"))
        #expect(prompt.contains("Higor"))
    }

    @Test func aMissingNameStillReads() {
        #expect(ClaudeService.systemPrompt(buddy: .luna, userName: "").contains("the Mac of the person"))
    }

    /// The conversation never reset: the island stayed tall and the chip went stale.
    @Test func aNewChatStartsOver() {
        let state = IslandState.shared
        let saved = (state.chatHistory, state.promptContext, state.chatError, state.chatWaiting)
        defer { (state.chatHistory, state.promptContext, state.chatError, state.chatWaiting) = saved }
        state.chatHistory = [ChatMessage(role: .user, content: "hi")]
        state.promptContext = .file(name: "a.pdf", fileURL: nil)
        state.chatError = "Network error"
        state.chatWaiting = false
        state.newChat()
        #expect(state.chatHistory.isEmpty && state.promptContext == nil)
        #expect(state.chatError == nil)
    }

    /// The badge names who answered last, else who would answer next.
    @Test func theBadgeNamesTheEngine() {
        let reply = ChatMessage(role: .assistant, content: "Hi.", engine: .privateCloud)
        let asked = ChatMessage(role: .user, content: "hi")
        #expect(PromptView.badge(history: [asked, reply, asked], next: .engine(.onDevice, notice: nil)) == .privateCloud)
        #expect(PromptView.badge(history: [], next: .engine(.claude, notice: nil)) == .claude)
        #expect(PromptView.badge(history: [], next: .unavailable(.notReady(.claude, .apiKey))) == nil)
    }

    @Test func eachEngineHasItsName() {
        #expect(AssistantEngine.onDevice.displayName == "On this Mac" && AssistantEngine.onDevice.symbol == "cpu")
        #expect(AssistantEngine.privateCloud.displayName == "Apple Private Cloud" && AssistantEngine.privateCloud.symbol == "cloud")
        #expect(AssistantEngine.claude.displayName == "Claude" && AssistantEngine.claude.symbol == "sparkle")
    }

    /// A file dropped after the first message showed a chip and was never sent.
    @Test func aContextIsSentOnceAndANewOneIsSentToo() {
        let a = PromptContext.file(name: "a.pdf", fileURL: nil), b = PromptContext.window(appName: "Safari", title: "t", url: nil)
        #expect(ClaudeService.shouldSend(context: a, lastSent: nil))
        #expect(!ClaudeService.shouldSend(context: a, lastSent: a))
        #expect(ClaudeService.shouldSend(context: b, lastSent: a))
        #expect(!ClaudeService.shouldSend(context: nil, lastSent: a))
    }
}

/// The chat's attachment is read and encoded once. A send that failed is
/// retried, and a file can be attached again after a window: both used to
/// read it from disk and base64-encode it again, on the main actor.
@MainActor
struct ChatAttachmentTests {

    /// Reads like the real one, counting, and noting where it ran.
    private final class Reader: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        private var onMain = false

        func read(_ url: URL) -> Data? {
            lock.withLock {
                count += 1
                if Thread.isMainThread { onMain = true }
            }
            return try? Data(contentsOf: url)
        }

        var reads: Int { lock.withLock { count } }
        var ranOnMainThread: Bool { lock.withLock { onMain } }
    }

    /// Files in a directory of the test's own, removed afterwards.
    private final class Files {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChatAttachmentTests-\(UUID().uuidString)")

        init() throws { try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true) }
        deinit { try? FileManager.default.removeItem(at: root) }

        /// `modified` stands in for the clock: two writes in one test can
        /// land inside the file system's own timestamp resolution.
        @discardableResult
        func write(_ bytes: [UInt8], to name: String, modified: Date = Date(timeIntervalSince1970: 1_790_000_000)) throws -> URL {
            let url = root.appendingPathComponent(name)
            try Data(bytes).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
            return url
        }
    }

    private func makeCache(_ reader: Reader) -> ChatAttachmentCache {
        ChatAttachmentCache(read: { reader.read($0) })
    }

    @Test func theFileIsReadOnceHoweverOftenItIsAsked() async throws {
        let files = try Files(), reader = Reader()
        let url = try files.write([0x25, 0x50, 0x44, 0x46], to: "a.pdf")
        let cache = makeCache(reader)

        let first = await cache.block(for: url)
        let again = await cache.block(for: url)

        #expect(first == .document(base64: "JVBERg=="))
        #expect(again == first)
        #expect(reader.reads == 1)
    }

    @Test func theFileIsReadOffTheMainThread() async throws {
        let files = try Files(), reader = Reader()
        let cache = makeCache(reader)
        let url = try files.write([1, 2, 3], to: "a.png")
        _ = await cache.block(for: url)
        #expect(reader.reads == 1)
        #expect(reader.ranOnMainThread == false)
    }

    @Test func aNewChatDropsIt() async throws {
        let files = try Files(), reader = Reader()
        let url = try files.write([1, 2, 3], to: "a.png")
        let cache = makeCache(reader)

        _ = await cache.block(for: url)
        cache.reset()
        _ = await cache.block(for: url)

        #expect(reader.reads == 2)
    }

    /// One file at a time: megabytes of base64 are not kept for every file
    /// a long chat ever saw.
    @Test func anotherFileReplacesIt() async throws {
        let files = try Files(), reader = Reader()
        let a = try files.write([1], to: "a.png"), b = try files.write([2], to: "b.png")
        let cache = makeCache(reader)

        #expect(await cache.block(for: a) == .image(mediaType: "image/png", base64: "AQ=="))
        #expect(await cache.block(for: b) == .image(mediaType: "image/png", base64: "Ag=="))
        #expect(reader.reads == 2)
        _ = await cache.block(for: a)
        #expect(reader.reads == 3, "the first was let go when the second came")
    }

    /// A file dropped again lands on the same inbox path. Edited in between,
    /// it must not be answered with the bytes it had before.
    @Test func anEditedFileAtTheSamePathIsReadAgain() async throws {
        let files = try Files(), reader = Reader()
        let url = try files.write([1], to: "a.png")
        let cache = makeCache(reader)
        _ = await cache.block(for: url)

        try files.write([2], to: "a.png", modified: Date(timeIntervalSince1970: 1_790_000_060))
        #expect(await cache.block(for: url) == .image(mediaType: "image/png", base64: "Ag=="))
        #expect(reader.reads == 2)
    }

    @Test func aFileThatCannotBeReadIsAskedForAgain() async throws {
        let files = try Files(), reader = Reader()
        let url = files.root.appendingPathComponent("late.png")
        let cache = makeCache(reader)

        #expect(await cache.block(for: url) == nil)
        try files.write([1], to: "late.png")
        #expect(await cache.block(for: url) != nil)
        #expect(reader.reads == 2)
    }

    // MARK: - The block the API takes

    @Test func eachKindOfFileBecomesItsOwnBlock() throws {
        let bytes = Data([1, 2, 3]), base64 = "AQID"
        func block(_ name: String) -> AttachmentBlock? {
            AttachmentBlock(named: URL(fileURLWithPath: "/tmp/\(name)"), data: bytes)
        }
        #expect(block("a.PDF") == .document(base64: base64))
        #expect(block("a.jpg") == .image(mediaType: "image/jpeg", base64: base64))
        #expect(block("a.jpeg") == .image(mediaType: "image/jpeg", base64: base64))
        #expect(block("a.png") == .image(mediaType: "image/png", base64: base64))
        #expect(block("a.gif") == .image(mediaType: "image/gif", base64: base64))
        #expect(block("a.webp") == .image(mediaType: "image/webp", base64: base64))
        #expect(AttachmentBlock(named: URL(fileURLWithPath: "/tmp/a.swift"), data: Data("let a = 1".utf8))
                == .text("File contents:\nlet a = 1"))
    }

    @Test func textTooLargeOrNotTextIsLeftOut() {
        let url = URL(fileURLWithPath: "/tmp/a.txt")
        #expect(AttachmentBlock(named: url, data: Data(repeating: 0x61, count: AttachmentBlock.maxTextBytes)) != nil)
        #expect(AttachmentBlock(named: url, data: Data(repeating: 0x61, count: AttachmentBlock.maxTextBytes + 1)) == nil)
        #expect(AttachmentBlock(named: url, data: Data([0xFF, 0xFE, 0xFD])) == nil)
    }

    @Test func theBlocksAreWhatTheAPITakes() {
        #expect(AttachmentBlock.document(base64: "AQID").json
                == ["type": "document", "source": ["type": "base64", "media_type": "application/pdf", "data": "AQID"]])
        #expect(AttachmentBlock.image(mediaType: "image/png", base64: "AQID").json
                == ["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": "AQID"]])
        #expect(AttachmentBlock.text("File contents:\nhi").json == ["type": "text", "text": "File contents:\nhi"])
    }

    /// A reply with web search comes in several text blocks around the
    /// search: the chat showed only the first, the "I'll look that up".
    @Test func theAnswerIsEveryTextBlock() throws {
        let reply = #"""
        [{"type":"text","text":"I'll look up the weather in Lisbon."},
         {"type":"server_tool_use","id":"srvtoolu_1","name":"web_search","input":{"query":"Lisbon weather today"}},
         {"type":"web_search_tool_result","tool_use_id":"srvtoolu_1","content":[{"type":"web_search_result","title":"Lisbon","url":"https://example.com"}]},
         {"type":"text","text":"It is "},
         {"type":"text","text":"sunny and 24 °C","citations":[{"type":"web_search_result_location","url":"https://example.com"}]},
         {"type":"text","text":" this afternoon.\n"}]
        """#
        let blocks = try JSONDecoder().decode([JSONValue].self, from: Data(reply.utf8))
        #expect(ClaudeService.answerText(from: blocks)
                == "I'll look up the weather in Lisbon.\n\nIt is sunny and 24 °C this afternoon.")
        #expect(ClaudeService.answerText(from: [["type": "text", "text": "Hi"]]) == "Hi")
        #expect(ClaudeService.answerText(from: []) == "")
    }

    /// Claude's turns are sent back as they came, web search blocks included,
    /// whole numbers still whole.
    @Test func aReplyGoesBackAsItCame() throws {
        let reply = #"[{"type":"server_tool_use","id":"t1","input":{"query":"weather"}},{"type":"web_search_tool_result","content":[{"page_age":null,"rank":3,"score":0.5}]},{"type":"text","text":"Sunny","citations":[]}]"#
        let blocks = try JSONDecoder().decode([JSONValue].self, from: Data(reply.utf8))
        #expect(blocks.last?["text"]?.string == "Sunny")
        let again = try JSONDecoder().decode([JSONValue].self, from: JSONEncoder().encode(blocks))
        #expect(again == blocks)
        let text = String(decoding: try JSONEncoder().encode(blocks), as: UTF8.self)
        #expect(text.contains(#""rank":3"#) && text.contains(#""score":0.5"#) && text.contains(#""page_age":null"#))
    }
}
