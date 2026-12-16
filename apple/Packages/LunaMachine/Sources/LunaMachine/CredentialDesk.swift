import Foundation
import Observation

// MARK: - CredentialDesk
// The machine's credentials of one kind (GitHub, Jira, Slack) as a person manages them: added, tested,
// replaced, removed. Nothing runs by itself, and no secret outlives the request it goes in.

@MainActor
@Observable
public final class CredentialDesk {
    /// What a credential is in the middle of.
    public enum Work: Equatable, Sendable { case testing, replacing, removing }
    /// What its last test or change came to; the service's words when it failed.
    public enum Answer: Equatable, Sendable { case worked, failed(String) }

    public let kind: MachineCredential.Kind
    public private(set) var credentials: [MachineCredential] = []
    public private(set) var isLoading = false
    /// Whether the list was ever read.
    public private(set) var isRead = false
    /// Why the last request about the list failed.
    public private(set) var problem: String?
    public private(set) var isAdding = false
    /// By credential.
    public private(set) var work: [String: Work] = [:]
    public private(set) var answers: [String: Answer] = [:]

    @ObservationIgnored private let client: () -> MachineClient
    /// Bumped when it forgets: an answer asked before it is dropped.
    @ObservationIgnored private var forgotten = 0
    @ObservationIgnored private var loads = 0

    public init(_ kind: MachineCredential.Kind, client: @escaping @MainActor () -> MachineClient) {
        self.kind = kind
        self.client = client
    }

    /// Another machine, or the area is off: all of it goes.
    public func forget() {
        forgotten += 1
        credentials = []
        isLoading = false
        isRead = false
        problem = nil
        isAdding = false
        work = [:]
        answers = [:]
    }

    // MARK: The list

    public func load() async { _ = await read(for: ask()) }

    /// The list as the machine has it now; nil when it couldn't be read, or nobody waits for it any more.
    private func read(for asked: Ask) async -> [MachineCredential]? {
        loads += 1
        let mine = loads
        isLoading = true
        defer { if mine == loads { isLoading = false } }
        do {
            let all = try await asked.client.credentials().filter { $0.kind == kind }
            guard still(asked) else { return nil }
            credentials = all
            isRead = true
            problem = nil
            answers = answers.filter { id, _ in all.contains { $0.id == id } }
            return all
        } catch {
            guard still(asked) else { return nil }
            problem = words(error)
            return nil
        }
    }

    // MARK: What a person does to one

    public func test(_ id: String) async {
        guard work[id] == nil else { return }
        let asked = ask()
        work[id] = .testing
        let answer = await tested(id, asked).answer
        guard still(asked) else { return }
        work[id] = nil
        answers[id] = answer
        _ = await read(for: asked)
    }

    /// Stores one and tests it. Its id, once the machine has it; nil when it didn't, or didn't say.
    @discardableResult
    public func add(_ secret: MachineCredentialSecret) async -> String? {
        guard !isAdding, secret.kind == kind else { return nil }
        let asked = ask()
        isAdding = true
        do {
            let made = try await asked.client.addCredential(secret)
            guard still(asked) else { return nil }
            isAdding = false
            work[made.id] = .testing
            let answer = await tested(made.id, asked).answer
            guard still(asked) else { return nil }
            work[made.id] = nil
            answers[made.id] = answer
            _ = await read(for: asked)
            return made.id
        } catch {
            guard still(asked) else { return nil }
            isAdding = false
            await relist(after: error, asked)
            return nil
        }
    }

    /// Puts another secret in its place, and tests that.
    public func replace(_ id: String, with secret: MachineCredentialSecret) async {
        guard work[id] == nil, secret.kind == kind else { return }
        let asked = ask()
        work[id] = .replacing
        var answer: Answer
        do {
            _ = try await asked.client.replaceCredential(id, with: secret)
            guard still(asked) else { return }
            work[id] = .testing
            answer = await tested(id, asked).answer
        } catch {
            answer = .failed(words(error))
        }
        guard still(asked) else { return }
        work[id] = nil
        _ = await read(for: asked)
        if still(asked) { answers[id] = answer }
    }

    /// Takes it off the machine.
    public func remove(_ id: String) async {
        guard work[id] == nil else { return }
        let asked = ask()
        work[id] = .removing
        do {
            try await asked.client.deleteCredential(id)
            guard still(asked) else { return }
            work[id] = nil
            answers[id] = nil
            _ = await read(for: asked)
        } catch {
            guard still(asked) else { return }
            work[id] = nil
            await relist(after: error, asked)
        }
    }

    /// The list again, with why the request before it failed.
    private func relist(after error: any Error, _ asked: Ask) async {
        _ = await read(for: asked)
        if still(asked) { problem = words(error) }
    }

    private func tested(_ id: String, _ asked: Ask) async -> (answer: Answer, identity: MachineCredential.Identity?) {
        do {
            let test = try await asked.client.testCredential(id)
            return test.ok ? (.worked, test.identity) : (.failed(test.message ?? "The Harness couldn't use it."), nil)
        } catch {
            return (.failed(words(error)), nil)
        }
    }

    // MARK: Asking

    private struct Ask {
        let client: MachineClient
        let generation: Int
        var endpoint: MachineEndpoint? { try? client.endpoint.get() }
    }

    private func ask() -> Ask { Ask(client: client(), generation: forgotten) }

    /// Nobody forgot it, and Luna is still set to the machine that was asked: set to another, what was
    /// held is nothing of it.
    private func still(_ asked: Ask) -> Bool {
        guard asked.generation == forgotten else { return false }
        guard client().endpoint == asked.client.endpoint else { forget(); return false }
        return true
    }

    private func words(_ error: any Error) -> String { (error as? MachineError)?.message ?? error.localizedDescription }
}

extension MachineCredentialSecret {
    /// What was typed in a form's fields; nil while one is missing, or holds what no secret does.
    public static func typed(_ kind: MachineCredential.Kind, _ fields: [String: String]) -> Self? {
        func field(_ name: String) -> String? {
            let text = (fields[name] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : text
        }
        func isSecret(_ text: String?) -> Bool {
            guard let text else { return true }
            return text.count <= 4096 && text.unicodeScalars.allSatisfy { (0x21...0x7E).contains($0.value) }
        }
        switch kind {
        case .github:
            guard let token = field("token"), isSecret(token) else { return nil }
            return .github(token: token)
        case .jira:
            guard let site = field("site"), let email = field("email"), let token = field("token"), isSecret(token) else { return nil }
            // The day it ends, as `yyyy-MM-dd`: Jira never says.
            let expires = field("expiresAt")
            guard expires.map({ $0.wholeMatch(of: /\d{4}-\d{2}-\d{2}/) != nil }) ?? true, isSecret(field("cloudId")) else { return nil }
            return .jira(site: site, email: email, token: token, expiresAt: expires, cloudId: field("cloudId"))
        case .slack:
            guard let user = field("userToken"), isSecret(user), isSecret(field("appToken")), isSecret(field("botToken")) else { return nil }
            return .slack(userToken: user, appToken: field("appToken"), botToken: field("botToken"))
        case .unknown:
            return nil
        }
    }
}
