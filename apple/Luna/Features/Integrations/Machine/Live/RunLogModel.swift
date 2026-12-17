#if !APPSTORE
import Foundation
import LunaMachine
import Observation

// MARK: - RunLogModel
// A run's log as it is written, for the viewer: the machine's own stream,
// gone on after the last line held when it drops, and read only while the
// viewer is up and not paused (the machine follows the container only then).
// Every line is redacted by the machine before it leaves; what is held stays
// in memory, its last 20,000 lines, and is never logged.

@MainActor
@Observable
final class RunLogModel {
    enum State: Equatable {
        case connecting, live, paused, ended
        /// It dropped: why, and it tries again by itself.
        case down(String)
        /// The machine has none for it, in its words.
        case none(String)
    }

    let task: String
    private(set) var run: TaskRun
    private(set) var state: State = .connecting
    private(set) var buffer: RunLogBuffer
    var query = "" { didSet { if query != oldValue { find() } } }
    /// The lines that match, and the one the find stands on.
    private(set) var matches: [Int] = []
    private(set) var match: Int?
    /// It shows the newest line as it comes; off while you read above it.
    var follows = true

    @ObservationIgnored private let client: () -> MachineClient
    @ObservationIgnored private let wait: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var waiting: [RunLogLine] = []
    @ObservationIgnored private var flushing: Task<Void, Never>?
    @ObservationIgnored private var lastWord = ContinuousClock.now
    private let quiet: Duration

    /// Lines that come within it are shown at once; a stream without a word this long is dropped.
    static let flushPause: Duration = .milliseconds(80)
    static let quietLimit: Duration = .seconds(45)

    init(task: String, run: TaskRun, cap: Int = 20_000, client: @escaping () -> MachineClient, quiet: Duration = RunLogModel.quietLimit,
         wait: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.task = task
        self.run = run
        self.client = client
        self.quiet = quiet
        self.wait = wait
        buffer = RunLogBuffer(cap: cap)
    }

    var isOver: Bool { if case .ended = state { true } else if case .none = state { true } else { false } }
    var isPaused: Bool { state == .paused }

    /// "Live · 1,204 lines", "Paused at line 1,204".
    var line: String {
        let count = buffer.lines.count + buffer.dropped
        let lines = count == 0 ? "" : " · \(count.formatted()) \(count == 1 ? "line" : "lines")"
        return switch state {
        case .connecting: "Reading…"
        case .live: "Live" + lines
        case .paused: "Paused" + lines
        case .ended: "Ended" + lines
        case .down: "Not reachable" + lines
        case .none: "No log"
        }
    }

    // MARK: Following

    func open() {
        guard loop == nil, !isOver else { return }
        loop = Task { [weak self] in await self?.follow() }
    }

    /// The viewer is gone: nothing is followed.
    func close() {
        loop?.cancel()
        loop = nil
        flush()
    }

    func togglePause() {
        if isOver { return }
        if isPaused {
            follows = true
            open()
        } else {
            close()
            state = .paused
        }
    }

    private func follow() async {
        var attempt = 0
        while !Task.isCancelled {
            if state != .live { state = .connecting }
            do {
                let stream = try await client().runLogStream(task: task, run: run.id, after: buffer.last)
                try Task.checkCancellation()
                state = .live
                lastWord = .now
                let dog = watch(stream: loop)
                defer { dog.cancel() }
                for try await event in stream {
                    try Task.checkCancellation()
                    lastWord = .now
                    attempt = 0
                    switch event {
                    case .line(let line): take(line)
                    case .end:
                        flush()
                        state = .ended
                        loop = nil
                        return
                    case .ping, .other: break
                    }
                }
                try Task.checkCancellation()
                flush()
                state = .down("The log stopped coming.")
            } catch let error as MachineError {
                if Task.isCancelled { return }
                flush()
                if case .api(let status, _, let message, _) = error, (400..<500).contains(status), status != 429 {
                    state = .none(status == 404 ? "The Harness keeps no log of this run." : OpsText.line(message, max: 300))
                    loop = nil
                    return
                }
                state = .down(MachineOpsDomain.words(error))
            } catch {
                if Task.isCancelled { return }
                flush()
                state = .down("The log stopped coming.")
            }
            let pause = Duration.seconds(min(30, 1 << min(attempt, 5)))
            attempt += 1
            try? await wait(pause)
        }
    }

    /// A stream that is open and says nothing (the machine pings every 15 s) is begun again.
    private func watch(stream: Task<Void, Never>?) -> Task<Void, Never> {
        Task { [weak self, quiet] in
            while !Task.isCancelled {
                try? await Task.sleep(for: quiet / 3)
                guard !Task.isCancelled, let self, state == .live, ContinuousClock.now - lastWord > quiet else { continue }
                close()
                state = .down("The log stopped coming.")
                open()
                return
            }
        }
    }

    private func take(_ line: RunLogLine) {
        waiting.append(line)
        guard flushing == nil else { return }
        flushing = Task { [weak self, wait] in
            try? await wait(Self.flushPause)
            if !Task.isCancelled { self?.flush() }
        }
    }

    private func flush() {
        flushing?.cancel()
        flushing = nil
        guard !waiting.isEmpty else { return }
        buffer.add(waiting)
        waiting = []
        if !query.isEmpty { matches = buffer.matches(query) }
    }

    // MARK: Find and copy

    private func find() {
        matches = buffer.matches(query)
        match = RunLogBuffer.step(matches, from: nil, by: 1)
        if match != nil { follows = false }
    }

    func walk(_ by: Int) {
        match = RunLogBuffer.step(matches, from: match, by: by)
        follows = false
    }

    /// "3 of 12".
    var found: String {
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { return "" }
        guard let match, let at = matches.firstIndex(of: match) else { return matches.isEmpty ? "Nothing found" : "\(matches.count) found" }
        return "\(at + 1) of \(matches.count)"
    }

    /// The text that is held, as drawn.
    var text: String { buffer.text }

    var facts: RunLogKeys.Facts { .init(lines: buffer.lines.count, matches: matches.count, paused: isPaused, ended: isOver) }
}
#endif
