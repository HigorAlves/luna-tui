import Testing
import Foundation
@testable import LunaRuntime

/// The PTY itself runs only `/bin/sh` in a temp folder here; never an agent.
@Suite struct PTYProcessTests {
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
