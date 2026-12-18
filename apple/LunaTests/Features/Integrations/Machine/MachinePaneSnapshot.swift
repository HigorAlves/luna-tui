import AppKit
import LunaDesign
import LunaCore
import LunaMachine
import SwiftUI
import Testing
@testable import Luna

/// Renders Settings → Luna machine to PNGs, for a person to look at beside
/// the study's GitHubSettings. Drawn through an `NSHostingView`, as the other
/// panes' are; everything is held in memory and nothing is asked or run.
/// Opt-in: `TEST_RUNNER_LUNA_SNAPSHOT_DIR=/some/dir xcodebuild … test -only-testing:LunaTests/MachinePaneSnapshot`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"] != nil), .tags(.snapshot))
struct MachinePaneSnapshot {
    private final class Runner: MachineCommandRunner {
        var heard: ((MachineRunEvent) -> Void)?
        func run(_ command: MachineCommand, in folder: URL, check: @escaping @MainActor () -> String?, heard: @escaping @MainActor (MachineRunEvent) -> Void) { self.heard = heard }
        func cancel() {}
        func quitting() {}
    }
    private let machine = FakeMachine()
    private let runner = Runner()
    private let temp = TestTemporaries()

    private func settings(_ address: String? = nil, sandboxed: Bool = false, token: String? = nil) -> MachineSettings {
        let defaults = temp.defaults()
        if let address { defaults.set(address, forKey: Preference.machineEndpoint.rawValue) }
        let keychain = KeychainStore(memory: [:])
        if let token, let endpoint = try? MachineEndpoint(address ?? "http://127.0.0.1:4318") { keychain.set(MachineTokens.item(endpoint), value: token) }
        let home = (try? temp.folder()) ?? URL(fileURLWithPath: "/nowhere")
        try? FileManager.default.createDirectory(at: MachineToken.path(home: home).deletingLastPathComponent(), withIntermediateDirectories: true)
        try? "snapshot".write(to: MachineToken.path(home: home), atomically: true, encoding: .utf8)
        return MachineSettings(defaults: defaults, keychain: keychain, transport: machine, sandboxed: sandboxed,
                               environment: [:], home: home, onEndpoint: {}, onToken: {})
    }

    private func lifecycle(_ update: Bool = false, chosen: Bool = true) throws -> MachineLifecycle {
        let folder = try temp.machineFolder(makefile: "up:\ndown:\n" + (update ? "update:\n" : ""))
        let l = MachineLifecycle(defaults: temp.defaults(), runner: runner, environment: [:],
                                 endpoint: { .success(.default) }, ask: { _ in .silent }, onEnded: { _, _ in }, giveUp: .seconds(60))
        if chosen { _ = l.choose(folder) }
        return l
    }

    private func link(_ status: MachineConnection.Status, _ reach: MachineClient.Reach = .answers, _ health: String? = nil) -> MachinePane.Link {
        let read = health.map { try! JSONDecoder().decode(MachineHealth.self, from: Data($0.utf8)) }
        return .init(status: { status }, reach: { reach }, health: { read }, reposDir: { read?.reposDir })
    }
    private var up: MachinePane.Link { link(.live, .answers, #"{"ok":true,"reposDir":"/Users/me/Developer"}"#) }
    private var gone: MachinePane.Link { link(.down("The Luna machine isn't running at 127.0.0.1:4318."), .silent) }

    private func draw(_ view: some View, _ name: String, width: CGFloat? = nil) throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"]!)
        for dark in [false, true] {
            let hosting = NSHostingView(rootView: view.frame(width: width, alignment: .leading).background(SettingsTheme.page).tint(SettingsTheme.accent).lunaEnvironment())
            hosting.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            hosting.frame = CGRect(origin: .zero, size: hosting.fittingSize)
            hosting.layoutSubtreeIfNeeded()
            let rep = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            try #require(rep.representation(using: .png, properties: [:])).write(to: dir.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
        }
    }

    private func write(_ settings: MachineSettings, _ lifecycle: MachineLifecycle, _ link: MachinePane.Link, _ name: String) throws {
        var pane = MachinePane(flash: { _ in }, settings: settings)
        pane.lifecycle = lifecycle
        pane.link = link
        try draw(VStack(alignment: .leading, spacing: 12) {
            Text("Luna machine").font(.system(size: 22, weight: .bold)).padding(.bottom, 8)
            pane
        }.padding(28), name, width: 540)
    }

    private func start(_ l: MachineLifecycle, _ lines: [String]) async {
        await l.press(.start)
        runner.heard?(.lines(lines))
        await eventually("shown") { l.output.count == lines.count }
    }
    private let building = (1...42).map { "#\($0) [machine \($0)/60] RUN pnpm install --frozen-lockfile" } + [" Container luna-postgres  Started"]

    @Test func connected() async throws {
        machine.answer("GET /health", 200, #"{"ok":true,"reposDir":"/Users/me/Developer"}"#)
        let s = settings()
        await s.test()
        try write(s, try lifecycle(), up, "idle")
        try write(settings(), try lifecycle(true), link(.live, .answers, #"{"ok":false,"version":"1.4.0","problems":["no GitHub token"]}"#), "connected-problems")
    }

    @Test func notConnected() async throws {
        machine.fail("GET /health", .cannotConnectToHost)
        let s = settings()
        await s.test()
        try write(s, try lifecycle(true), gone, "offline")
        try write(settings(), try lifecycle(), link(.down("The Harness refused Luna's token."), .answers), "refused-by-the-machine")
        try write(settings("http://machine.example.com"), try lifecycle(), link(.down(MachineEndpoint.Problem.needsHTTPS(host: "machine.example.com").message), .unknown), "unusable-address")
    }

    @Test func addressNotSaved() throws {
        let s = settings()
        s.draft = "http://machine.example.com:4318"
        try write(s, try lifecycle(chosen: false), up, "refused-address")
        let unsaved = settings("https://machine.example.com", token: "a-long-enough-token-9f3a")
        unsaved.draft = "https://other.example.com"
        try write(unsaved, try lifecycle(), link(.live), "unsaved-address")
    }

    @Test func token() async throws {
        let s = settings("https://machine.example.com")
        s.startPasting()
        try write(s, try lifecycle(), link(.down("Luna has no token for the machine at machine.example.com."), .unknown), "paste")
        // Each its own: a drawn pane puts the paste away as it goes.
        let testing = settings("https://machine.example.com")
        machine.hold("GET /health")
        testing.startPasting()
        testing.pasteText = "a-long-enough-token-9f3a"
        testing.keep()
        try write(testing, try lifecycle(), link(.connecting), "testing")
        machine.answer("GET /health", 401, #"{"error":"unauthorized","message":"no"}"#)
        machine.release("GET /health")
        let refused = settings("https://machine.example.com")
        refused.startPasting()
        refused.pasteText = "a-long-enough-token-9f3a"
        _ = await refused.keep()?.value
        try write(refused, try lifecycle(), link(.down("Luna has no token for the machine at machine.example.com."), .unknown), "token-refused")
        try write(settings("https://machine.example.com", token: "a-long-enough-token-9f3a"), try lifecycle(), link(.live), "remote")
    }

    @Test func commands() async throws {
        let running = try lifecycle(true)
        await start(running, building)
        try write(settings(), running, gone, "running")
        running.cancel()
        try write(settings(), running, gone, "cancelling")
        runner.heard?(.ended(code: 143))
        try write(settings(), running, gone, "cancelled")
        let failed = try lifecycle(true)
        await start(failed, building + ["Error response from daemon: Bind for 127.0.0.1:4318 failed: port is already allocated", "make: *** [up] Error 1"])
        runner.heard?(.ended(code: 2))
        try write(settings(), failed, gone, "output")
        let updated = try lifecycle(true)
        await updated.press(.update)
        updated.confirm()
        runner.heard?(.lines(["Already up to date.", " Container luna-machine  Healthy"]))
        runner.heard?(.ended(code: 0))
        try write(settings(), updated, up, "updated")
    }

    @Test func folderMoved() throws {
        let l = try lifecycle()
        try FileManager.default.removeItem(at: try #require(l.folder))
        l.look()
        try write(settings(), l, up, "folder-moved")
    }

    @Test func cutShort() async throws {
        let defaults = temp.defaults()
        defaults.set("make -f Makefile up", forKey: Preference.machineCommand.rawValue)
        let l = MachineLifecycle(defaults: defaults, runner: runner, environment: [:], endpoint: { .success(.default) }, ask: { _ in .silent }, onEnded: { _, _ in })
        _ = l.choose(try #require(try lifecycle().folder))
        try write(settings(), l, gone, "cut-short")
    }

    @Test func appStore() async throws {
        machine.answer("GET /health", 200, #"{"ok":true,"reposDir":"/Users/me/Developer"}"#)
        try write(settings(sandboxed: true), try lifecycle(), link(.off, .unknown), "app-store-no-token")
        let with = settings("https://machine.example.com", sandboxed: true, token: "a-long-enough-token-9f3a")
        await with.test()
        try write(with, try lifecycle(), link(.off, .unknown), "app-store")
    }

    @Test func sheets() throws {
        let states: [(String, MachineLifecycle.Asking)] = [
            ("stop", .init(command: .stop, state: .answered(.runs(["Review acme/api#212 · being reviewed", "Fix CI on acme/web#28 · CI is being watched"], unread: 0)))),
            ("stop-partly-read", .init(command: .stop, state: .answered(.runs(["Review acme/api#212 · being reviewed"], unread: 2)))),
            ("stop-asking", .init(command: .stop, state: .asking)),
            ("stop-couldnt-ask", .init(command: .stop, state: .answered(.answers("The Harness refused Luna's token.")))),
            ("stop-another-machine", .init(command: .stop, state: .notAsked(acts: "127.0.0.1:4318", set: "127.0.0.1:4317"))),
            ("update", .init(command: .update, state: .answered(.runs([], unread: 0)))),
            ("start-over", .init(command: .start, state: .answered(.runs(["Build LUNA-14 · being built"], unread: 0)))),
        ]
        for (name, asking) in states {
            let l = try lifecycle(true)
            l.preview(asking: asking)
            try draw(MachineAskSheet(lifecycle: l), "sheet-" + name)
        }
        try draw(GitSheetFrame(title: "Remove the token for machine.example.com?") {
            Text("Luna takes it out of the Keychain and can't reach that machine until you paste one again.")
                .foregroundStyle(GitInk.strong).fixedSize(horizontal: false, vertical: true)
            YesNoButtons(verb: "Remove", no: {}, yes: {})
        }, "sheet-remove")
    }
}
