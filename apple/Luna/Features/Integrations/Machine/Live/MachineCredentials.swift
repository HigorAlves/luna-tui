import Foundation
import LunaMachine

// MARK: - MachineCredentials
// The machine's credentials in Settings: one desk per kind, shared by the panes
// that draw it, and the words of a credential. An area's domain forgets its desk
// when it is off or the machine is another one, and reads it on
// `credentials.changed`; nothing is asked until a pane shows one.

@MainActor
enum MachineCredentials {
    static let github = CredentialDesk(.github, client: client)
    static let jira = CredentialDesk(.jira, client: client)
    static let slack = CredentialDesk(.slack, client: client)

    /// The connection's own client, so its address and token are the ones set. The test host's reaches nothing.
    private static func client() -> MachineClient {
        guard !HookServer.isTestHost else { return MachineClient(tokenPath: nil, tokens: { _ in nil }) }
        #if APPSTORE
        return MachineClient(tokens: MachineTokens.live).at(MachineEndpointSetting.live())
        #else
        return MachineConnection.shared.client
        #endif
    }
}

/// A credential's words, pure. Never its secret: the last four alone, as the machine says them.
enum MachineCredentialWords {
    struct Pill: Equatable, Sendable {
        enum Tone: Equatable, Sendable { case ok, warn, failed, quiet }
        let text: String
        let tone: Tone
    }

    /// "Acme", "me", "Me at acme.atlassian.net"; nil before a test told.
    nonisolated static func name(_ identity: MachineCredential.Identity?, kind: MachineCredential.Kind) -> String? {
        guard let identity else { return nil }
        switch kind {
        case .github: return identity.login
        case .slack: return identity.teamName ?? identity.teamId
        case .jira: return identity.site ?? identity.displayName
        case .unknown: return nil
        }
    }

    /// Who it acts as there: what a confirmation's "As" says.
    nonisolated static func account(_ identity: MachineCredential.Identity?, kind: MachineCredential.Kind) -> String? {
        switch kind {
        case .github: identity?.login
        case .slack: identity?.userName ?? identity?.userId
        case .jira: identity?.displayName ?? identity?.accountId
        case .unknown: nil
        }
    }

    nonisolated static func title(_ c: MachineCredential) -> String { name(c.identity, kind: c.kind) ?? "Not tested yet" }

    /// "As me · •••• 9f2a · kept by the Harness · slack.com".
    nonisolated static func detail(_ c: MachineCredential) -> String {
        let account = account(c.identity, kind: c.kind)
        return [account.flatMap { $0 == title(c) ? nil : "As \($0)" },
                c.isSet ? "•••• " + (c.last4 ?? "") : "No secret",
                source(c.source), c.host == title(c) ? nil : c.host]
            .compactMap { $0?.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    nonisolated static func source(_ s: MachineCredential.Source) -> String? {
        switch s {
        case .store: "kept by the Harness"
        case .env: "from its environment"
        case .file: "from its own file"
        case .unknown: nil
        }
    }

    /// What the machine holds of it, and the last test asked here.
    nonisolated static func pill(_ c: MachineCredential, answer: CredentialDesk.Answer? = nil) -> Pill {
        guard c.isSet else { return Pill(text: "No secret", tone: .failed) }
        if c.problem == nil, case .failed = answer { return Pill(text: "Test failed", tone: .failed) }
        switch c.problem?.code {
        case nil: return c.identity == nil ? Pill(text: "Not tested", tone: .quiet) : Pill(text: "Works", tone: .ok)
        case .unauthorized: return Pill(text: "Refused", tone: .failed)
        case .expired: return Pill(text: "Expired", tone: .failed)
        case .missingScope: return Pill(text: "Missing a scope", tone: .warn)
        case .unreachable: return Pill(text: "Not reached", tone: .warn)
        case .rateLimited: return Pill(text: "Rate limited", tone: .warn)
        case .identityTaken: return Pill(text: "Already added", tone: .warn)
        case .unknown: return Pill(text: "Doesn't work", tone: .failed)
        }
    }

    /// "the Harness on this Mac", "the Harness at host.example".
    nonisolated static func place(_ endpoint: Result<MachineEndpoint, MachineEndpoint.Problem>) -> String {
        guard case .success(let set) = endpoint, !set.isLoopback else { return "the Harness on this Mac" }
        return "the Harness at \(set.label)"
    }

    /// Its fields as they are typed, and what names the one that has it.
    struct Field: Identifiable, Equatable, Sendable {
        let id: String
        let label: String
        let hint: String
        var isSecret = true
        var isOptional = false
    }

    nonisolated static func fields(_ kind: MachineCredential.Kind) -> [Field] {
        switch kind {
        case .github: [Field(id: "token", label: "Token", hint: "ghp_… or github_pat_…")]
        case .jira: [Field(id: "site", label: "Site", hint: "https://acme.atlassian.net", isSecret: false),
                     Field(id: "email", label: "Email", hint: "you@acme.com", isSecret: false),
                     Field(id: "token", label: "API token", hint: "ATATT… from id.atlassian.com"),
                     Field(id: "expiresAt", label: "Token expires", hint: "2027-01-31 (optional, Jira never says)", isSecret: false, isOptional: true),
                     Field(id: "cloudId", label: "Cloud ID", hint: "Only for a scoped token (optional)", isSecret: false, isOptional: true)]
        case .slack: [Field(id: "userToken", label: "Your token", hint: "xoxp-…"),
                      Field(id: "appToken", label: "App token", hint: "xapp-… (optional, live updates)", isOptional: true)]
        case .unknown: []
        }
    }

    /// The kind's one thing: a workspace, a site, an account.
    nonisolated static func thing(_ kind: MachineCredential.Kind) -> String {
        switch kind {
        case .github: "account"
        case .jira: "site"
        case .slack: "workspace"
        case .unknown: "credential"
        }
    }

    nonisolated static func service(_ kind: MachineCredential.Kind) -> String {
        switch kind {
        case .github: "GitHub"
        case .jira: "Jira"
        case .slack: "Slack"
        case .unknown: "its service"
        }
    }
}
