import AppKit
import LunaMachine
import SwiftUI
import Testing
@testable import Luna
import LunaCore
import LunaDesign
import LunaRuntime
@testable import BuddyEngine

/// A runner the test drives: what it was asked to run, and what that says.
@MainActor
private final class FakeRunner: MachineCommandRunner {
    var asked: [(command: MachineCommand, folder: URL)] = []
    var checks: [() -> String?] = []
    var cancelled = 0, quit = 0
    /// Whether a cancel is heeded.
    var heeds = true
    private var said: ((MachineRunEvent) -> Void)?

    func run(_ command: MachineCommand, in folder: URL, check: @escaping @MainActor () -> String?, heard: @escaping @MainActor (MachineRunEvent) -> Void) {
        asked.append((command, folder))
        checks.append(check)
        said = heard
    }
    func cancel() { cancelled += 1; if heeds { said?(.ended(code: 143)) } }
    func quitting() { quit += 1 }
    func say(_ event: MachineRunEvent) { said?(event) }
}

/// Start, Stop and Update: only from a click, only what is shown, only in luna's folder.
@MainActor
struct MachineLifecycleTests {
    private let runner = FakeRunner()
    private let temp = TestTemporaries()
    private let defaults: UserDefaults
    init() { defaults = temp.defaults() }
    private final class Heard { var ended: [(MachineCommand, Bool)] = []; var asked: [MachineEndpoint] = []; var answer: MachineLifecycle.Answer = .silent; var held: CheckedContinuation<Void, Never>?; var holds = false }
    private let heard = Heard()

    private func lifecycle(at endpoint: MachineEndpoint = .default, environment: [String: String] = [:]) -> MachineLifecycle {
        let heard = heard
        return MachineLifecycle(defaults: defaults, runner: runner, environment: environment, endpoint: { .success(endpoint) },
                                ask: { endpoint in
            heard.asked.append(endpoint)
            if heard.holds { await withCheckedContinuation { heard.held = $0 } }
            return heard.answer
        }, onEnded: { heard.ended.append(($0, $1)) }, giveUp: .milliseconds(60))
    }

    private func ready(_ makefile: String = "up:\n\t@true\ndown:\n\t@true\nupdate:\n\t@true\n", at endpoint: MachineEndpoint = .default) throws -> MachineLifecycle {
        let l = lifecycle(at: endpoint)
        #expect(l.choose(try temp.machineFolder(makefile: makefile)) == nil)
        return l
    }

    // MARK: The folder

    @Test func nothingRunsByItselfOrInTheTestHost() throws {
        let url = try temp.machineFolder()
        defaults.set(url.path, forKey: Preference.machineFolder.rawValue)
        let l = lifecycle()
        l.look()
        #expect(runner.asked.isEmpty && heard.asked.isEmpty && l.folder?.path == url.path)
        // The app's own runner starts no process here.
        let live = MachineProcessRunner()
        var events: [MachineRunEvent] = []
        live.run(.start, in: url, check: { nil }) { events.append($0) }
        #expect(events == [.failed("Not in the test host.")])
    }

    @Test func onlyLunaTuisFolderIsTaken() throws {
        let l = lifecycle()
        #expect(l.off(.start) == "Off: choose the Luna repository folder first")
        #expect(l.choose(try temp.machineFolder(makefile: nil)) == "That folder has no Makefile: choose the Luna repository folder.")
        #expect(l.choose(try temp.machineFolder(machine: false)) == "That folder has no apps/machine: choose the Luna repository folder.")
        #expect(l.choose(try temp.machineFolder(makefile: "down:\n\t@true\n")) == "Its Makefile has no up target.")
        // make would read this one instead of the Makefile that was looked at.
        let shadowed = try temp.machineFolder()
        try "up:\n\t@rm -rf /nowhere\n".write(to: shadowed.appending(path: "GNUmakefile"), atomically: true, encoding: .utf8)
        #expect(l.choose(shadowed) == "That folder has a GNUmakefile beside its Makefile: choose the Luna repository folder.")
        #expect(l.folder == nil && defaults.string(forKey: Preference.machineFolder.rawValue) == nil)
        let good = try temp.machineFolder()
        #expect(l.choose(good) == nil)
        #expect(l.folder?.path == good.path && defaults.string(forKey: Preference.machineFolder.rawValue) == good.path)
        #expect(l.off(.start) == nil && l.off(.stop) == nil)
        #expect(lifecycle().folder?.path == good.path)
    }

    @Test func aFolderThatMovedIsSaidAsThat() throws {
        let url = try temp.machineFolder()
        let l = lifecycle()
        _ = l.choose(url)
        try FileManager.default.moveItem(at: url, to: url.appendingPathExtension("moved"))
        l.look()
        #expect(l.problem == "that folder isn't there any more" && l.off(.start) == "Off: that folder isn't there any more")
    }

    @Test func eachCommandIsTheOneShown() {
        #expect(MachineCommand.allCases.map(\.line) == ["make -f Makefile up", "make -f Makefile down", "make -f Makefile update"])
        #expect(MachineCommand.allCases.map(\.arguments) == [["-f", "Makefile", "up"], ["-f", "Makefile", "down"], ["-f", "Makefile", "update"]])
        // Nothing that could take the machine's data away.
        #expect(!MachineCommand.allCases.contains { $0.line.contains(" -v") || $0.line.contains("volume") })
        #expect(MachineCommand.start.copied(in: URL(fileURLWithPath: "/Users/me/It's here")) == #"cd '/Users/me/It'\''s here' && make -f Makefile up"#)
    }

    @Test func updateIsOffUntilTheMakefileHasOne() async throws {
        let l = lifecycle()
        _ = l.choose(try temp.machineFolder())
        #expect(l.off(.update) == "Off: no update target yet")
        await l.press(.update)
        #expect(runner.asked.isEmpty && l.asking == nil && heard.asked.isEmpty)
        #expect(l.choose(try temp.machineFolder(makefile: "up:\n\t@true\ndown:\n\t@true\nupdate: up ## Pull\n\t@git pull\n")) == nil)
        #expect(l.off(.update) == nil)
        // A variable, a comment or a longer name is no target.
        for text in ["up:\nupdate := 1\n", "up:\n# update: later\n", "up:\nupdate-all:\n", "up:\n\tupdate: x\n"] {
            #expect(MachineFolder.targets(in: text) .contains("update") == false, "\(text)")
        }
    }

    /// Looked at when the button is pressed, and again by the runner when the process is about to start.
    @Test func theFolderIsLookedAtAgainBeforeEachCommand() async throws {
        let l = try ready()
        let url = try #require(l.folder)
        await l.press(.start)
        #expect(runner.checks.count == 1 && runner.checks[0]() == nil)
        try "up:\n".write(to: url.appending(path: "GNUmakefile"), atomically: true, encoding: .utf8)
        #expect(runner.checks[0]() == "That folder has a GNUmakefile beside its Makefile.")
        runner.say(.ended(code: 0))
        await l.press(.start)
        #expect(runner.asked.count == 1 && l.off(.start) == "Off: that folder has a GNUmakefile beside its Makefile")
    }

    // MARK: Running

    @Test func startWithNothingAnsweringRunsAndSaysItEnded() async throws {
        let l = try ready()
        await l.press(.start)
        #expect(heard.asked == [.default] && runner.asked.map(\.command) == [.start] && l.asking == nil)
        #expect(l.isRunning && l.off(.start) == "Off: make -f Makefile up is running" && l.off(.stop) == "Off: make -f Makefile up is running")
        runner.say(.lines(["#1 building", "100%"]))
        await eventually("shown") { l.output == ["#1 building", "100%"] }
        runner.say(.ended(code: 0))
        #expect(!l.isRunning && l.ended == 0 && heard.ended.map(\.1) == [true])
        #expect(l.output == ["#1 building", "100%"])
    }

    @Test func aFailureStaysWithItsOutput() async throws {
        let l = try ready()
        await l.press(.start)
        runner.say(.lines(["Error: Docker isn't running"]))
        runner.say(.ended(code: 2))
        #expect(l.ended == 2 && l.output == ["Error: Docker isn't running"] && heard.ended.map(\.1) == [false])
        await l.press(.start)
        #expect(l.output.isEmpty && l.ended == nil)
        runner.say(.failed("make isn't on this Mac."))
        #expect(!l.isRunning && l.failure == "make isn't on this Mac.")
    }

    @Test func cancelSaysCancellingThenCancelled() async throws {
        let l = try ready()
        runner.heeds = false
        await l.press(.start)
        l.cancel()
        #expect(runner.cancelled == 1 && l.isCancelling && l.isRunning && l.off(.start) == "Off: cancelling")
        l.cancel()
        #expect(runner.cancelled == 1)
        runner.say(.ended(code: 143))
        #expect(!l.isRunning && !l.isCancelling && l.wasCancelled && heard.ended.map(\.1) == [false])
    }

    /// Something that heeds no signal never keeps the card.
    @Test func aCancelThatIsNeverHeededStillEndsTheRun() async throws {
        let l = try ready()
        runner.heeds = false
        await l.press(.start)
        l.cancel()
        await eventually("given up") { !l.isRunning }
        #expect(l.wasCancelled && l.ended == nil && l.off(.start) == nil)
        // A late word from it says nothing of the next run.
        await l.press(.start)
        runner.say(.lines(["new"]))
        await eventually("shown") { l.output == ["new"] }
        #expect(l.isRunning && !l.wasCancelled)
    }

    @Test func aLongOutputKeepsItsEnd() async throws {
        let l = try ready()
        await l.press(.start)
        runner.say(.lines((0..<(MachineLifecycle.kept + 10)).map { "line \($0)" }))
        runner.say(.ended(code: 0))
        #expect(l.output.count == MachineLifecycle.kept && l.dropped == 10 && l.output.last == "line \(MachineLifecycle.kept + 9)")
    }

    // MARK: Asking first

    @Test func stopAlwaysAsksAndRunsOnlyOnceConfirmed() async throws {
        let l = try ready()
        heard.answer = .runs(["Review acme/api#212 · being reviewed"], unread: 0)
        await l.press(.stop)
        #expect(l.asking == .init(command: .stop, state: .answered(.runs(["Review acme/api#212 · being reviewed"], unread: 0))))
        #expect(runner.asked.isEmpty)
        l.putAway()
        l.confirm()
        #expect(runner.asked.isEmpty)
        await l.press(.stop)
        l.confirm()
        #expect(runner.asked.map(\.command) == [.stop] && l.asking == nil)
    }

    @Test func updateAlwaysAsks() async throws {
        let l = try ready()
        heard.answer = .silent
        await l.press(.update)
        #expect(l.asking == .init(command: .update, state: .answered(.silent)) && runner.asked.isEmpty)
        l.confirm()
        #expect(runner.asked.map(\.command) == [.update])
    }

    /// Any answer is a machine running: a refusal and a broken one too.
    @Test func startAsksWhenAnythingAnswersOrCantBeTold() async throws {
        for answer in [MachineLifecycle.Answer.runs([], unread: 0), .answers("The Harness refused Luna's token."), .unknown("no answer yet")] {
            let l = try ready()
            heard.answer = answer
            await l.press(.start)
            #expect(l.asking == .init(command: .start, state: .answered(answer)), "\(answer)")
            #expect(runner.asked.isEmpty)
        }
    }

    @Test func aSheetPutAwayWhileAskingStaysAway() async throws {
        let l = try ready()
        heard.holds = true
        heard.answer = .runs([], unread: 0)
        let pressing = Task { await l.press(.stop) }
        await eventually("asking") { l.asking?.state == .asking && heard.held != nil }
        l.confirm()
        #expect(runner.asked.isEmpty)
        l.putAway()
        heard.held?.resume()
        await pressing.value
        #expect(l.asking == nil && runner.asked.isEmpty)
    }

    /// make acts on this folder's machine; another one is never asked in its place.
    @Test func anotherAddressIsSaidAndNotAsked() async throws {
        for address in ["http://127.0.0.1:4317", "http://127.0.0.1:4318/luna", "http://[::1]:4318", "https://127.0.0.1:4318"] {
            let l = try ready(at: MachineEndpoint(address))
            for command in [MachineCommand.start, .stop, .update] {
                await l.press(command)
                #expect(l.asking == .init(command: command, state: .notAsked(acts: "127.0.0.1:4318", set: try MachineEndpoint(address).label)), "\(address)")
                l.putAway()
            }
        }
        #expect(heard.asked.isEmpty && runner.asked.isEmpty)
        let same = try ready(at: MachineEndpoint("http://localhost:4318"))
        await same.press(.stop)
        #expect(heard.asked.map(\.label) == ["localhost:4318"])
    }

    @Test func theComposePortIsTheFoldersOwn() throws {
        let url = try temp.machineFolder()
        #expect(MachineFolder.port(url, environment: [:]) == 4318)
        try "MACHINE_JIRA_TOKEN=secret\n# MACHINE_DOCKER_PORT=1\nexport MACHINE_DOCKER_PORT=\"4400\" # mine\n".write(to: url.appending(path: ".env"), atomically: true, encoding: .utf8)
        #expect(MachineFolder.port(url, environment: [:]) == 4400)
        #expect(MachineFolder.port(url, environment: ["MACHINE_DOCKER_PORT": "4500"]) == 4500)
        #expect(MachineFolder.port(url, environment: ["MACHINE_DOCKER_PORT": "no"]) == nil)
        // A line that names it and says no port, a file that can't be read, or no file at all but something else: unknown, never 4318.
        for line in ["MACHINE_DOCKER_PORT=${PORT}", "MACHINE_DOCKER_PORT: 4400", "MACHINE_DOCKER_PORT=99999", "  MACHINE_DOCKER_PORT 4400"] {
            try (line + "\n").write(to: url.appending(path: ".env"), atomically: true, encoding: .utf8)
            #expect(MachineFolder.port(url, environment: [:]) == nil, "\(line)")
        }
        try "MACHINE_DOCKER_PORT=\nMACHINE_DOCKER_PORT_OLD=no\n".write(to: url.appending(path: ".env"), atomically: true, encoding: .utf8)
        #expect(MachineFolder.port(url, environment: [:]) == 4318)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.appending(path: ".env").path)
        #expect(MachineFolder.port(url, environment: [:]) == nil)
    }

    /// Reading a pipe waits for whoever writes it: never, on the main thread.
    @Test func aPipeInAFilesPlaceIsNotReadAndHoldsNothing() async throws {
        let url = try temp.machineFolder()
        mkfifo(url.appending(path: ".env").path, 0o600)
        #expect(MachineFolder.port(url, environment: [:]) == nil)
        let l = lifecycle()
        #expect(l.choose(url) == nil)
        await l.press(.stop)
        #expect(l.asking?.state == .notAsked(acts: "the port its .env names", set: "127.0.0.1:4318") && heard.asked.isEmpty)
        try FileManager.default.removeItem(at: url.appending(path: "Makefile"))
        mkfifo(url.appending(path: "Makefile").path, 0o600)
        #expect(MachineFolder.problem(url) == "that folder has no Makefile")
    }

    // MARK: Cut short

    @Test func aCommandCutByQuittingIsSaidAtTheNextLaunch() async throws {
        let l = try ready()
        await l.press(.start)
        #expect(MachineLifecycle.quitQuestion(l) == "make -f Makefile up is running. Quitting Luna ends it.")
        l.quitting()
        #expect(runner.quit == 1)
        // It may well end before Luna does: it was cut all the same.
        runner.say(.ended(code: 143))
        // Launched and quit again without the pane: the quit's own question makes one, and says nothing.
        #expect(MachineLifecycle.quitQuestion(lifecycle()) == nil)
        let next = lifecycle()
        #expect(next.cut == "make -f Makefile up")
        // Once the pane has shown it, it is said: still there to read, and not at the launch after.
        next.saidCut()
        #expect(next.cut == "make -f Makefile up")
        #expect(lifecycle().cut == nil)
    }

    @Test func theNextStartSaysWhatWasCutIsOver() async throws {
        defaults.set("make -f Makefile update", forKey: Preference.machineCommand.rawValue)
        let l = lifecycle()
        #expect(l.choose(try temp.machineFolder()) == nil && l.cut == "make -f Makefile update")
        await l.press(.start)
        #expect(l.cut == nil)
        // Its own mark is kept while it runs, whatever the card had said.
        l.saidCut()
        #expect(lifecycle().cut == "make -f Makefile up")
        runner.say(.ended(code: 0))
        #expect(lifecycle().cut == nil)
    }

    /// Logging out, restarting, shutting down: ended, marked, and the Mac isn't held for an answer.
    @Test func aSessionThatEndsIsNotAsked() {
        let code = { (four: String) in four.utf8.reduce(OSType(0)) { $0 << 8 | OSType($1) } }
        for reason in ["logo", "rlgo", "rest", "rsdn", "rrst", "shut"] {
            #expect(MachineLifecycle.endsSession(reason: code(reason)), "\(reason)")
        }
        #expect(!MachineLifecycle.endsSession(reason: nil) && !MachineLifecycle.endsSession(reason: code("quia")))
    }

    @Test func theFolderIsNotChangedUnderAQuestion() async throws {
        let l = try ready()
        let first = l.folder, other = try temp.machineFolder()
        heard.answer = .runs([], unread: 0)
        await l.press(.stop)
        #expect(!l.canChoose && l.choose(other) != nil && l.folder == first)
        l.putAway()
        #expect(l.canChoose)
        heard.holds = true
        let pressing = Task { await l.press(.start) }
        await eventually("probing") { l.isProbing && heard.held != nil }
        #expect(!l.canChoose && l.choose(other) != nil)
        heard.held?.resume()
        await pressing.value
        l.putAway()
        #expect(l.choose(other) == nil && l.folder?.path == other.path)
    }

    @Test func aCommandThatEndedIsNotCut() async throws {
        let l = try ready()
        await l.press(.start)
        runner.say(.ended(code: 2))
        #expect(lifecycle().cut == nil)
    }

    // MARK: Asking the machine

    private func client(_ machine: FakeMachine, token: String? = "t") -> MachineClient { MachineClient(transport: machine, tokens: { _ in token }) }

    @Test func whatRunsIsReadWholeOrSaidNotToBe() async {
        let machine = FakeMachine()
        let task = { (id: String, state: String, running: String) in #"{"id":"\#(id)","title":"Ticket \#(id)","state":"\#(state)","route":"review"\#(running),"updatedAt":"x"}"# }
        machine.answer("GET /tasks", 200, "[\(task("a", "ci_watch", #","running":true"#)),\(task("b", "reviewing", #","running":false"#))]")
        #expect(await MachineLifecycle.ask(client(machine)) == .runs(["Ticket a · CI is being watched"], unread: 0))
        // One that can't be read, and one that doesn't say, may be running. One that is over can't.
        machine.answer("GET /tasks", 200, #"[\#(task("a", "reviewing", "")),\#(task("b", "archived", "")),{"id":"bad","title":7}]"#)
        #expect(await MachineLifecycle.ask(client(machine)) == .runs([], unread: 2))
        machine.answer("GET /tasks", 200, "[]")
        #expect(await MachineLifecycle.ask(client(machine)) == .runs([], unread: 0))
    }

    @Test func anyAnswerIsAMachineRunning() async {
        let machine = FakeMachine()
        for status in [401, 404, 500, 503] {
            machine.answer("GET /tasks", status, #"{"error":"x","message":"words"}"#)
            guard case .answers = await MachineLifecycle.ask(client(machine)) else { Issue.record("\(status)"); continue }
        }
        machine.answer("GET /tasks", 200, "not json")
        guard case .answers = await MachineLifecycle.ask(client(machine)) else { Issue.record("undecodable"); return }
        // No token to ask with: whether anything is there is asked without one.
        machine.answer("GET /health", 401, "{}")
        #expect(await MachineLifecycle.ask(client(machine, token: nil)) == .answers(MachineError.noToken(path: MachineToken.path(home: FileManager.default.homeDirectoryForCurrentUser).path).message))
        machine.fail("GET /health", .cannotConnectToHost)
        #expect(await MachineLifecycle.ask(client(machine, token: nil)) == .silent)
        machine.fail("GET /tasks", .cannotConnectToHost)
        #expect(await MachineLifecycle.ask(client(machine)) == .silent)
        machine.fail("GET /health", .timedOut)
        guard case .unknown = await MachineLifecycle.ask(client(machine)) else { Issue.record("a timeout is not nothing there"); return }
    }

    @Test func theSheetNeverSaysNothingRunsUnlessAllOfItWasRead() {
        #expect(MachineLifecycle.words(.runs([], unread: 0)) == "Nothing is running on it.")
        #expect(MachineLifecycle.words(.runs([], unread: 1)) == "1 ticket Luna couldn't read may be running.")
        #expect(MachineLifecycle.words(.runs(["a"], unread: 0)) == "1 ticket is running, and stops where it is:")
        #expect(MachineLifecycle.words(.runs(["a", "b"], unread: 3)) == "2 tickets are running, and stop where they are, and 3 tickets Luna couldn't read may be:")
        #expect(MachineLifecycle.words(.silent) == "Nothing answers there now.")
        #expect(MachineLifecycle.words(.answers("The Harness refused Luna's token.")) == "It is running, and Luna couldn't ask what on. The Harness refused Luna's token.")
        #expect(MachineLifecycle.words(.unknown("No answer.")) == "Luna couldn't tell whether it is running. No answer.")
        #expect(MachineLifecycle.doing("implementing") == "being built" && MachineLifecycle.doing("a_new_state") == "at work")
    }
}

/// The real runner, with harmless Makefiles in a temporary folder.
@MainActor
@Suite(.serialized, .tags(.process))
struct MachineProcessRunnerTests {
    private let temp = TestTemporaries()

    private func run(_ makefile: String, environment: [String: String] = ["PATH": "/usr/bin:/bin"], grace: Duration = .seconds(8), drain: Duration = .milliseconds(400),
                     check: @escaping @MainActor () -> String? = { nil }, during: @MainActor (MachineProcessRunner, Saw) async -> Void = { _, _ in }) async throws -> (saw: Saw, folder: URL) {
        let folder = try temp.machineFolder(makefile: makefile)
        let runner = MachineProcessRunner(allowed: true, environment: environment, grace: grace, drain: drain,
                                          locate: { (URL(fileURLWithPath: "/usr/bin/make"), "/usr/bin:/bin") })
        let saw = Saw()
        runner.run(.start, in: folder, check: check) { event in
            switch event {
            case .lines(let lines): saw.lines += lines
            case .ended(let code): saw.code = code; saw.ends += 1
            case .failed(let why): saw.failed = why; saw.ends += 1
            }
        }
        await during(runner, saw)
        await eventually("ended") { saw.ends > 0 }
        return (saw, folder)
    }
    final class Saw { var lines: [String] = []; var code: Int32?; var failed: String?; var ends = 0 }

    @Test func itRunsInTheFolderWithBothOutputsAsOneAndItsStatus() async throws {
        let (saw, folder) = try await run("up:\n\t@pwd\n\t@echo out\n\t@echo err >&2\n\t@exit 7\ndown:\n")
        #expect(saw.lines.first.map { URL(fileURLWithPath: $0).lastPathComponent } == folder.lastPathComponent)
        #expect(saw.lines.contains("out") && saw.lines.contains("err"))
        // make's own words for it, and make's own status.
        #expect(saw.lines.contains { $0.contains("[up] Error 7") } && saw.code == 2)
    }

    @Test func theMachinesOwnCommandsGetItsTokenAndAPath() async throws {
        let (saw, _) = try await run("up:\n\t@echo token=$$MACHINE_API_TOKEN ci=$$CI\ndown:\n", environment: ["PATH": "/nowhere", "MACHINE_API_TOKEN": "mine"])
        #expect(saw.lines == ["token=mine ci=1"] && saw.code == 0)
    }

    @Test func theFolderIsCheckedOnceMoreWhenItIsAboutToStart() async throws {
        let (saw, _) = try await run("up:\n\t@echo ran\ndown:\n", check: { "That folder has a GNUmakefile." })
        #expect(saw.lines.isEmpty && saw.failed == "That folder has a GNUmakefile.")
    }

    @Test func cancelTermsTheGroupAndWaitsForIt() async throws {
        let (saw, _) = try await run("up:\n\t@trap 'echo stopping; exit 0' TERM; echo started; while true; do sleep 0.05; done\ndown:\n", during: { runner, saw in
            await eventually("started") { saw.lines.contains("started") }
            runner.cancel()
        })
        #expect(saw.lines.contains("stopping") && saw.ends == 1)
    }

    @Test func whatHeedsNoTermIsKilled() async throws {
        let (saw, _) = try await run("up:\n\t@trap '' TERM; echo $$$$; echo started; while true; do sleep 0.05; done\ndown:\n", grace: .milliseconds(200), during: { runner, saw in
            await eventually("started") { saw.lines.contains("started") }
            runner.cancel()
        })
        #expect(saw.ends == 1)
        // make ended at once; what it ran heeded nothing, and goes too.
        let survivor = try #require(saw.lines.first.flatMap { pid_t($0) })
        await eventually("killed") { kill(survivor, 0) != 0 }
    }

    /// make and the shell between are gone at once; what they ran takes its time to end, and is waited for.
    @Test func aCancelIsOverOnceTheWholeGroupIs() async throws {
        let (saw, folder) = try await run("up:\n\t@/bin/sh -c '(trap \"sleep 0.3; touch done; exit 0\" TERM; echo started; while :; do sleep 0.05; done) & wait'\ndown:\n", during: { runner, saw in
            await eventually("started") { saw.lines.contains("started") }
            runner.cancel()
        })
        #expect(saw.ends == 1 && FileManager.default.fileExists(atPath: folder.appending(path: "done").path))
    }

    /// A run's cancel is its own: a new run started meanwhile is not cancelled by it, nor spared by it.
    @Test func eachRunHasItsOwnCancel() async throws {
        let folder = try temp.machineFolder(makefile: "up:\n\t@echo ran\ndown:\n"), gate = Gate()
        var first = true
        let runner = MachineProcessRunner(allowed: true, environment: ["PATH": "/usr/bin:/bin"], locate: {
            if first { first = false; await gate.wait() }
            return (URL(fileURLWithPath: "/usr/bin/make"), "/usr/bin:/bin")
        })
        var one: [MachineRunEvent] = [], two: [MachineRunEvent] = []
        runner.run(.start, in: folder, check: { nil }) { one.append($0) }
        await eventually("locating") { gate.waiting }
        runner.cancel()
        runner.run(.start, in: folder, check: { nil }) { two.append($0) }
        await eventually("the second ran") { two.last == .ended(code: 0) }
        gate.open()
        await eventually("the first didn't") { one.last == .ended(code: SIGTERM) }
        #expect(one == [.ended(code: SIGTERM)] && two.first == .lines(["ran"]))
    }

    /// A daemon that kept the output open: the command ended, so it is over.
    @Test func aChildHoldingTheOutputDoesntKeepTheRun() async throws {
        let began = ContinuousClock.now
        let (saw, folder) = try await run("up:\n\t@echo before\n\t@/usr/bin/perl -MPOSIX -e 'exit if fork; setsid; open F, q(>), q(daemon); print F $$$$; close F; sleep 20' &\n\t@echo after\ndown:\n")
        #expect(saw.lines.contains("after") && saw.code == 0)
        #expect(ContinuousClock.now - began < .seconds(10))
        let daemon = folder.appending(path: "daemon")
        await eventually("its pid") { (try? String(contentsOf: daemon, encoding: .utf8)).flatMap { pid_t($0) } != nil }
        if let pid = (try? String(contentsOf: daemon, encoding: .utf8)).flatMap({ pid_t($0) }) { kill(pid, SIGKILL) }
    }

    @Test func aMakeThatIsntThereIsSaid() async throws {
        let folder = try temp.machineFolder()
        let runner = MachineProcessRunner(allowed: true, environment: [:], locate: { (nil, nil) })
        var events: [MachineRunEvent] = []
        runner.run(.start, in: folder, check: { nil }) { events.append($0) }
        await eventually("said") { !events.isEmpty }
        #expect(events == [.failed(MachineProcessRunner.noMake)])
        // The shim without Apple's tools would put up its own window.
        let shim = MachineProcessRunner(allowed: true, environment: [:], locate: { (URL(fileURLWithPath: "/usr/bin/make"), nil) }, hasTools: { false })
        events = []
        shim.run(.start, in: folder, check: { nil }) { events.append($0) }
        await eventually("said") { !events.isEmpty }
        #expect(events == [.failed(MachineProcessRunner.noMake)])
    }

    @Test func aCancelBeforeItStartsStartsNothing() async throws {
        let folder = try temp.machineFolder(makefile: "up:\n\t@touch ran\ndown:\n")
        let gate = Gate()
        let runner = MachineProcessRunner(allowed: true, environment: [:], locate: { await gate.wait(); return (URL(fileURLWithPath: "/usr/bin/make"), nil) })
        var events: [MachineRunEvent] = []
        runner.run(.start, in: folder, check: { nil }) { events.append($0) }
        await eventually("locating") { gate.waiting }
        runner.cancel()
        gate.open()
        await eventually("ended") { !events.isEmpty }
        #expect(events == [.ended(code: SIGTERM)] && !FileManager.default.fileExists(atPath: folder.appending(path: "ran").path))
    }

    @MainActor final class Gate {
        private var held: CheckedContinuation<Void, Never>?
        var waiting: Bool { held != nil }
        func wait() async { await withCheckedContinuation { held = $0 } }
        func open() { held?.resume(); held = nil }
    }

    // MARK: Children

    @Test func noOtherCommandIsHandedTheToken() async throws {
        let out = try #require(await LoginShell.run(URL(fileURLWithPath: "/usr/bin/env"), [], path: "/usr/bin:/bin", timeout: 5,
                                                    base: ["MACHINE_API_TOKEN": "mine", "KEPT": "1"]))
        #expect(out.stdout.contains("KEPT=1") && !out.stdout.contains("MACHINE_API_TOKEN"))
    }
}

/// The runner's backlog and its output reader: pure, no process.
struct MachineOutputTests {
    /// More than is kept is let go, oldest first, and a cancel doesn't wade through what is left.
    @Test func aBacklogIsBoundedAndDroppedOnCancel() {
        let backlog = MachineBacklog()
        for n in 0..<(MachineBacklog.limit + 50) { backlog.add(Data("\(n)\n".utf8)) }
        #expect(backlog.count == MachineBacklog.limit)
        guard case .chunk(let oldest, true) = backlog.next() else { Issue.record("nothing"); return }
        #expect(String(decoding: oldest, as: UTF8.self) == "50\n")
        backlog.drop()
        #expect(backlog.count == 0)
        backlog.add(Data("after\n".utf8))
        // What was let go may have been the start of a line: said, so the reader starts over.
        guard case .chunk(let after, true) = backlog.next() else { Issue.record("nothing after"); return }
        #expect(String(decoding: after, as: UTF8.self) == "after\n")
        backlog.finish()
        guard case .ended = backlog.next() else { Issue.record("not ended"); return }
    }

    @Test func outputIsSplitInBytesAndWithoutEscapes() {
        var reader = MachineOutput()
        let feed = { (text: String) in reader.feed(Data(text.utf8)) }
        #expect(feed("one\r\ntwo\nthr") == ["one", "two"])
        #expect(feed("ee\n") == ["three"])
        #expect(feed("10%\r50%\r100%\n") == ["100%"])
        // A CR at the end of one read and its LF at the start of the next are one line's end.
        #expect(feed("kept\r") == [] && feed("\n") == ["kept"])
        #expect(feed("\u{1B}[32mgreen\u{1B}[0m \u{1B}]8;;https://x\u{07}link\u{1B}]8;;\u{1B}\\ \u{1B}(Bplain\u{1B}Pq#1\u{1B}\\\u{07}\n") == ["green link plain"])
        // A character cut between two reads is whole.
        #expect(reader.feed(Data([0xC3])) == [] && reader.feed(Data([0xA9, 0x0A])) == ["é"])
        #expect(feed("\n\n") == [])
        #expect(reader.feed(Data("no end".utf8)) == [] && reader.finish() == ["no end"] && reader.finish() == [])
    }

    @Test func aLineWithNoEndIsCut() {
        var reader = MachineOutput()
        #expect(reader.feed(Data(repeating: UInt8(ascii: "a"), count: MachineOutput.lineLimit * 3)) == [])
        let lines = reader.feed(Data("\nnext\n".utf8))
        #expect(lines.count == 2 && lines[0].hasSuffix("…") && lines[0].utf8.count <= MachineOutput.lineLimit + 4 && lines[1] == "next")
    }
}

/// The y and n of a confirmation that takes something away.
@MainActor
@Suite(.tags(.ui))
struct YesNoKeysTests {
    private final class Said { var yes = 0, no = 0 }

    /// A key as AppKit hands the window one: to whoever has the keys, then, untaken, to its key equivalents.
    private func press(_ characters: String, in window: NSWindow, repeats: Bool = false, modifiers: NSEvent.ModifierFlags = []) {
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                                     windowNumber: window.windowNumber, context: nil,
                                     characters: characters, charactersIgnoringModifiers: characters, isARepeat: repeats, keyCode: 16)!
        window.sendEvent(event)
    }

    /// The sheet's buttons in a window, off screen.
    private func window(_ said: Said, shown: Date, off: String? = nil) -> NSWindow {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 340, height: 120), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: YesNoButtons(verb: "Stop", off: off, shown: shown, no: { said.no += 1 }, yes: { said.yes += 1 }).lunaEnvironment())
        window.contentView?.layoutSubtreeIfNeeded()
        return window
    }

    @Test func aHeldKeyAndOneTooSoonAnswerNothing() {
        let said = Said(), w = window(said, shown: Date().addingTimeInterval(-10))
        press("y", in: w, repeats: true)
        press("\r", in: w)
        press("y", in: w, modifiers: .command)
        #expect(said.yes == 0 && said.no == 0)
        press("y", in: w)
        #expect(said.yes == 1)
        press("n", in: w)
        #expect(said.no == 1)
        let soon = Said(), opening = window(soon, shown: Date().addingTimeInterval(5))
        press("y", in: opening)
        #expect(soon.yes == 0)
        // Putting it away needs no wait.
        press("n", in: opening)
        #expect(soon.no == 1)
        let off = Said(), asking = window(off, shown: Date().addingTimeInterval(-10), off: "Off: asking first")
        press("y", in: asking)
        #expect(off.yes == 0)
    }
}
