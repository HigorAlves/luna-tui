import Foundation
import Darwin

/// A program on a pseudo-terminal of its own (Labs: Session tools, direct
/// build): `openpty`, then `posix_spawn` in a new session with the PTY as its
/// controlling terminal and its stdin, stdout and stderr. Its bytes come out
/// of `output` as they are read; `write` types into it; `resize` tells it the
/// view's size. The terminal view runs `claude --resume` or `codex resume` on
/// it, never in the test host (a test runs `/bin/sh` in a temp folder).
public final class PTYProcess: @unchecked Sendable {
    public struct Failure: LocalizedError {
        public let message: String
        public var errorDescription: String? { message }
    }

    public let output: AsyncStream<Data>
    private let continuation: AsyncStream<Data>.Continuation
    private let lock = NSLock()
    private var master: Int32 = -1
    private var source: DispatchSourceRead?
    public private(set) var pid: pid_t = 0
    private var exitCode: Int32?
    private let queue = DispatchQueue(label: "dev.higoralves.Luna.pty")

    public init() {
        (output, continuation) = AsyncStream.makeStream(of: Data.self, bufferingPolicy: .unbounded)
    }

    /// Starts `executable` with `arguments` in `cwd`, `environment` its whole environment.
    public func start(executable: String, arguments: [String], cwd: URL, environment: [String: String],
               cols: Int, rows: Int) throws {
        var m: Int32 = -1, s: Int32 = -1
        var size = winsize(ws_row: UInt16(clamping: rows), ws_col: UInt16(clamping: cols), ws_xpixel: 0, ws_ypixel: 0)
        guard openpty(&m, &s, nil, nil, &size) == 0 else { throw Failure(message: "Couldn't open a terminal (\(errno)).") }
        guard let name = ptsname(m).map({ String(cString: $0) }) else { close(m); close(s); throw Failure(message: "No terminal name.") }

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        // In its new session, opening the terminal by name makes it the controlling one.
        posix_spawn_file_actions_addopen(&actions, 0, name, O_RDWR, 0)
        posix_spawn_file_actions_adddup2(&actions, 0, 1)
        posix_spawn_file_actions_adddup2(&actions, 0, 2)
        posix_spawn_file_actions_addclose(&actions, m)
        posix_spawn_file_actions_addclose(&actions, s)
        posix_spawn_file_actions_addchdir_np(&actions, cwd.path)

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT))

        let argv = ([executable] + arguments).map { strdup($0) } + [nil]
        let envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { argv.forEach { free($0) }; envp.forEach { free($0) } }
        var child: pid_t = 0
        let rc = posix_spawn(&child, executable, &actions, &attributes, argv, envp)
        close(s)
        guard rc == 0 else { close(m); throw Failure(message: "Couldn't start \(URL(fileURLWithPath: executable).lastPathComponent) (\(rc)).") }
        lock.withLock { master = m; pid = child }

        let read = DispatchSource.makeReadSource(fileDescriptor: m, queue: queue)
        read.setEventHandler { [weak self] in
            guard let self else { return }
            var buffer = [UInt8](repeating: 0, count: 16 * 1024)
            let n = Darwin.read(m, &buffer, buffer.count)
            if n > 0 { self.continuation.yield(Data(buffer.prefix(n))) } else { self.finish() }
        }
        read.setCancelHandler { close(m) }
        lock.withLock { source = read }
        read.resume()
    }

    /// Typing: the bytes go to the program as if from a keyboard.
    public func write(_ data: Data) {
        let fd = lock.withLock { master }
        guard fd >= 0 else { return }
        data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let n = Darwin.write(fd, raw.baseAddress!.advanced(by: offset), raw.count - offset)
                if n <= 0 { break }
                offset += n
            }
        }
    }

    public func resize(cols: Int, rows: Int) {
        let fd = lock.withLock { master }
        guard fd >= 0 else { return }
        var size = winsize(ws_row: UInt16(clamping: rows), ws_col: UInt16(clamping: cols), ws_xpixel: 0, ws_ypixel: 0)
        _ = ioctl(fd, TIOCSWINSZ, &size)
    }

    /// Hangs up on it (as closing a terminal window does), then kills it if it stays.
    public func terminate() {
        let child = lock.withLock { pid }
        guard child > 0 else { return }
        kill(child, SIGHUP)
        queue.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, self.lock.withLock({ self.exitCode == nil }) else { return }
            kill(child, SIGKILL)
        }
    }

    /// Its exit status once it ended (reaped), nil while it runs.
    public var status: Int32? { lock.withLock { exitCode } }

    private func finish() {
        let (read, child) = lock.withLock { () -> (DispatchSourceRead?, pid_t) in
            defer { source = nil; master = -1 }
            return (source, pid)
        }
        guard let read else { return }
        read.cancel()
        var code: Int32 = 0
        if child > 0, waitpid(child, &code, 0) == child {
            lock.withLock { exitCode = (code & 0x7f) == 0 ? (code >> 8) & 0xff : 128 + (code & 0x7f) }
        }
        continuation.finish()
    }
}
