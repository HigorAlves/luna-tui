#if !APPSTORE
import Foundation
import LunaRuntime

enum MachineRunEvent: Equatable, Sendable {
    case lines([String])
    case ended(code: Int32)
    /// It never started.
    case failed(String)
}

/// Runs a command in the machine's checkout, saying what it says.
@MainActor
protocol MachineCommandRunner: AnyObject {
    /// `check` looks at the folder once more as the process is about to start; why not, when not.
    func run(_ command: MachineCommand, in folder: URL, check: @escaping @MainActor () -> String?, heard: @escaping @MainActor (MachineRunEvent) -> Void)
    /// Asks it to end; what it had started goes on.
    func cancel()
    /// Luna is quitting: asked to end, and not waited for.
    func quitting()
}

/// A command's output as lines: split in bytes (a character or a CR LF may be cut
/// between two reads), without a terminal's colours, links and titles, each line
/// the last of what it wrote over itself, and no longer than `lineLimit`.
struct MachineOutput {
    static let lineLimit = 4096
    private var line: [UInt8] = []
    private var cut = false
    /// A CR was read: the line ends if an LF follows, else it is written over.
    private var returned = false

    mutating func feed(_ data: Data) -> [String] {
        var lines: [String] = []
        for byte in data {
            if byte == 0x0A {
                if let text = take() { lines.append(text) }
                continue
            }
            if returned { start() }
            if byte == 0x0D { returned = true; continue }
            if line.count < Self.lineLimit { line.append(byte) } else { cut = true }
        }
        return lines
    }

    /// What is left without a line's end.
    mutating func finish() -> [String] { take().map { [$0] } ?? [] }

    /// Something between two reads was let go: what follows starts over.
    mutating func gap() { start() }

    private mutating func start() {
        line.removeAll(keepingCapacity: true)
        cut = false
        returned = false
    }

    /// The line so far; nil for an empty one.
    private mutating func take() -> String? {
        let text = Self.plain(String(decoding: line, as: UTF8.self)) + (cut ? "…" : "")
        start()
        return text.isEmpty ? nil : text
    }

    /// Without escapes: colours and moves (CSI), links and titles (OSC), DCS and its kin, charsets, and stray controls.
    static func plain(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: { $0.value < 0x20 && $0 != "\t" || $0.value == 0x7F }) else { return text }
        let escape = /\u{1B}(?:\[[0-?]*[ -\/]*[@-~]|\][^\u{07}\u{1B}]*(?:\u{07}|\u{1B}\\|$)|[PX^_][^\u{1B}]*(?:\u{1B}\\|$)|[ -\/]+[0-~]|[0-~])/
        let bare = text.replacing(escape, with: "")
        return String(String.UnicodeScalarView(bare.unicodeScalars.filter { $0 == "\t" || ($0.value >= 0x20 && $0.value != 0x7F) }))
    }
}

/// What a command wrote and Luna hasn't read yet: the newest `limit` pieces, so
/// a command that says more than can be read costs no more memory.
final class MachineBacklog: @unchecked Sendable {
    enum Next { case chunk(Data, afterGap: Bool), none, ended }
    /// A pipe's read is 64 KB at most.
    static let limit = 64

    private let lock = NSLock()
    private var chunks: [Data] = []
    private var gap = false
    private var isOver = false
    private let (pokes, poke) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))

    /// Says there may be something; ends with it.
    var wakes: AsyncStream<Void> { pokes }
    var count: Int { lock.withLock { chunks.count } }

    func add(_ data: Data) {
        lock.withLock {
            guard !isOver else { return }
            chunks.append(data)
            if chunks.count > Self.limit { chunks.removeFirst(); gap = true }
        }
        poke.yield()
    }

    func next() -> Next {
        lock.withLock {
            guard !chunks.isEmpty else { return isOver ? .ended : .none }
            defer { gap = false }
            return .chunk(chunks.removeFirst(), afterGap: gap)
        }
    }

    /// Lets go of what wasn't read.
    func drop() { lock.withLock { if !chunks.isEmpty { chunks = []; gap = true } } }

    func finish() {
        lock.withLock { isOver = true }
        poke.yield()
        poke.finish()
    }
}

/// The app's: `make`, as the user's terminal finds it, both its outputs as
/// one, in Luna's own environment (what the user's shell exports isn't in it)
/// and the machine's token with it, the one command Luna hands that to. It is
/// over when the process is: a child that kept the output open doesn't keep
/// it. Never in the test host, but for its own suite's harmless folders.
final class MachineProcessRunner: MachineCommandRunner {
    static let noMake = "make isn't on this Mac: run xcode-select --install in a terminal, then try again."

    private let allowed: Bool
    private let environment: [String: String]
    private let grace: Duration
    private let drain: Duration
    private let locate: @MainActor () async -> (url: URL?, path: String?)
    private let hasTools: @MainActor () async -> Bool
    private var current: Run?

    /// One run: its process, and whether it was cancelled.
    @MainActor private final class Run {
        let backlog = MachineBacklog()
        var process: Process?
        var isCancelled = false
        /// Ends once its whole group is gone, or was killed.
        var sweep: Task<Void, Never>?

        func term() { if let process { killpg(process.processIdentifier, SIGTERM) } }
    }

    init(allowed: Bool = !HookServer.isTestHost, environment: [String: String] = ProcessInfo.processInfo.environment,
         grace: Duration = .seconds(8), drain: Duration = .milliseconds(500),
         locate: @escaping @MainActor () async -> (url: URL?, path: String?) = MachineProcessRunner.find,
         hasTools: @escaping @MainActor () async -> Bool = MachineProcessRunner.tools) {
        self.allowed = allowed
        self.environment = environment
        self.grace = grace
        self.drain = drain
        self.locate = locate
        self.hasTools = hasTools
    }

    static func find() async -> (url: URL?, path: String?) { await LoginShell.locate("make", fallbacks: ["/usr/bin/make"]) }

    /// Whether Apple's command line tools are there: without them /usr/bin/make only puts up an installer.
    static func tools() async -> Bool {
        await LoginShell.run(URL(fileURLWithPath: "/usr/bin/xcode-select"), ["-p"], path: nil, timeout: 5)?.exitCode == 0
    }

    func run(_ command: MachineCommand, in folder: URL, check: @escaping @MainActor () -> String?, heard: @escaping @MainActor (MachineRunEvent) -> Void) {
        guard allowed else { heard(.failed("Not in the test host.")); return }
        let run = Run()
        current = run
        Task {
            let found = await locate()
            guard let make = found.url else { heard(.failed(Self.noMake)); return }
            if make.path == "/usr/bin/make" {
                guard await hasTools() else { heard(.failed(Self.noMake)); return }
            }
            guard !run.isCancelled else { heard(.ended(code: SIGTERM)); return }
            if let problem = check() { heard(.failed(problem)); return }
            await start(run, make, command, in: folder, path: found.path, heard: heard)
        }
    }

    private func start(_ run: Run, _ make: URL, _ command: MachineCommand, in folder: URL, path: String?,
                       heard: @escaping @MainActor (MachineRunEvent) -> Void) async {
        let process = Process(), pipe = Pipe(), backlog = run.backlog
        process.executableURL = make
        process.arguments = command.arguments
        process.currentDirectoryURL = folder
        var environment = environment
        if let path { environment["PATH"] = path }
        // No prompts, no colour.
        environment["CI"] = "1"
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = pipe
        let (exits, exited) = AsyncStream<Int32>.makeStream()
        let reading = pipe.fileHandleForReading
        reading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; backlog.finish() } else { backlog.add(data) }
        }
        process.terminationHandler = { exited.yield($0.terminationStatus); exited.finish() }
        do { try process.run() } catch {
            reading.readabilityHandler = nil
            heard(.failed("Couldn't run make: \(error.localizedDescription)"))
            return
        }
        run.process = process
        let output = Task { @MainActor in
            var reader = MachineOutput()
            reading: for await _ in backlog.wakes {
                while true {
                    switch backlog.next() {
                    case .chunk(let data, let afterGap):
                        if afterGap { reader.gap() }
                        let lines = reader.feed(data)
                        if !lines.isEmpty { heard(.lines(lines)) }
                        // A flood leaves the window its turns.
                        await Task.yield()
                        continue
                    case .none: continue reading
                    case .ended: break reading
                    }
                }
            }
            let rest = reader.finish()
            if !rest.isEmpty { heard(.lines(rest)) }
        }
        var code: Int32 = -1
        for await status in exits { code = status }
        // Cancelled, it is over once all of its group is: make may be gone before what it ran.
        await run.sweep?.value
        // What it had written is read; what something it left behind still holds open isn't waited for.
        let late = Task { try? await Task.sleep(for: drain); backlog.finish() }
        await output.value
        late.cancel()
        reading.readabilityHandler = nil
        // Cancelled during that: the same.
        await run.sweep?.value
        if current === run { current = nil }
        heard(.ended(code: code))
    }

    func cancel() {
        guard let run = current, !run.isCancelled else { return }
        run.isCancelled = true
        run.backlog.drop()
        guard let process = run.process else { return }
        let group = process.processIdentifier, grace = grace
        // docker compose needs a while to let go of a build.
        run.term()
        run.sweep = Task.detached {
            let end = ContinuousClock.now + grace
            while killpg(group, 0) == 0, ContinuousClock.now < end { try? await Task.sleep(for: .milliseconds(20)) }
            if killpg(group, 0) == 0 { killpg(group, SIGKILL) }
        }
    }

    func quitting() {
        guard let run = current else { return }
        run.isCancelled = true
        run.term()
    }
}
#endif
