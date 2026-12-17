import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
import LunaRuntime
@testable import BuddyEngine

/// The terminal view inside Luna (Labs: Session tools): its screen read from
/// a PTY's bytes, what runs there and when, the keys, the tail read back. The
/// PTY itself runs only `/bin/sh` in a temp folder here; never an agent.
struct PTYProcessTests {
    // MARK: - The screen

    @Test func textLinesAndCarriageReturn() {
        var s = TerminalScreen(cols: 10, rows: 3)
        s.feed("hello\r\nworld\rW")
        #expect(s.screenText == ["hello", "World", ""])
        #expect(s.row == 1 && s.col == 1)
    }

    @Test func coloursBoldAndReset() {
        var s = TerminalScreen(cols: 20, rows: 2)
        s.feed("\u{1B}[1;31mred\u{1B}[0m \u{1B}[38;5;208mo\u{1B}[38;2;1;2;3mt\u{1B}[92mg\u{1B}[39md")
        let line = s.grid[0]
        #expect(line[0].ink == .index(1) && line[0].bold)
        #expect(line[3].ink == nil && !line[3].bold)
        #expect(line[4].ink == .index(208))
        #expect(line[5].ink == .rgb(1, 2, 3))
        #expect(line[6].ink == .index(10))
        #expect(line[7].ink == nil)
        #expect(TerminalScreen.text(line) == "red otgd")
    }

    @Test func cursorMovesAndErasing() {
        var s = TerminalScreen(cols: 10, rows: 3)
        s.feed("abcdefghij\u{1B}[2;3Hxy\u{1B}[1;1H\u{1B}[K")
        #expect(s.screenText == ["", "  xy", ""])
        s.feed("\u{1B}[3;1Hzzz\u{1B}[2D\u{1B}[0K")
        #expect(s.screenText[2] == "z")
        s.feed("\u{1B}[2J")
        #expect(s.screenText == ["", "", ""])
    }

    @Test func wrapAndScrollKeepTheLinesScrolledOff() {
        var s = TerminalScreen(cols: 4, rows: 2)
        s.feed("abcdefgh\r\nij")
        #expect(s.scrollback.map(TerminalScreen.text) == ["abcd"])
        #expect(s.screenText == ["efgh", "ij"])
        #expect(s.lines.count == 3)
    }

    @Test func escapesAndCharactersSplitAcrossReadsAreWhole() {
        var s = TerminalScreen(cols: 10, rows: 1)
        let bytes = Array("\u{1B}[31mé✓".utf8)
        for b in bytes { s.feed(Data([b])) }
        #expect(s.screenText == ["é✓"])
        #expect(s.grid[0][0].ink == .index(1))
        s.feed("\u{1B}]0;title\u{07}!")
        #expect(s.screenText == ["é✓!"], "a window title is read and dropped")
    }

    @Test func theAlternateScreenComesAndGoes() {
        var s = TerminalScreen(cols: 6, rows: 2)
        s.feed("shell")
        s.feed("\u{1B}[?1049h")
        #expect(s.screenText == ["", ""])
        s.feed("tui")
        s.feed("\u{1B}[?1049l")
        #expect(s.screenText == ["shell", ""])
    }

    @Test func resizeKeepsWhatFits() {
        var s = TerminalScreen(cols: 6, rows: 3)
        s.feed("one\r\ntwo\r\nthree")
        s.resize(cols: 3, rows: 2)
        #expect(s.scrollback.map(TerminalScreen.text) == ["one"])
        #expect(s.screenText == ["two", "thr"])
    }

    // MARK: - What runs, and when

    private func session(_ kind: AgentKind = .claudeCode, id: String? = "abc", status: AgentStatus = .idle) -> AgentSession {
        var s = AgentSession(id: UUID(), kind: kind, cwd: URL(fileURLWithPath: "/w/luna"), agentSessionId: id)
        s.status = status
        return s
    }

    @Test func onlyAnIdleSessionWithAnIdOpens() {
        #expect(TerminalSession.refusal(session()) == nil)
        #expect(TerminalSession.refusal(session(id: nil)) != nil)
        #expect(TerminalSession.refusal(session(status: .working)) != nil)
        #expect(TerminalSession.refusal(session(status: .approval)) != nil)
        #expect(TerminalSession.refusal(session(.apple)) != nil)
        var queued = session()
        queued.queue = [UUID()]
        #expect(TerminalSession.refusal(queued) != nil)
        var api = session()
        api.harness = .claudeCodeAPI
        #expect(TerminalSession.refusal(api) != nil, "a key never reaches a terminal")
        #expect(TerminalSession.command(session())?.tool == "claude")
        #expect(TerminalSession.command(session())?.arguments == ["--resume", "abc"])
        #expect(TerminalSession.command(session(.codex))?.tool == "codex")
        #expect(TerminalSession.command(session(.codex))?.arguments == ["resume", "abc"])
    }

    @Test func itsEnvironmentHasNoKeysAndIsATerminal() {
        let env = TerminalSession.environment(base: ["HOME": "/Users/me", "ANTHROPIC_API_KEY": "sk", "OPENAI_API_KEY": "sk2", "CI": "1",
                                                     "CLAUDECODE": "1"], path: "/opt/homebrew/bin:/usr/bin", kind: .claudeCode)
        #expect(env["HOME"] == "/Users/me" && env["PATH"] == "/opt/homebrew/bin:/usr/bin")
        #expect(env["TERM"] == "xterm-256color")
        #expect(env["ANTHROPIC_API_KEY"] == nil && env["OPENAI_API_KEY"] == nil && env["CI"] == nil && env["CLAUDECODE"] == nil)
        #expect(env["GH_TOKEN"] == nil, "Luna adds no GitHub token: a session's gh is this Mac's own login, as in a terminal")
    }

    @Test func keysAreWhatATerminalSends() {
        #expect(TerminalSession.bytes(keyCode: 36, characters: "\r", control: false) == Data([0x0D]))
        #expect(TerminalSession.bytes(keyCode: 51, characters: nil, control: false) == Data([0x7F]))
        #expect(TerminalSession.bytes(keyCode: 126, characters: nil, control: false) == Data("\u{1B}[A".utf8))
        #expect(TerminalSession.bytes(keyCode: 8, characters: "c", control: true) == Data([0x03]))
        #expect(TerminalSession.bytes(keyCode: 0, characters: "é", control: false) == Data("é".utf8))
        #expect(TerminalSession.bytes(keyCode: 0, characters: "", control: false) == nil)
    }

    @Test func theTailComesBackIntoTheThread() {
        let claude = """
        {"type":"user","uuid":"1","message":{"role":"user","content":"rename the type"}}
        {"type":"assistant","uuid":"2","message":{"role":"assistant","content":[{"type":"text","text":"Renamed it."}]}}
        {"type":"user","uuid":"3","message":{"role":"user","content":"<command-name>/model</command-name>"}}
        {"type":"user","uuid":"4","isMeta":true,"message":{"role":"user","content":"meta"}}
        """
        #expect(TerminalSession.tail(claude: claude).map(\.text) == ["rename the type", "Renamed it."])
        #expect(TerminalSession.tail(claude: claude).map(\.role) == [.user, .assistant])
        let codex = """
        {"timestamp":"t","type":"event_msg","payload":{"type":"user_message","message":"run the dry run"}}
        {"timestamp":"t","type":"response_item","payload":{"type":"message","role":"user","content":[]}}
        {"timestamp":"t","type":"event_msg","payload":{"type":"agent_message","message":"Dry run green."}}
        """
        #expect(TerminalSession.tail(codex: codex).map(\.text) == ["run the dry run", "Dry run green."])
    }

    // MARK: - The PTY, on /bin/sh only

    @Test func aProgramRunsOnItsOwnTerminal() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pty-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let pty = PTYProcess()
        try pty.start(executable: "/bin/sh",
                      arguments: ["-c", "pwd; test -t 0 && echo tty; exec 3<>/dev/tty && echo ctty; stty size; read x; echo got:$x"],
                      cwd: dir, environment: ["PATH": "/usr/bin:/bin", "TERM": "xterm-256color"], cols: 77, rows: 21)
        var said = ""
        for await chunk in pty.output {
            said += String(decoding: chunk, as: UTF8.self)
            if said.contains("21 77") && !said.contains("got:") { pty.write(Data("luna\r".utf8)) }
            if said.contains("got:") { break }
        }
        #expect(said.contains(dir.resolvingSymlinksInPath().lastPathComponent))
        #expect(said.contains("tty"))
        #expect(said.contains("ctty"), "its controlling terminal")
        #expect(said.contains("21 77"), "the view's size")
        #expect(said.contains("got:luna"))
        pty.terminate()
    }
}

/// The store's side of the terminal view: one writer to the conversation at a time.
@MainActor
struct TerminalStoreTests {
    @Test func whileItsTerminalIsOpenTheComposerRefusesAndClosingBringsTheTailIn() async throws {
        let fake = FakeTransport()
        let store = AgentSessionStore(makeTransport: { _, _, _, _, _ in fake })
        let id = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp"))
        #expect(!store.openTerminal(id), "no agent id yet: nothing to resume")
        fake.feed.yield(.started(sessionId: "abc"))
        try await Task.sleep(for: .milliseconds(80))
        #expect(store.openTerminal(id))
        #expect(!store.openTerminal(id), "once")
        await #expect(throws: AgentSessionStore.TerminalOpen.self) { try await store.send("hi", to: id) }
        #expect(AgentSessionStore.TerminalOpen().errorDescription == "Close the terminal view first")
        store.closeTerminal(id, tail: [AgentMessage(role: .user, text: "in the terminal"), AgentMessage(role: .assistant, text: "Done there.")])
        #expect(store.sessions.first?.messages.suffix(2).map(\.text) == ["in the terminal", "Done there."])
        #expect(!store.terminals.contains(id))
    }
}
