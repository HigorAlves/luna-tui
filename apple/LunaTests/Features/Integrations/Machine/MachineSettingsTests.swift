import Foundation
import LunaCore
import LunaMachine
import Testing
@testable import Luna
import LunaDesign
import LunaRuntime
@testable import BuddyEngine

/// Settings → Luna machine: what it keeps, what it asks and what it never does.
@MainActor
struct MachineSettingsTests {
    private let machine = FakeMachine()
    private let keychain = KeychainStore(memory: [:])
    private let temp = TestTemporaries()
    private let defaults: UserDefaults
    init() { defaults = temp.defaults() }

    private final class Heard { var changes = 0; var tokens = 0 }
    private let heard = Heard()

    private func settings(sandboxed: Bool = false, environment: [String: String] = [:], home: URL = URL(fileURLWithPath: "/nowhere")) -> MachineSettings {
        let heard = heard
        return MachineSettings(defaults: defaults, keychain: keychain, transport: machine, sandboxed: sandboxed,
                               environment: environment, home: home, onEndpoint: { heard.changes += 1 }, onToken: { heard.tokens += 1 })
    }

    /// As the pane does: open the field, type, Test and keep.
    private func keep(_ s: MachineSettings, _ text: String) async -> Bool {
        s.startPasting()
        s.pasteText = text
        return await s.keep()?.value ?? false
    }

    private func kept() -> String? { defaults.string(forKey: Preference.machineEndpoint.rawValue) }

    // MARK: The address

    @Test func onlyAnAddressThatCanBeUsedIsKept() {
        let s = settings()
        #expect(s.draft == "http://127.0.0.1:4318" && !s.canSave && s.problem == nil)
        s.draft = "http://machine.example.com"
        #expect(s.problem == .needsHTTPS(host: "machine.example.com") && !s.canSave)
        s.save()
        #expect(kept() == nil && heard.changes == 0)
        s.draft = " https://Machine.example.com/ "
        #expect(s.problem == nil && s.canSave)
        s.save()
        #expect(kept() == "https://machine.example.com" && heard.changes == 1)
        #expect(s.draft == "https://machine.example.com" && !s.canSave)
        // The default again is no preference at all.
        s.useThisMac()
        #expect(kept() == nil && heard.changes == 2 && s.endpoint == .success(.default))
    }

    @Test func anAddressKeptThatCantBeUsedIsShownAndSaid() {
        defaults.set("http://machine.example.com", forKey: Preference.machineEndpoint.rawValue)
        let s = settings()
        #expect(s.draft == "http://machine.example.com" && s.problem == .needsHTTPS(host: "machine.example.com"))
        #expect(s.token == .unknown && s.off == "Off: the address can't be used" && !s.takesPasted && !s.isLocal)
    }

    // MARK: The token

    @Test func onThisMacTheTokenIsTheMachinesOwn() throws {
        let home = try temp.folder()
        #expect(settings(home: home).token == .missing(path: MachineToken.path(home: home).path))
        #expect(settings(environment: ["MACHINE_API_TOKEN": "t"], home: home).token == .environment)
        try FileManager.default.createDirectory(at: MachineToken.path(home: home).deletingLastPathComponent(), withIntermediateDirectories: true)
        try "secret".write(to: MachineToken.path(home: home), atomically: true, encoding: .utf8)
        let s = settings(home: home)
        #expect(s.token == .file(path: MachineToken.path(home: home).path) && !s.takesPasted)
    }

    @Test func aPastedTokenIsKeptOnlyOnceTheMachineTookIt() async {
        let s = settings()
        s.draft = "https://machine.example.com:8443"
        s.save()
        #expect(s.token == .none(host: "machine.example.com:8443") && s.takesPasted)
        machine.answer("GET /health", 401, #"{"error":"unauthorized","message":"no"}"#)
        #expect(await keep(s, "wrong-token-1") == false)
        #expect(s.check == .failed("The Harness refused that token."))
        #expect(keychain.get("machine-token:https://machine.example.com:8443") == nil)
        machine.answer("GET /health", 503, #"{"ok":false,"problems":["no GitHub token"]}"#)
        #expect(await keep(s, "  right-token-9f3a\n"))
        // A machine with problems still answered: the token is right.
        #expect(keychain.get("machine-token:https://machine.example.com:8443") == "right-token-9f3a")
        #expect(s.token == .pasted(last4: "9f3a") && heard.changes == 1 && heard.tokens == 1)
        #expect(machine.last("GET /health")?.headers["Authorization"] == "Bearer right-token-9f3a")
        #expect(machine.last("GET /health")?.url.host() == "machine.example.com")
        #expect(s.problems == ["no GitHub token"])
    }

    @Test func nothingIsKeptWhileTheMachineDoesntAnswer() async {
        let s = settings()
        s.draft = "https://machine.example.com"
        s.save()
        machine.fail("GET /health", .cannotConnectToHost)
        #expect(await keep(s, "right-token-9f3a") == false)
        #expect(s.check == .failed("The Harness isn't running at machine.example.com."))
        #expect(s.token == .none(host: "machine.example.com"))
        #expect(await keep(s, "   ") == false)
    }

    @Test func aPastedTokenIsItsHostsAloneAndCanBeRemoved() async {
        let s = settings()
        machine.answer("GET /health", 200, #"{"ok":true}"#)
        s.draft = "https://a.example.com"
        s.save()
        _ = await keep(s, "token-for-a-1111")
        s.draft = "https://b.example.com"
        s.save()
        #expect(s.token == .none(host: "b.example.com"))
        s.draft = "https://a.example.com"
        s.save()
        #expect(s.token == .pasted(last4: "1111"))
        s.removeToken()
        #expect(heard.tokens == 2)
        #expect(s.token == .none(host: "a.example.com") && keychain.get("machine-token:https://a.example.com") == nil)
    }

    /// The address moved while the machine was being asked: the token is for the one it was pasted for, or for none.
    @Test func anAddressChangedMeanwhileKeepsNoTokenForTheNewOne() async {
        let s = settings()
        s.draft = "https://a.example.com"
        s.save()
        machine.answer("GET /health", 200, #"{"ok":true}"#)
        machine.hold("GET /health")
        let asked = Task { await keep(s, "token-for-a-1111") }
        await eventually("asked") { machine.count("GET /health") == 1 }
        s.draft = "https://b.example.com"
        s.save()
        machine.release("GET /health")
        #expect(await asked.value == false)
        #expect(s.token == .none(host: "b.example.com") && keychain.get("machine-token:https://a.example.com") == nil && keychain.get("machine-token:https://b.example.com") == nil)
    }

    // MARK: The token goes nowhere else

    /// What is typed and not kept is no address: nothing is sent to the one kept in its place.
    @Test func nothingIsSentWhileTheAddressIsNotSaved() async {
        // The App Store build's first run: this Mac's is kept, another is typed.
        let s = settings(sandboxed: true)
        machine.answer("GET /health", 200, #"{"ok":true}"#)
        s.draft = "https://machine.example.com"
        #expect(s.off == "Off: save the address first")
        #expect(await keep(s, "token-for-another-1") == false && s.pasting == nil)
        await s.test()
        // And from one remote to another.
        s.save()
        #expect(s.off == nil)
        s.startPasting()
        #expect(s.pasting?.label == "machine.example.com")
        s.pasteText = "token-for-a-1111"
        s.draft = "https://b.example.com"
        #expect(s.off != nil && s.keep() == nil)
        s.draft = "not an address"
        #expect(s.off != nil && s.keep() == nil)
        #expect(machine.calls.isEmpty && keychain.get("machine-token:https://machine.example.com") == nil)
    }

    @Test func everyChangeOfAddressClearsThePaste() {
        let s = settings()
        s.draft = "https://a.example.com"
        s.save()
        for move in [{ s.draft = "https://b.example.com"; s.save() }, { s.useThisMac() }] {
            s.startPasting()
            s.pasteText = "token-for-a-1111"
            move()
            #expect(s.pasting == nil && s.pasteText.isEmpty)
        }
    }

    @Test func cancelRemoveAndClosingKeepNothingThatWasBeingTested() async {
        machine.answer("GET /health", 200, #"{"ok":true}"#)
        for (what, stop) in [("cancel", { (s: MachineSettings) in s.cancelPasting() }), ("remove", { $0.removeToken() }),
                             ("close", { $0.leave() }), ("this Mac", { $0.useThisMac() })] {
            let s = settings(), asked = machine.count("GET /health")
            s.draft = "https://a.example.com"
            s.save()
            machine.hold("GET /health")
            s.startPasting()
            s.pasteText = "token-for-a-1111"
            let keeping = s.keep()
            // A second press while it asks is none.
            #expect(s.keep() == nil)
            await eventually("asked") { machine.count("GET /health") == asked + 1 }
            stop(s)
            machine.release("GET /health")
            #expect(await keeping?.value == false, "\(what)")
            #expect(keychain.get("machine-token:https://a.example.com") == nil && s.check == .none && s.pasting == nil && s.pasteText.isEmpty, "\(what)")
            s.useThisMac()
        }
    }

    /// Two spellings of one address are one machine; another path or port is another.
    @Test func theTokenIsItsAddresss() throws {
        #expect(MachineTokens.item(try MachineEndpoint("https://A.example.com:443/")) == MachineTokens.item(try MachineEndpoint("https://a.example.com")))
        let items = try ["https://a.example.com", "https://a.example.com:8443", "https://a.example.com/luna"].map { MachineTokens.item(try MachineEndpoint($0)) }
        #expect(Set(items).count == 3)
    }

    @Test func anAnswerIsForgottenOnceItCanBeOld() async {
        let s = settings(environment: ["MACHINE_API_TOKEN": "t"])
        machine.answer("GET /health", 503, #"{"ok":false,"problems":["no GitHub token"],"reposDir":"/r"}"#)
        await s.test()
        #expect(s.problems == ["no GitHub token"])
        s.forgetAnswer()
        #expect(s.problems.isEmpty && s.check == .none && s.reposDir == nil)
    }

    /// A short token's last four would be most of it.
    @Test func aShortTokenShowsNothingOfItself() {
        #expect(MachineTokens.last4("abcdefghijkl") == "ijkl")
        #expect(MachineTokens.last4("abcdef") == nil)
    }

    /// The sandbox can't read the machine's file: on this Mac too the token is pasted.
    @Test func theAppStoreBuildTakesAPastedTokenAnywhere() async {
        let s = settings(sandboxed: true, environment: ["MACHINE_API_TOKEN": "t"])
        #expect(s.token == .none(host: "127.0.0.1:4318") && s.takesPasted)
        machine.answer("GET /health", 200, #"{"ok":true}"#)
        #expect(await keep(s, "token-of-mine-2222"))
        #expect(s.token == .pasted(last4: "2222"))
        #expect(machine.last("GET /health")?.headers["Authorization"] == "Bearer token-of-mine-2222")
        #expect(!s.hasLifecycle)
    }

    @Test func whatEachRequestSendsIsItsEndpointsToken() throws {
        let remote = try MachineEndpoint("https://machine.example.com")
        keychain.set(MachineTokens.item(remote), value: "pasted")
        keychain.set(MachineTokens.item(.default), value: "pasted here")
        let env = ["MACHINE_API_TOKEN": "mine"], home = URL(fileURLWithPath: "/nowhere")
        #expect(MachineTokens.read(remote, keychain: keychain, sandboxed: false, environment: env, home: home) == "pasted")
        #expect(MachineTokens.read(.default, keychain: keychain, sandboxed: false, environment: env, home: home) == "mine")
        #expect(MachineTokens.read(.default, keychain: keychain, sandboxed: true, environment: env, home: home) == "pasted here")
    }

    /// The token Luna was started with never reaches a command or an agent it starts.
    @Test func noChildIsHandedTheMachinesToken() {
        let base = ["MACHINE_API_TOKEN": "mine", "PATH": "/bin"]
        #expect(LineProcess.environment(adding: ["A": "1"], to: base) == ["A": "1", "PATH": "/bin"])
        #expect(MachineTokens.withoutToken(base) == ["PATH": "/bin"])
        #expect(TerminalSession.environment(base: base, path: nil, kind: .claudeCode)["MACHINE_API_TOKEN"] == nil)
    }

    // MARK: Test

    @Test func testSaysWhatHealthSays() async {
        let s = settings(environment: ["MACHINE_API_TOKEN": "t"])
        machine.answer("GET /health", 200, #"{"ok":true,"reposDir":"/Users/me/Developer"}"#)
        await s.test()
        #expect(s.check == .answered(ok: true, version: nil) && s.problems.isEmpty && s.reposDir == "/Users/me/Developer")
        // A version, once a machine says one; a shape this build doesn't know is none.
        machine.answer("GET /health", 200, #"{"ok":true,"version":"1.4.0"}"#)
        await s.test()
        #expect(s.check == .answered(ok: true, version: "1.4.0"))
        machine.answer("GET /health", 200, #"{"ok":true,"version":{"v":1}}"#)
        await s.test()
        #expect(s.check == .answered(ok: true, version: nil))
        machine.answer("GET /health", 401, #"{"error":"unauthorized","message":"no"}"#)
        await s.test()
        #expect(s.check == .failed("The Harness refused Luna's token.") && s.problems.isEmpty)
    }
}
