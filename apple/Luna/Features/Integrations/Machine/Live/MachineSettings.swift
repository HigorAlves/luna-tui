import Foundation
import LunaCore
import LunaMachine
import Observation

// MARK: - MachineSettings
// What Settings → Luna machine keeps and asks: the address (saved only when it
// can be used), the token's state (never the token), and what the machine's
// health says. A pasted token is sent to that machine once and kept only if
// the machine took it. Nothing here runs by itself.

@MainActor
@Observable
final class MachineSettings {
    static let shared = MachineSettings(
        defaults: HookServer.isTestHost ? nil : .standard, keychain: .shared, transport: MachineSession(),
        sandboxed: MachineTokens.sandboxed,
        environment: HookServer.isTestHost ? [:] : ProcessInfo.processInfo.environment,
        home: HookServer.isTestHost ? URL(fileURLWithPath: "/nowhere") : FileManager.default.homeDirectoryForCurrentUser,
        onEndpoint: {
            #if !APPSTORE
            MachineConnection.shared.endpointChanged()
            #endif
        }, onToken: {
            #if !APPSTORE
            MachineConnection.shared.reconnect()
            #endif
        })

    /// Where the token comes from; never the token.
    enum Token: Equatable, Sendable {
        case environment
        case file(path: String)
        case missing(path: String)
        case pasted(last4: String?)
        case none(host: String)
        /// The address kept can't be used, so it has none.
        case unknown
    }

    enum Check: Equatable, Sendable {
        case none, asking
        case answered(ok: Bool, version: String?)
        /// In the machine's words, or Luna's when there were none.
        case failed(String)
    }

    /// What the address field holds.
    var draft: String
    private(set) var endpoint: Result<MachineEndpoint, MachineEndpoint.Problem>
    private(set) var token: Token = .unknown
    private(set) var check: Check = .none
    /// What the machine says stops it working, from its last answer.
    private(set) var problems: [String] = []
    private(set) var reposDir: String?
    /// The machine the paste field is open for, and what it holds until it is kept or put away.
    private(set) var pasting: MachineEndpoint?
    var pasteText = ""

    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private let keychain: KeychainStore
    @ObservationIgnored private let transport: any MachineTransport
    @ObservationIgnored let sandboxed: Bool
    @ObservationIgnored private let environment: [String: String]
    @ObservationIgnored private let home: URL
    @ObservationIgnored private let onEndpoint: () -> Void
    @ObservationIgnored private let onToken: () -> Void
    /// Bumped with the address: an answer asked before it says nothing of the new one.
    @ObservationIgnored private var asked = 0
    @ObservationIgnored private var keeping: Task<Bool, Never>?

    init(defaults: UserDefaults?, keychain: KeychainStore, transport: any MachineTransport, sandboxed: Bool,
         environment: [String: String], home: URL, onEndpoint: @escaping () -> Void, onToken: @escaping () -> Void) {
        self.defaults = defaults
        self.keychain = keychain
        self.transport = transport
        self.sandboxed = sandboxed
        self.environment = environment
        self.home = home
        self.onEndpoint = onEndpoint
        self.onToken = onToken
        let set = MachineEndpointSetting.read(from: defaults)
        endpoint = set
        draft = MachineEndpointSetting.text(in: defaults) ?? MachineEndpoint.default.url.absoluteString
        readToken()
    }

    // MARK: The address

    private var typed: Result<MachineEndpoint, MachineEndpoint.Problem> {
        do { return .success(try MachineEndpoint(draft)) } catch { return .failure(error) }
    }

    /// Why what the field holds can't be used.
    var problem: MachineEndpoint.Problem? { if case .failure(let problem) = typed { problem } else { nil } }
    var canSave: Bool { if case .success(let new) = typed { endpoint != .success(new) } else { false } }
    /// Why nothing is sent now; nil when something can be. What the field holds and isn't kept is no
    /// address: a token typed beside it would go to the one kept.
    var off: String? {
        guard let kept = try? endpoint.get() else { return "Off: the address can't be used" }
        return typed == .success(kept) ? nil : "Off: save the address first"
    }

    /// Whether the machine is on this Mac.
    var isLocal: Bool { (try? endpoint.get().isLoopback) == true }
    /// Start, Stop and Update: a machine on this Mac, in the build that may run commands.
    var hasLifecycle: Bool { isLocal && !sandboxed }

    func save() {
        guard case .success(let new) = typed else { return }
        draft = new.url.absoluteString
        guard endpoint != .success(new) else { return }
        MachineEndpointSetting.save(new, to: defaults)
        endpoint = .success(new)
        moved()
    }

    func useThisMac() {
        draft = MachineEndpoint.default.url.absoluteString
        save()
    }

    private func moved() {
        cancelPasting()
        forgetAnswer()
        readToken()
        onEndpoint()
    }

    /// What the machine said may not be so any more: it was started, stopped, or went away.
    func forgetAnswer() {
        guard check != .asking else { return }
        check = .none
        problems = []
        reposDir = nil
    }

    // MARK: The token

    /// Whether this machine's token is one the user pastes.
    var takesPasted: Bool { (try? endpoint.get()).map { MachineTokens.takesPasted($0, sandboxed: sandboxed) } ?? false }

    /// Looks again at where the token is: as the pane opens, and after each change.
    func readToken() {
        guard let endpoint = try? endpoint.get() else { token = .unknown; return }
        if takesPasted {
            token = keychain.get(MachineTokens.item(endpoint)).map { .pasted(last4: MachineTokens.last4($0)) } ?? .none(host: endpoint.label)
            return
        }
        let path = MachineToken.path(home: home).path
        if MachineToken.read(environment: environment, home: URL(fileURLWithPath: "/nowhere")) != nil { token = .environment }
        else { token = MachineToken.read(environment: [:], home: home) == nil ? .missing(path: path) : .file(path: path) }
    }

    /// Opens the paste field, for the machine as it is kept now.
    func startPasting() {
        guard takesPasted, off == nil else { return }
        pasteText = ""
        pasting = try? endpoint.get()
    }

    /// Puts the field away; what was being tested is neither kept nor said.
    func cancelPasting() {
        keeping?.cancel()
        keeping = nil
        asked += 1
        if check == .asking { check = .none }
        pasting = nil
        pasteText = ""
    }

    /// The pane went away: nothing typed or being tested outlives it.
    func leave() { cancelPasting() }

    /// Test and keep: asks the machine the field was opened for, and keeps the
    /// token once that machine took it. Nil when there is nothing to ask.
    @discardableResult
    func keep() -> Task<Bool, Never>? {
        let text = pasteText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let target = pasting, off == nil, endpoint == .success(target), check != .asking, !text.isEmpty else { return nil }
        check = .asking
        let task = Task { [weak self] in await self?.paste(text, for: target) ?? false }
        keeping = task
        return task
    }

    private func paste(_ pasted: String, for target: MachineEndpoint) async -> Bool {
        let client = MachineClient(endpoint: target, transport: transport, tokenPath: nil, tokens: { _ in pasted })
        let took = await ask(client, refused: "The Harness refused that token.")
        // Cancelled, removed, moved or closed meanwhile: nothing is kept.
        guard !Task.isCancelled, pasting == target, endpoint == .success(target) else { return false }
        keeping = nil
        pasteText = ""
        guard took else { return false }
        keychain.set(MachineTokens.item(target), value: pasted)
        pasting = nil
        readToken()
        onToken()
        return true
    }

    func removeToken() {
        guard takesPasted, let endpoint = try? endpoint.get() else { return }
        cancelPasting()
        keychain.remove(MachineTokens.item(endpoint))
        forgetAnswer()
        readToken()
        onToken()
    }

    // MARK: Test

    func test() async {
        guard off == nil, check != .asking, let endpoint = try? endpoint.get() else { return }
        readToken()
        let client = MachineClient(endpoint: endpoint, transport: transport,
                                   tokenPath: takesPasted ? nil : MachineToken.path(home: home).path,
                                   tokens: { [keychain, sandboxed, environment, home] in
            MachineTokens.read($0, keychain: keychain, sandboxed: sandboxed, environment: environment, home: home)
        })
        _ = await ask(client, refused: MachineError.unauthorized.message)
    }

    /// Whether the machine answered, with this client's token.
    private func ask(_ client: MachineClient, refused: String) async -> Bool {
        asked += 1
        let mine = asked
        check = .asking
        do {
            let health = try await client.health()
            guard mine == asked else { return false }
            check = .answered(ok: health.ok, version: health.version)
            problems = health.problems ?? []
            reposDir = health.reposDir
            return true
        } catch {
            guard mine == asked else { return false }
            problems = []
            reposDir = nil
            let why = error as? MachineError
            check = .failed(why == .unauthorized ? refused : why?.message ?? error.localizedDescription)
            return false
        }
    }
}
