import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// Luna's log is written off the caller's thread, through one open file, and
/// is capped. These run against a temporary directory: the real `nb.log` is
/// never written by the test host.
struct LogFileTests {

    private let date = Date(timeIntervalSince1970: 1_790_000_000)

    /// The stamp as the log has always written it: a formatter built for the
    /// line, in the user's own locale and zone.
    private var stamp: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.string(from: date)
    }

    private func directory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LogFileTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func text(_ url: URL) -> String {
        (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }

    /// The messages in a log file, without their stamps.
    private func messages(_ url: URL) -> [String] {
        text(url).split(separator: "\n").map { String($0.dropFirst(stamp.count + 1)) }
    }

    @Test func aLineIsItsStampThenTheMessage() throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("nb.log")
        let log = LogFile(url: url)

        log.write("SessionStart demo from ghostty (abcd1234)", at: date)
        log.flush()

        #expect(text(url) == "\(stamp) SessionStart demo from ghostty (abcd1234)\n")
    }

    @Test func linesAreAppendedInTheOrderTheyWereWritten() throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("nb.log")
        try Data("\(stamp) from the last launch\n".utf8).write(to: url)
        let log = LogFile(url: url)

        for i in 0..<50 { log.write("line \(i)", at: date) }
        log.flush()

        #expect(messages(url) == ["from the last launch"] + (0..<50).map { "line \($0)" })
    }

    /// The directory is Luna's to make: a first launch has no `Logs/Luna`.
    @Test func theDirectoryIsCreatedWhenMissing() throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("Logs/Luna/nb.log")
        let log = LogFile(url: url)

        log.write("first", at: date)
        log.flush()
        #expect(messages(url) == ["first"])
    }

    /// The cap here is passed by the fourth line.
    @Test func aFullLogMovesAsideAndStartsAgain() throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("nb.log")
        let lineBytes = "\(stamp) line 0\n".utf8.count
        let log = LogFile(url: url, maxBytes: lineBytes * 4 - 1)

        for i in 0..<10 { log.write("line \(i)", at: date) }
        log.flush()

        #expect(messages(url) == ["line 8", "line 9"], "the newest lines are in the log itself")
        #expect(messages(url.appendingPathExtension("1")) == ["line 4", "line 5", "line 6", "line 7"],
                "the log before it is kept once, replacing the one before that")
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
        #expect(files == ["nb.log", "nb.log.1"], "nothing else accumulates")
    }

    /// What an earlier launch wrote counts: the cap is on the file, not the run.
    @Test func aLogAlreadyPastTheCapMovesAsideOnTheFirstLine() throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("nb.log")
        let old = String(repeating: "\(stamp) old\n", count: 10)
        try Data(old.utf8).write(to: url)
        let log = LogFile(url: url, maxBytes: 100)

        log.write("new", at: date)
        log.flush()

        #expect(messages(url) == ["new"])
        #expect(text(url.appendingPathExtension("1")) == old)
    }

    /// The file stays open between lines. Deleted underneath, to clear it, the
    /// next line starts it again rather than going to a file with no name.
    @Test func aLogDeletedUnderneathStartsAgain() throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("nb.log")
        let log = LogFile(url: url)

        log.write("before", at: date)
        log.flush()
        try FileManager.default.removeItem(at: url)
        log.write("after", at: date)
        log.flush()

        #expect(messages(url) == ["after"])
    }
}
