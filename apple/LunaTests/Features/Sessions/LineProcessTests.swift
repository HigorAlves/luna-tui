import Testing
import Foundation
import LunaRuntime

/// Writing after stdin closed, or after the child is gone, drops the line:
/// `FileHandle.write(_:)` raised an Objective-C exception there and took Luna down.
@Suite(.tags(.process))
struct LineProcessWriteTests {
    @Test func aLineAfterCloseInputIsDropped() async throws {
        let p = LineProcess(executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["5"],
                            cwd: URL(fileURLWithPath: NSTemporaryDirectory()), environment: [:])
        try p.run()
        p.closeInput()
        p.write(line: "after close")
        p.closeInput()
        p.terminate()
        for await _ in p.lines {}
        #expect(p.exitCode != nil)
    }

    @Test func aLineToAChildThatStoppedReadingIsDropped() async throws {
        // Closes its stdin at once, says so, then lingers: the next write meets EPIPE.
        let p = LineProcess(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "exec 0<&-; echo closed; sleep 5"],
                            cwd: URL(fileURLWithPath: NSTemporaryDirectory()), environment: [:])
        try p.run()
        var lines = p.lines.makeAsyncIterator()
        #expect(await lines.next() == "closed")
        for i in 0..<20 { p.write(line: "line \(i)") }
        p.terminate()
        while await lines.next() != nil {}
        #expect(p.exitCode != nil)
    }
}
