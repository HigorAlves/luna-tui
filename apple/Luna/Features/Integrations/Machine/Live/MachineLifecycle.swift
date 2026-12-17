#if !APPSTORE
import CoreServices
import Foundation
import LunaMachine
import Observation

// MARK: - MachineLifecycle
// Start, Stop and Update of a machine on this Mac, by the repo's own Makefile:
// each only from the user's click in Settings → Luna machine, exactly the
// command shown, in the folder the user chose. Stop and Update say what runs
// there first and ask, and so does Start when something answers. Nothing here
// ever takes the machine's data away: `down` keeps it, and Luna runs nothing else.

/// The commands, and nothing else.
enum MachineCommand: CaseIterable, Equatable, Sendable {
    case start, stop, update

    var target: String { switch self { case .start: "up"; case .stop: "down"; case .update: "update" } }
    /// The Makefile by its name: make would take a GNUmakefile first.
    var arguments: [String] { ["-f", "Makefile", target] }
    /// As shown: "make -f Makefile up".
    var line: String { "make " + arguments.joined(separator: " ") }

    /// As copied, to run in a terminal.
    func copied(in folder: URL) -> String {
        "cd '" + folder.path.replacingOccurrences(of: "'", with: #"'\''"#) + "' && " + line
    }
}

/// Whether a folder is the machine's checkout, and where its machine answers. Pure but for the reads.
enum MachineFolder {
    /// Why it isn't, as an "Off" reason; nil when it is.
    nonisolated static func problem(_ folder: URL) -> String? {
        let fm = FileManager.default
        var isFolder: ObjCBool = false
        guard fm.fileExists(atPath: folder.path, isDirectory: &isFolder), isFolder.boolValue else { return "that folder isn't there any more" }
        guard let text = read("Makefile", in: folder) else { return "that folder has no Makefile" }
        if fm.fileExists(atPath: folder.appending(path: "GNUmakefile").path) { return "that folder has a GNUmakefile beside its Makefile" }
        guard fm.fileExists(atPath: folder.appending(path: "apps/machine").path, isDirectory: &isFolder), isFolder.boolValue else {
            return "that folder has no apps/machine"
        }
        let targets = targets(in: text)
        for needed in [MachineCommand.start, .stop] where !targets.contains(needed.target) { return "its Makefile has no \(needed.target) target" }
        return nil
    }

    /// A problem as a sentence.
    nonisolated static func sentence(_ problem: String) -> String { problem.prefix(1).uppercased() + problem.dropFirst() + "." }

    nonisolated static func has(_ command: MachineCommand, in folder: URL) -> Bool {
        read("Makefile", in: folder).map { targets(in: $0).contains(command.target) } ?? false
    }

    private enum Text { case none, unreadable, text(String) }

    /// A regular file's text, 1 MB at most; a pipe or a device in its place is never waited for.
    private nonisolated static func text(_ name: String, in folder: URL) -> Text {
        let descriptor = Darwin.open(folder.appending(path: name, directoryHint: .notDirectory).path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return errno == ENOENT ? .none : .unreadable }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= 1 << 20,
              let data = try? handle.readToEnd() ?? Data(), let text = String(data: data, encoding: .utf8) else { return .unreadable }
        return .text(text)
    }

    private nonisolated static func read(_ name: String, in folder: URL) -> String? {
        if case .text(let text) = text(name, in: folder) { text } else { nil }
    }

    /// The plain targets a Makefile names: "up:" at a line's start, not "up :=" nor a recipe.
    nonisolated static func targets(in makefile: String) -> Set<String> {
        var found: Set<String> = []
        for line in makefile.split(whereSeparator: \.isNewline) {
            guard let match = line.wholeMatch(of: /([A-Za-z0-9_.\- ]+?)\s*:(?![=:]).*/), !line.hasPrefix(" ") else { continue }
            for name in match.output.1.split(separator: " ") { found.insert(String(name)) }
        }
        return found
    }

    /// The port compose publishes the machine on, as compose picks it: the environment, then the folder's
    /// .env (of which only this line is looked at), then 4318. Nil when that can't be told: a line that
    /// names it and says no port, or a .env that can't be read.
    nonisolated static func port(_ folder: URL, environment: [String: String]) -> Int? {
        let name = "MACHINE_DOCKER_PORT"
        func number(_ set: String) -> Int? { UInt16(set).map(Int.init).flatMap { $0 > 0 ? $0 : nil } }
        if let set = environment[name], !set.isEmpty { return number(set) }
        switch text(".env", in: folder) {
        case .none: return 4318
        case .unreadable: return nil
        case .text(let file):
            var port: Int? = 4318
            for line in file.split(whereSeparator: \.isNewline) {
                let bare = line.trimmingCharacters(in: .whitespaces)
                guard !bare.hasPrefix("#"), bare.firstMatch(of: /\bMACHINE_DOCKER_PORT\b/) != nil else { continue }
                guard let match = bare.wholeMatch(of: /(?:export\s+)?MACHINE_DOCKER_PORT\s*=\s*(["']?)([^"'#]*?)\1\s*(?:#.*)?/) else {
                    // Another variable's value may name it; a line of its own must say a port.
                    if bare.hasPrefix(name) || bare.hasPrefix("export") { return nil }
                    continue
                }
                let set = match.output.2.trimmingCharacters(in: .whitespaces)
                port = set.isEmpty ? 4318 : number(set)
            }
            return port
        }
    }

    /// Whether an address is that machine's: compose publishes it on 127.0.0.1, http, at the root.
    nonisolated static func isCompose(_ endpoint: MachineEndpoint, port: Int?) -> Bool {
        guard let port, endpoint.isLoopback, endpoint.url.scheme == "http", endpoint.url.path().isEmpty else { return false }
        return ["127.0.0.1", "localhost"].contains(endpoint.url.host()) && (endpoint.url.port ?? 80) == port
    }
}

@MainActor
@Observable
final class MachineLifecycle {
    static let shared = MachineLifecycle(
        defaults: HookServer.isTestHost ? nil : .standard, runner: MachineProcessRunner(),
        environment: HookServer.isTestHost ? [:] : ProcessInfo.processInfo.environment,
        endpoint: { MachineConnection.shared.client.endpoint }, ask: MachineLifecycle.askLive, onEnded: MachineLifecycle.endedLive)

    private static func askLive(_ endpoint: MachineEndpoint) async -> Answer { await ask(MachineConnection.shared.client.at(.success(endpoint))) }

    private static func endedLive(_ command: MachineCommand, worked: Bool) {
        // What it said before may not be so any more.
        MachineSettings.shared.forgetAnswer()
        if worked, command != .stop { MachineConnection.shared.reconnect() }
    }

    /// What the machine said runs on it.
    enum Answer: Equatable, Sendable {
        /// Nothing listens there.
        case silent
        /// The tickets a stage runs for, and how many it couldn't be told of.
        case runs([String], unread: Int)
        /// It answered, and not with that.
        case answers(String)
        case unknown(String)
    }

    /// A command asked for and not confirmed.
    struct Asking: Equatable {
        enum State: Equatable {
            case asking
            case answered(Answer)
            /// Luna is set to another machine than the one this folder's commands act on.
            case notAsked(acts: String, set: String)
        }
        var command: MachineCommand
        var state: State
    }

    /// The Luna repository folder, as chosen; `problem` when it isn't one any more.
    private(set) var folder: URL?
    private(set) var problem: String?
    private(set) var hasUpdate = false
    /// The last command that ran, and what it said.
    private(set) var command: MachineCommand?
    private(set) var output: [String] = []
    /// Lines let go from the start of a long output.
    private(set) var dropped = 0
    private(set) var isRunning = false
    private(set) var isCancelling = false
    private(set) var ended: Int32?
    private(set) var failure: String?
    private(set) var wasCancelled = false
    private(set) var startedAt: Date?
    private(set) var endedAt: Date?
    private(set) var asking: Asking?
    /// Start was pressed, and whether something answers is being asked.
    private(set) var isProbing = false
    /// A command Luna's quitting cut short, said until the next one.
    private(set) var cut: String?

    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private let commands: any MachineCommandRunner
    @ObservationIgnored private let environment: [String: String]
    @ObservationIgnored private let endpoint: @MainActor () -> Result<MachineEndpoint, MachineEndpoint.Problem>
    @ObservationIgnored private let ask: @MainActor (MachineEndpoint) async -> Answer
    @ObservationIgnored private let onEnded: @MainActor (MachineCommand, Bool) -> Void
    @ObservationIgnored private let giveUp: Duration
    /// Bumped with each run and each question: a word about the one before says nothing of this one.
    @ObservationIgnored private var run = 0
    @ObservationIgnored private var isQuitting = false
    @ObservationIgnored private var question = 0
    /// Lines not shown yet: a build says hundreds a second, a window shows ten times one.
    @ObservationIgnored private var unshown: [String] = []
    @ObservationIgnored private var showing: Task<Void, Never>?

    /// How many lines of an output are kept.
    nonisolated static let kept = 2000

    init(defaults: UserDefaults?, runner: any MachineCommandRunner, environment: [String: String],
         endpoint: @escaping @MainActor () -> Result<MachineEndpoint, MachineEndpoint.Problem>, ask: @escaping @MainActor (MachineEndpoint) async -> Answer,
         onEnded: @escaping @MainActor (MachineCommand, Bool) -> Void, giveUp: Duration = .seconds(12)) {
        self.defaults = defaults
        commands = runner
        self.environment = environment
        self.endpoint = endpoint
        self.ask = ask
        self.onEnded = onEnded
        self.giveUp = giveUp
        folder = defaults.flatMap { Preference.machineFolder.read(String.self, from: $0) }.map { URL(fileURLWithPath: $0, isDirectory: true) }
        // Only read: Luna may be launched and quit again before anyone looks. The card says it, then it goes.
        cut = defaults.flatMap { Preference.machineCommand.read(String.self, from: $0) }
        look()
    }

    /// The command that runs, kept while it does: one still kept at a launch was cut.
    private func mark(_ line: String?) {
        if let line { defaults?.set(line, forKey: Preference.machineCommand.rawValue) }
        else { defaults?.removeObject(forKey: Preference.machineCommand.rawValue) }
    }

    /// The card has shown what was cut: not said again at the next launch.
    func saidCut() { if !isRunning { mark(nil) } }

    // MARK: The folder

    /// Looks at the folder again: as the pane opens, and before each command.
    func look() {
        problem = folder.flatMap(MachineFolder.problem)
        hasUpdate = folder.map { MachineFolder.has(.update, in: $0) } ?? false
    }

    /// Not under a command, nor under a question about one: its answer is this folder's.
    var canChoose: Bool { !isRunning && asking == nil && !isProbing }

    /// Takes a folder if it is the machine's checkout; answers why not.
    func choose(_ url: URL) -> String? {
        guard canChoose else { return "Off: a command is under way." }
        if let problem = MachineFolder.problem(url) {
            let words = MachineFolder.sentence(problem)
            return problem.hasPrefix("that folder") ? words.dropLast() + ": choose the Luna repository folder." : words
        }
        folder = url
        defaults?.set(url.path, forKey: Preference.machineFolder.rawValue)
        look()
        return nil
    }

    /// Why a command can't run now, as its row says it; nil when it can.
    func off(_ command: MachineCommand) -> String? {
        if isRunning, let now = self.command { return isCancelling ? "Off: cancelling" : "Off: \(now.line) is running" }
        guard folder != nil else { return "Off: choose the Luna repository folder first" }
        if let problem { return "Off: " + problem }
        if command == .update, !hasUpdate { return "Off: no update target yet" }
        return nil
    }

    // MARK: Asking first

    /// A command's button. Stop and Update ask; Start asks when anything answers, or when that can't be told.
    func press(_ command: MachineCommand) async {
        look()
        guard off(command) == nil, asking == nil, !isProbing, let folder else { return }
        question += 1
        let mine = question
        guard case .success(let set) = endpoint(), MachineFolder.isCompose(set, port: MachineFolder.port(folder, environment: environment)) else {
            let port = MachineFolder.port(folder, environment: environment)
            asking = Asking(command: command, state: .notAsked(acts: port.map { "127.0.0.1:\($0)" } ?? "the port its .env names",
                                                               set: (try? endpoint().get().label) ?? "an address that can't be used"))
            return
        }
        if command == .start { isProbing = true } else { asking = Asking(command: command, state: .asking) }
        let answer = await ask(set)
        guard mine == question else { return }
        isProbing = false
        if command == .start, answer == .silent { start(.start) } else { asking = Asking(command: command, state: .answered(answer)) }
    }

    /// The question put away: nothing runs.
    func putAway() {
        question += 1
        asking = nil
        isProbing = false
    }

    /// The question's own button.
    func confirm() {
        guard let asked = asking, asked.state != .asking else { return }
        asking = nil
        look()
        guard off(asked.command) == nil else { return }
        start(asked.command)
    }

    /// What runs on a machine, whole or not, or why that isn't known.
    static func ask(_ client: MachineClient) async -> Answer {
        do {
            let list = try await client.tasks(within: .seconds(5))
            let maybe = list.tasks.filter { $0.running == nil && !$0.isOver }.count
            return .runs(list.tasks.filter { $0.running == true }.map { "\($0.title) · \(doing($0.state))" }, unread: list.unreadable.count + maybe)
        } catch {
            let why = (error as? MachineError)?.message ?? error.localizedDescription
            switch error as? MachineError {
            case .api, .unauthorized, .undecodable: return .answers(why)
            default: break
            }
            // Not asked, or not answered: whether anything is there.
            switch await client.answers(within: .seconds(5)) {
            case .answers: return .answers(why)
            case .silent: return .silent
            case .unknown: return .unknown(why)
            }
        }
    }

    /// The question's words for what was learned.
    nonisolated static func words(_ answer: Answer) -> String {
        switch answer {
        case .silent: return "Nothing answers there now."
        case .answers(let why): return "It is running, and Luna couldn't ask what on. " + why
        case .unknown(let why): return "Luna couldn't tell whether it is running. " + why
        case .runs(let tasks, let unread):
            let maybe = "\(unread) ticket\(unread == 1 ? "" : "s") Luna couldn't read"
            switch (tasks.count, unread) {
            case (0, 0): return "Nothing is running on it."
            case (0, _): return maybe + " may be running."
            case (1, 0): return "1 ticket is running, and stops where it is:"
            case (let n, 0): return "\(n) tickets are running, and stop where they are:"
            case (1, _): return "1 ticket is running, and stops where it is, and \(maybe) may be:"
            case (let n, _): return "\(n) tickets are running, and stop where they are, and \(maybe) may be:"
            }
        }
    }

    /// A state of the machine's as what it is doing; one this build doesn't know is at work.
    nonisolated static func doing(_ state: String) -> String {
        switch state {
        case "setup": "being set up"
        case "triage": "being triaged"
        case "test_design": "its tests are being designed"
        case "implementing": "being built"
        case "verifying": "being verified"
        case "e2e": "end-to-end tests are running"
        case "delivering": "its pull request is being opened"
        case "ci_watch": "CI is being watched"
        case "evidence": "its evidence is being made"
        case "shipping": "being shipped"
        case "reviewing_memory": "its lessons are being kept"
        case "reviewing": "being reviewed"
        case "addressing": "its threads are being answered"
        case "pr_watch": "its pull request is being watched"
        default: "at work"
        }
    }

    // MARK: Running

    private func start(_ command: MachineCommand) {
        guard let folder else { return }
        run += 1
        let mine = run
        self.command = command
        output = []; unshown = []; dropped = 0
        ended = nil; failure = nil; wasCancelled = false; isCancelling = false; endedAt = nil; cut = nil
        isRunning = true
        startedAt = Date()
        mark(command.line)
        commands.run(command, in: folder, check: { MachineFolder.problem(folder).map(MachineFolder.sentence) }) { [weak self] event in
            guard let self, mine == self.run else { return }
            self.heard(event)
        }
    }

    /// Ends the command; given up on if it never does, so the card is never stuck.
    func cancel() {
        guard isRunning, !isCancelling else { return }
        isCancelling = true
        wasCancelled = true
        commands.cancel()
        let mine = run, wait = giveUp
        Task { [weak self] in
            try? await Task.sleep(for: wait)
            guard let self, mine == self.run, self.isRunning else { return }
            self.finish(code: nil, failure: nil)
        }
    }

    private func heard(_ event: MachineRunEvent) {
        guard isRunning else { return }
        switch event {
        case .lines(let lines):
            unshown += lines
            guard showing == nil else { return }
            showing = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(100))
                self?.show()
            }
        case .ended(let code): finish(code: code, failure: nil)
        case .failed(let why): finish(code: nil, failure: why)
        }
    }

    private func show() {
        showing = nil
        guard !unshown.isEmpty else { return }
        output += unshown
        unshown = []
        let spare = output.count - Self.kept
        if spare > 0 { output.removeFirst(spare); dropped += spare }
    }

    private func finish(code: Int32?, failure: String?) {
        show()
        run += 1
        isRunning = false
        isCancelling = false
        ended = code
        endedAt = Date()
        self.failure = failure
        if !isQuitting { mark(nil) }
        if let command { onEnded(command, code == 0 && !wasCancelled) }
    }

    // MARK: Quitting

    /// What quitting now would end, to ask; nil when nothing runs.
    static func quitQuestion(_ lifecycle: MachineLifecycle) -> String? {
        guard lifecycle.isRunning, let command = lifecycle.command else { return nil }
        return "\(command.line) is running. Quitting Luna ends it."
    }

    /// Whether a quit is the session's end (its Apple event's reason): logging out, restarting or
    /// shutting down, asked or not. The Mac isn't held then.
    nonisolated static func endsSession(reason: OSType?) -> Bool {
        guard let reason else { return false }
        return [kAELogOut, kAEReallyLogOut, kAEShowRestartDialog, kAERestart, kAEShowShutdownDialog, kAEShutDown].map { OSType($0) }.contains(reason)
    }

    /// Luna is quitting: the command is ended, and said at the next launch (its mark stays).
    func quitting() {
        guard isRunning else { return }
        isQuitting = true
        commands.quitting()
    }

    /// A state for a snapshot to draw.
    func preview(asking: Asking) { self.asking = asking }
}
#endif
