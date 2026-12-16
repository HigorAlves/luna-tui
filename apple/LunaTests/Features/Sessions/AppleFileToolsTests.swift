import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
import LunaRuntime
@testable import BuddyEngine

/// Apple's runner's five tools: every path stays inside the project's
/// folder, `.git`, secrets and big files are refused, and a write is asked
/// for unless the mode allows edits. Each test works in a temp folder of its
/// own; nothing outside it is touched.
struct AppleFileToolsTests {
    /// A project folder in the temp directory, removed when the test is done.
    final class Project {
        let root: URL
        let outside: URL
        init() throws {
            let base = FileManager.default.temporaryDirectory.appendingPathComponent("apple-tools-\(UUID().uuidString)")
            root = base.appendingPathComponent("project")
            outside = base.appendingPathComponent("elsewhere")
            try FileManager.default.createDirectory(at: root.appendingPathComponent("Sources"), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: root.appendingPathComponent(".git"), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
            try write("Sources/App.swift", "import SwiftUI\nlet greeting = \"hello\"\nprint(greeting)\n")
            try write("README.md", "# Demo\nA small project.\n")
            try write(".git/config", "[core]\n")
            try write(".env", "TOKEN=secret\n")
            try "private\n".write(to: outside.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
        }
        func write(_ path: String, _ text: String) throws {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        func read(_ path: String) -> String? { try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8) }
        deinit { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
    }

    /// What was asked, and what to answer.
    final class Asks: @unchecked Sendable {
        private let lock = NSLock()
        private var asked: [AppleAsk] = []
        var answer: AppleDecision
        init(_ answer: AppleDecision = .allow) { self.answer = answer }
        var all: [AppleAsk] { lock.withLock { asked } }
        func ask(_ a: AppleAsk) -> AppleDecision { lock.withLock { asked.append(a); return answer } }
    }

    final class Rows: @unchecked Sendable {
        private let lock = NSLock()
        private var events: [AgentEvent] = []
        var all: [AgentEvent] { lock.withLock { events } }
        func add(_ e: AgentEvent) { lock.withLock { events.append(e) } }
    }

    private func tools(_ p: Project, mode: String = "default", asks: Asks = Asks(), rows: Rows = Rows(), contextTokens: Int = 4_096) -> AppleFileTools {
        AppleFileTools(workspace: AppleWorkspace(root: p.root), contextTokens: contextTokens,
                       policy: { AppleEditPolicy.of(mode: mode) }, ask: { asks.ask($0) }, report: { rows.add($0) })
    }

    // MARK: - Scoping

    @Test func pathsInsideTheFolderResolve() throws {
        let p = try Project()
        let w = AppleWorkspace(root: p.root)
        let resolved = try w.resolve("Sources/App.swift").get()
        #expect(w.relativePath(resolved) == "Sources/App.swift")
        #expect(w.relativePath(try w.resolve(".").get()) == ".")
        #expect(w.relativePath(try w.resolve("").get()) == ".")
        // The folder's own absolute path is allowed back in.
        #expect(w.relativePath(try w.resolve(p.root.path + "/README.md").get()) == "README.md")
        #expect(w.relativePath(try w.resolve("./Sources/New.swift").get()) == "Sources/New.swift", "a new file resolves too")
    }

    @Test func outsideParentAndHomeAreRefused() throws {
        let p = try Project()
        let w = AppleWorkspace(root: p.root)
        #expect(w.resolve("/etc/hosts") == .failure(.outside))
        #expect(w.resolve(p.outside.appendingPathComponent("notes.txt").path) == .failure(.outside))
        #expect(w.resolve("../elsewhere/notes.txt") == .failure(.parent))
        #expect(w.resolve("Sources/../../elsewhere/notes.txt") == .failure(.parent))
        #expect(w.resolve("~/.zshrc") == .failure(.outside))
    }

    @Test func aSymlinkOutOfTheFolderIsRefused() throws {
        let p = try Project()
        try FileManager.default.createSymbolicLink(at: p.root.appendingPathComponent("escape"), withDestinationURL: p.outside)
        try FileManager.default.createSymbolicLink(at: p.root.appendingPathComponent("notes.txt"),
                                                   withDestinationURL: p.outside.appendingPathComponent("notes.txt"))
        let w = AppleWorkspace(root: p.root)
        #expect(w.resolve("escape/notes.txt") == .failure(.outside))
        #expect(w.resolve("notes.txt") == .failure(.outside))
        #expect(w.resolve("escape/new.txt") == .failure(.outside), "a new file under a link out is outside too")
        // A link inside the folder to a secret is refused by what it points at.
        try FileManager.default.createSymbolicLink(at: p.root.appendingPathComponent("config.txt"), withDestinationURL: p.root.appendingPathComponent(".env"))
        #expect(w.resolve("config.txt") == .failure(.secret))
    }

    @Test func gitAndSecretsAreRefused() throws {
        let p = try Project()
        let w = AppleWorkspace(root: p.root)
        #expect(w.resolve(".git/config") == .failure(.git))
        #expect(w.resolve("Sources/.git/HEAD") == .failure(.git))
        for name in [".env", ".env.local", "prod.env", "server.pem", "id_rsa", "id_ed25519.pub", ".npmrc", "credentials.json", "signing.p12", ".ssh/config", ".aws/credentials"] {
            #expect(w.resolve(name) == .failure(.secret), "\(name)")
        }
        #expect(AppleWorkspace.isSecret("Environment.swift") == false)
        #expect(AppleWorkspace.isSecret("keys.swift") == false)
    }

    @Test func listingHidesGitAndSecrets() async throws {
        let p = try Project()
        let out = await tools(p).call(.list(path: "."))
        #expect(out.contains("Sources/") && out.contains("README.md"))
        #expect(!out.contains(".git") && !out.contains(".env"))
    }

    @Test func readNumbersLinesAndRefusesWhatItMayNot() async throws {
        let p = try Project()
        let t = tools(p)
        let out = await t.call(.read(path: "Sources/App.swift", startLine: 2, endLine: 2))
        #expect(out.contains("2: let greeting = \"hello\""))
        #expect(!out.contains("import SwiftUI"))
        #expect(await t.call(.read(path: ".env", startLine: nil, endLine: nil)) == AppleWorkspace.Refusal.secret.note)
        #expect(await t.call(.read(path: "../elsewhere/notes.txt", startLine: nil, endLine: nil)) == AppleWorkspace.Refusal.parent.note)
        #expect(await t.call(.read(path: "Sources", startLine: nil, endLine: nil)) == AppleWorkspace.Refusal.isFolder.note)
        #expect(await t.call(.read(path: "Nope.swift", startLine: nil, endLine: nil)) == AppleWorkspace.Refusal.notFound.note)
    }

    @Test func overTheSizeCapIsRefused() async throws {
        let p = try Project()
        try p.write("big.txt", String(repeating: "a", count: AppleWorkspace.maxFileBytes + 1))
        let t = tools(p)
        let read = await t.call(.read(path: "big.txt", startLine: nil, endLine: nil))
        #expect(read.hasPrefix("Refused: the file is"))
        let write = await t.call(.write(path: "huge.txt", contents: String(repeating: "b", count: AppleWorkspace.maxFileBytes + 1)))
        #expect(write.hasPrefix("Refused: the file is"))
        #expect(p.read("huge.txt") == nil)
    }

    @Test func aLongReadIsCutAndSaysWhereToGoOn() async throws {
        let p = try Project()
        try p.write("long.txt", (1...2_000).map { "line number \($0)" }.joined(separator: "\n"))
        let out = await tools(p, contextTokens: 2_000).call(.read(path: "long.txt", startLine: nil, endLine: nil))
        #expect(out.count <= 2_200)
        #expect(out.contains("read on with startLine"))
    }

    @Test func searchFindsTextAndNamesButNeverGitOrSecrets() async throws {
        let p = try Project()
        try p.write("Sources/secret.pem", "greeting\n")
        let out = await tools(p).call(.search(query: "greeting"))
        #expect(out.contains("Sources/App.swift:2:"))
        #expect(!out.contains("secret.pem") && !out.contains(".git"))
        #expect(await tools(p).call(.search(query: "core")).contains("Nothing matches"), ".git/config is never searched")
    }

    // MARK: - Writes and the approval

    @Test func aWriteAsksFirstAndAnAllowWrites() async throws {
        let p = try Project()
        let asks = Asks(.allow)
        let out = await tools(p, asks: asks).call(.write(path: "Sources/New.swift", contents: "let x = 1\n"))
        #expect(out.hasPrefix("Created Sources/New.swift"))
        #expect(p.read("Sources/New.swift") == "let x = 1\n")
        let ask = try #require(asks.all.first)
        #expect(ask.tool == .write)
        #expect(ask.path.hasSuffix("/project/Sources/New.swift"))
        #expect(ask.input["content"] == "let x = 1\n")
    }

    @Test func aDenialReachesTheModelAndWritesNothing() async throws {
        let p = try Project()
        let asks = Asks(.deny)
        let out = await tools(p, asks: asks).call(.edit(path: "Sources/App.swift", find: "\"hello\"", replace: "\"hi\""))
        #expect(out == AppleFileTools.declined)
        #expect(p.read("Sources/App.swift")?.contains("\"hello\"") == true)
        #expect(asks.all.first?.input["old_string"] == "\"hello\"")
        #expect(asks.all.first?.input["new_string"] == "\"hi\"")
    }

    @Test func editsAllowedSkipsTheAsk() async throws {
        let p = try Project()
        let asks = Asks(.deny)
        let out = await tools(p, mode: "acceptEdits", asks: asks).call(.edit(path: "Sources/App.swift", find: "\"hello\"", replace: "\"hi\""))
        #expect(out == "Edited Sources/App.swift.")
        #expect(asks.all.isEmpty)
        #expect(p.read("Sources/App.swift")?.contains("\"hi\"") == true)
    }

    @Test func readOnlyRefusesEveryWrite() async throws {
        let p = try Project()
        let asks = Asks(.allow)
        let out = await tools(p, mode: "plan", asks: asks).call(.write(path: "a.txt", contents: "x"))
        #expect(out == AppleFileTools.readOnlyNote)
        #expect(asks.all.isEmpty && p.read("a.txt") == nil)
    }

    @Test func alwaysLastsTheSession() async throws {
        let p = try Project()
        let asks = Asks(.allowForSession)
        let t = tools(p, asks: asks)
        _ = await t.call(.write(path: "a.txt", contents: "1"))
        asks.answer = .deny
        let second = await t.call(.write(path: "b.txt", contents: "2"))
        #expect(second.hasPrefix("Created b.txt"))
        #expect(asks.all.count == 1)
    }

    @Test func anEditMustFindItsTextOnce() async throws {
        let p = try Project()
        try p.write("twice.txt", "same\nsame\n")
        let t = tools(p, mode: "acceptEdits")
        #expect(await t.call(.edit(path: "twice.txt", find: "same", replace: "other")).hasPrefix("Nothing was changed. Found 2 times"))
        #expect(await t.call(.edit(path: "twice.txt", find: "missing", replace: "x")).hasPrefix("Nothing was changed. Not found"))
        #expect(await t.call(.edit(path: ".git/config", find: "core", replace: "x")) == AppleWorkspace.Refusal.git.note)
    }

    @Test func eachCallIsARowWithItsResult() async throws {
        let p = try Project()
        let rows = Rows()
        _ = await tools(p, mode: "acceptEdits", rows: rows).call(.edit(path: "Sources/App.swift", find: "\"hello\"", replace: "\"hi\""))
        guard case .toolStarted(let row) = rows.all.first else { Issue.record("no row"); return }
        #expect(row.label == "Edit · App.swift" && row.kind == .edit)
        #expect(row.diff.contains { $0.mark == .added && $0.text == "\"hi\"" })
        guard case .toolFinished(let id, let output, let isError, _) = rows.all.last else { Issue.record("no end"); return }
        #expect(id == row.id && output == "Edited Sources/App.swift." && !isError)
    }

    @Test func modesReadAsAPolicy() {
        #expect(AppleEditPolicy.of(mode: "default") == .ask)
        #expect(AppleEditPolicy.of(mode: "workspace-write") == .ask)
        #expect(AppleEditPolicy.of(mode: "auto") == .ask, "Auto decides on its own only for Claude; Apple asks")
        #expect(AppleEditPolicy.of(mode: "acceptEdits") == .allow)
        #expect(AppleEditPolicy.of(mode: "bypassPermissions") == .allow)
        #expect(AppleEditPolicy.of(mode: "plan") == .readOnly)
        #expect(AppleEditPolicy.of(mode: "read-only") == .readOnly)
        #expect(AppleEditPolicy.allCasesModes == ["default", "acceptEdits", "plan"])
        #expect(AgentComposer.modes(.apple).map(\.id) == AppleEditPolicy.allCasesModes, "the composer offers Apple's three")
    }

    @Test func aDecisionReadsAsTheQueueSendsIt() {
        #expect(AppleDecision.from(["behavior": "allow"]) == .allow)
        #expect(AppleDecision.from(["behavior": "allow", "updatedPermissions": [Any]()]) == .allowForSession)
        #expect(AppleDecision.from(["behavior": "deny", "message": "Denied from Luna"]) == .deny)
        #expect(AppleDecision.from([:]) == .deny)
    }

    @Test func theToolsAreFiveAndNoneRunsACommand() {
        #expect(AppleFileToolSet.names == ["listFiles", "readFile", "searchFiles", "editFile", "writeFile"])
        let source = try? String(contentsOf: LunaSources.root
            .appendingPathComponent("Features/Sessions/Engines/Apple/AppleFileTools.swift"), encoding: .utf8)
        if let source {
            for banned in ["Process(", "LineProcess", "/bin/sh", "NSTask", "posix_spawn"] {
                #expect(!source.contains(banned), "Apple's runner never runs a command: \(banned)")
            }
        }
    }
}

extension AppleEditPolicy {
    /// The three modes, in the composer's order.
    static var allCasesModes: [String] { [AppleEditPolicy.ask, .allow, .readOnly].map(\.mode) }
}
