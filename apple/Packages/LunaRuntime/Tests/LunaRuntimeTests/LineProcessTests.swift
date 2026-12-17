import Testing
import Foundation
@testable import LunaRuntime

/// `cat` echoes stdin: what goes in as lines must come out as lines.
extension LineProcessRunTests {
    private func cat() -> LineProcess {
        LineProcess(executable: URL(fileURLWithPath: "/bin/cat"), arguments: [],
                    cwd: URL(fileURLWithPath: NSTemporaryDirectory()), environment: [:])
    }

    @Test func linesWrittenComeBackOneByOne() async throws {
        let p = cat()
        try p.run()
        p.write(line: "one")
        p.write(line: "two")
        var got: [String] = []
        for await line in p.lines {
            got.append(line)
            if got.count == 2 { break }
        }
        #expect(got == ["one", "two"])
        p.terminate()
    }

    @Test func terminateEndsTheStream() async throws {
        let p = cat()
        try p.run()
        p.terminate()
        var count = 0
        for await _ in p.lines { count += 1 }
        #expect(count == 0)
        #expect(p.exitCode != nil)
    }
}

/// How a child is ended: stdin closed, a second to go, then its whole
/// process group signalled (PandaCode's `finish_child`).
@Suite(.timeLimit(.minutes(1)))
struct LineProcessStopTests {
    private func shell(_ script: String) -> LineProcess {
        LineProcess(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script],
                    cwd: FileManager.default.temporaryDirectory, environment: [:])
    }

    /// Reads to the end: the stream finishes when the process has ended.
    private func drain(_ p: LineProcess) async -> [String] {
        var lines: [String] = []
        for await line in p.lines { lines.append(line) }
        return lines
    }

    private func alive(_ pid: pid_t) -> Bool { kill(pid, 0) == 0 }

    @Test func theChildLeadsAGroupOfItsOwn() throws {
        let p = shell("sleep 5")
        try p.run()
        defer { p.stop() }
        #expect(getpgid(p.pid) == p.pid)
        #expect(getpgid(p.pid) != getpgid(0))
    }

    @Test func aChildThatEndsOnEOFIsNotSignalled() async throws {
        let p = shell("cat")
        try p.run()
        p.write(line: "hello")
        p.stop()
        #expect(await drain(p) == ["hello"])
        #expect(p.exitCode == 0, "closed stdin was enough")
    }

    @Test func stopReachesWhatTheChildStarted() async throws {
        // Both ignore TERM, so only the group's KILL ends them.
        let p = shell(#"trap "" TERM; sleep 30 & echo $!; wait"#)
        try p.run()
        var lines = p.lines.makeAsyncIterator()
        let line = try #require(await lines.next())
        let orphan = try #require(pid_t(line))
        #expect(alive(orphan))
        let started = Date()
        p.stop()
        while await lines.next() != nil {}
        for _ in 0..<40 where alive(orphan) { try await Task.sleep(for: .milliseconds(50)) }
        #expect(!alive(orphan), "the grandchild went with the group")
        #expect(Date().timeIntervalSince(started) < 5)
    }

    @Test func aLineTooLongEndsTheProcess() async throws {
        let p = shell(#"head -c 5000000 /dev/zero | tr "\0" x; sleep 30"#)
        try p.run()
        #expect(await drain(p).isEmpty)
        #expect(p.errorText.contains("longer than 4 MiB"))
    }

    @Test func onlyTheEndOfStderrIsKept() async throws {
        let p = shell(#"head -c 40000 /dev/zero | tr "\0" e >&2; printf "last" >&2"#)
        try p.run()
        _ = await drain(p)
        #expect(p.errorText.utf8.count == LineProcess.stderrLimit)
        #expect(p.errorText.hasSuffix("last"))
    }

    @Test func aProcessLongGoneIsNotSignalledAgain() async throws {
        let p = shell("exit 0")
        try p.run()
        _ = await drain(p)
        #expect(p.endedBeforeStop == false)
        p.stop()
        #expect(p.endedBeforeStop, "its group was swept when it ended; a reused id is never signalled")
    }
}
