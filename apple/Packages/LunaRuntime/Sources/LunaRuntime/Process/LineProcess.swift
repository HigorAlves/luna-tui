import Foundation

/// A child process spoken to one line at a time: lines in on stdin, lines
/// out on stdout. stderr is kept for the error message when it dies.
public final class LineProcess: @unchecked Sendable {
    public let lines: AsyncStream<String>
    private let continuation: AsyncStream<String>.Continuation
    private let process = Process()
    private let input = Pipe(), output = Pipe(), errors = Pipe()
    private let lock = NSLock()
    private var carry = ""
    private var stderr = Data()
    private var exit: Int32?
    /// Whether it had already ended when `stop()` came: its group was swept
    /// then, and its id may belong to someone else by now.
    public private(set) var endedBeforeStop = false
    /// Why the process was ended from this side, when it was.
    private var failure: String?
    /// stdin was closed: nothing more is written to it.
    private var inputClosed = false

    /// A line longer than this is not a frame anyone sends: the run ends.
    public static let lineLimit = 4 << 20
    /// The end of stderr kept for the error message.
    public static let stderrLimit = 16 << 10

    public init(executable: URL, arguments: [String], cwd: URL, environment: [String: String]) {
        (lines, continuation) = AsyncStream.makeStream(of: String.self)
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = cwd
        process.environment = Self.environment(adding: environment, to: ProcessInfo.processInfo.environment)
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
    }

    /// Luna's own environment (but never the machine's token) with `extra` on top. An empty value means
    /// "take it away", so a transport can unset what Luna inherited.
    public static func environment(adding extra: [String: String], to base: [String: String]) -> [String: String] {
        var env = ChildEnvironment.withoutMachineToken(base)
        env.merge(extra) { $1 }
        return env.filter { !$0.value.isEmpty }
    }

    /// Why it failed: what this side saw, else the end of what it wrote to stderr.
    public var errorText: String { lock.withLock { failure ?? String(decoding: stderr, as: UTF8.self) } }

    /// The child's pid; its process group has the same id (`Process` gives
    /// every child a group of its own).
    public var pid: pid_t { process.processIdentifier }

    /// Whether it was started and has not ended.
    public var isRunning: Bool { process.isRunning }

    /// The exit status once the process has ended.
    public var exitCode: Int32? { lock.withLock { exit } }

    public func run() throws {
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            guard let self else { return }
            let data = handle.availableData
            if data.isEmpty { return }
            let (ready, tooLong) = self.lock.withLock { () -> ([String], Bool) in
                guard self.failure == nil else { return ([], false) }
                let lines = Self.split(data, carry: &self.carry)
                guard self.carry.utf8.count > Self.lineLimit else { return (lines, false) }
                self.failure = "A line from the agent was longer than 4 MiB."
                self.carry = ""
                return (lines, true)
            }
            for line in ready { self.continuation.yield(line) }
            if tooLong { self.stop() }
        }
        errors.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard let self else { return }
            self.lock.withLock {
                self.stderr.append(data)
                if self.stderr.count > Self.stderrLimit { self.stderr.removeFirst(self.stderr.count - Self.stderrLimit) }
            }
        }
        process.terminationHandler = { [weak self] p in
            // Whatever the child left in its group goes now, while that id is still its own.
            killpg(p.processIdentifier, SIGKILL)
            guard let self else { return }
            self.output.fileHandleForReading.readabilityHandler = nil
            self.errors.fileHandleForReading.readabilityHandler = nil
            // Whatever the pipe still holds, so a last line without a newline is not lost.
            let rest = self.output.fileHandleForReading.readDataToEndOfFile()
            let ready = self.lock.withLock { () -> [String] in
                guard self.failure == nil else { self.exit = p.terminationStatus; return [] }
                var lines = Self.split(rest, carry: &self.carry)
                if !self.carry.isEmpty { lines.append(self.carry); self.carry = "" }
                self.exit = p.terminationStatus
                return lines
            }
            for line in ready { self.continuation.yield(line) }
            self.continuation.finish()
        }
        try process.run()
    }

    /// A line to the child's stdin. Once stdin is closed, or the child is
    /// gone (EPIPE), the line is dropped: `FileHandle.write(_:)` raised an
    /// Objective-C exception there, which no Swift code can catch.
    public func write(line: String) {
        guard process.isRunning, !lock.withLock({ inputClosed }) else { return }
        // Not under the lock: a full pipe blocks the write, and the reader takes
        // the lock. A close that slips in between makes this throw, not raise.
        try? input.fileHandleForWriting.write(contentsOf: Data((line + "\n").utf8))
    }

    public func closeInput() {
        guard lock.withLock({ () -> Bool in defer { inputClosed = true }; return !inputClosed }) else { return }
        try? input.fileHandleForWriting.close()
    }

    public func terminate() {
        if process.isRunning { process.terminate() }
    }

    /// Ends the process the way PandaCode's `finish_child` does: stdin closed,
    /// a second to finish, TERM to its whole group, half a second, then KILL
    /// to the group whatever happened, so nothing it started outlives it.
    /// Returns at once; the escalation runs off the caller's thread.
    public func stop() {
        closeInput()
        let group = pid
        guard group > 0 else { return }
        // Long gone: swept when it ended; its id is not signalled again.
        guard process.isRunning else { lock.withLock { endedBeforeStop = true }; return }
        Task.detached { [self] in
            if await self.ended(within: .seconds(1)) == false {
                killpg(group, SIGTERM)
                _ = await self.ended(within: .milliseconds(500))
            }
            killpg(group, SIGKILL)
        }
    }

    /// Whether the process ended within `wait`.
    private func ended(within wait: Duration) async -> Bool {
        let deadline = ContinuousClock.now + wait
        while process.isRunning, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(20)) }
        return !process.isRunning
    }

    /// Whole lines in `data`, the rest kept in `carry` for the next read.
    /// Empty lines are dropped: nothing speaks in them.
    public static func split(_ data: Data, carry: inout String) -> [String] {
        carry += String(decoding: data, as: UTF8.self)
        var out: [String] = []
        while let nl = carry.firstIndex(of: "\n") {
            let line = String(carry[..<nl])
            carry = String(carry[carry.index(after: nl)...])
            if !line.isEmpty { out.append(line) }
        }
        return out
    }
}
