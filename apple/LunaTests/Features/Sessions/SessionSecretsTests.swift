import Testing
import LunaCore
import Foundation
@testable import Luna
import LunaDesign

/// The agent asks for a key (Labs: Session tools, GxAutomation pin 46):
/// `secret_request {name, why}`; the card's secure field gives it to that
/// session alone, through the Keychain item `session-secret.<session>.<name>`,
/// into that child's environment at each later spawn. The agent learns
/// only given or refused, never the value; reserved names are refused.
@MainActor
@Suite(.timeLimit(.minutes(1)), .tags(.ui))
struct SessionSecretsTests {
    private func eventually(sourceLocation: SourceLocation = #_sourceLocation, _ condition: () -> Bool) async {
        for _ in 0..<300 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
        if !condition() { Issue.record("the condition was still false after about 3 s", sourceLocation: sourceLocation) }
    }

    @Test func aNameMustBeAnEnvironmentVariableOfItsOwn() {
        #expect(SessionAsks.secretName("SENTRY_AUTH_TOKEN") == "SENTRY_AUTH_TOKEN")
        #expect(SessionAsks.secretName("  STRIPE_KEY ") == "STRIPE_KEY")
        for bad in ["sentry_token", "A", "1ABC", "SENTRY-TOKEN", String(repeating: "A", count: 65), ""] {
            #expect(SessionAsks.secretName(bad) == nil, "\(bad)")
        }
        for reserved in ["ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "OPENAI_API_KEY", "CODEX_API_KEY", "GH_TOKEN",
                         "GH_ENTERPRISE_TOKEN", "GH_HOST", "PATH", "HOME", "LUNA_TASK", "LUNA_TASK_TOKEN", "DYLD_INSERT_LIBRARIES",
                         "CLAUDE_CODE_USE_BEDROCK", "SHELL", "NODE_OPTIONS"] {
            #expect(SessionAsks.secretName(reserved) == nil, "\(reserved) is Luna's or the system's")
        }
    }

    @Test func itIsKeptUnderTheSessionsOwnItem() {
        let store = KeychainStore(memory: [:])
        let secrets = SessionSecrets(store: store)
        let id = UUID()
        secrets.give("s3cr3t-value", name: "SENTRY_AUTH_TOKEN", session: id)
        #expect(store.get("session-secret.\(id.uuidString).SENTRY_AUTH_TOKEN") == "s3cr3t-value")
        #expect(secrets.environment(for: id, names: ["SENTRY_AUTH_TOKEN", "GONE"]) == ["SENTRY_AUTH_TOKEN": "s3cr3t-value"])
        #expect(secrets.environment(for: UUID(), names: ["SENTRY_AUTH_TOKEN"]).isEmpty, "another session has none")
        secrets.removeAll(session: id, names: ["SENTRY_AUTH_TOKEN"])
        #expect(store.get("session-secret.\(id.uuidString).SENTRY_AUTH_TOKEN") == nil)
    }

    @Test func theAgentLearnsGivenOrRefusedNeverTheValue() async throws {
        let secrets = SessionSecrets(store: KeychainStore(memory: [:]))
        var noted: [(UUID, String)] = []
        let desk = SessionAskDesk(holdFor: .seconds(30), tell: { _, _ in }, secrets: secrets, noted: { noted.append(($0, $1)) })
        let session = UUID()
        let call = Task { await desk.secretRequest(session: session, who: "Claude Code", name: "SENTRY_AUTH_TOKEN", why: "To read the crash.") }
        await eventually { !desk.secrets.isEmpty }
        let request = try #require(desk.secrets.first)
        #expect(desk.secrets(for: session).count == 1)
        desk.give(request.id, value: "s3cr3t-value")
        let reply = await call.value
        #expect(!reply.isError)
        #expect(!reply.text.contains("s3cr3t-value"))
        #expect(reply.text.contains("SENTRY_AUTH_TOKEN"))
        #expect(noted.first?.1 == "SENTRY_AUTH_TOKEN")
        #expect(secrets.environment(for: session, names: ["SENTRY_AUTH_TOKEN"])["SENTRY_AUTH_TOKEN"] == "s3cr3t-value")

        let second = Task { await desk.secretRequest(session: session, who: "Claude Code", name: "OTHER_KEY", why: "w") }
        await eventually { !desk.secrets.isEmpty }
        desk.refuse(try #require(desk.secrets.first).id)
        #expect(await second.value.text == SessionAsks.secretReply(.notNow, name: "OTHER_KEY"))
    }

    @Test func aReservedNameIsRefusedAtOnce() async {
        let desk = SessionAskDesk(holdFor: .seconds(30), tell: { _, _ in }, secrets: SessionSecrets(store: KeychainStore(memory: [:])), noted: { _, _ in })
        let reply = await desk.secretRequest(session: UUID(), who: "Codex", name: "ANTHROPIC_API_KEY", why: "w")
        #expect(reply.isError)
        #expect(desk.secrets.isEmpty)
    }

    @Test func itReachesTheChildsEnvironmentOnlyNeverTheArgumentsOrTheSparesKey() throws {
        let (launch, key) = ClaudeCodeTransport.launch(executable: URL(fileURLWithPath: "/usr/bin/claude"), path: nil, arguments: ["-p"],
                                                       mcpConfig: "{}", cwd: URL(fileURLWithPath: "/tmp"), extra: [:],
                                                       billing: .subscription, secret: nil, secrets: ["SENTRY_AUTH_TOKEN": "s3cr3t-value"])
        #expect(launch.environment["SENTRY_AUTH_TOKEN"] == "s3cr3t-value")
        #expect(!launch.arguments.joined(separator: " ").contains("s3cr3t-value"))
        #expect(!key.contains("s3cr3t-value"), "a spare is matched on a digest of it")
        let other = ClaudeCodeTransport.launch(executable: URL(fileURLWithPath: "/usr/bin/claude"), path: nil, arguments: ["-p"],
                                               mcpConfig: "{}", cwd: URL(fileURLWithPath: "/tmp"), extra: [:],
                                               billing: .subscription, secret: nil, secrets: ["SENTRY_AUTH_TOKEN": "another"]).key
        #expect(key != other, "a spare made with another value never serves this run")
        let codex = CodexAppServerTransport.command(direct: true, path: nil, extra: ["SENTRY_AUTH_TOKEN": "s3cr3t-value"],
                                                    billing: .subscription, secret: nil)
        #expect(codex.environment["SENTRY_AUTH_TOKEN"] == "s3cr3t-value")
        #expect(!codex.arguments.joined(separator: " ").contains("s3cr3t-value"))
    }

    @Test func eachSpawnReadsItAndClosingTakesItOut() async throws {
        let store = KeychainStore(memory: [:])
        let secrets = SessionSecrets(store: store)
        let fake = FakeTransport()
        let sessions = AgentSessionStore(makeTransport: { _, _, _, _, _ in fake }, secrets: secrets)
        let id = try await sessions.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp/x"))
        secrets.give("s3cr3t-value", name: "SENTRY_AUTH_TOKEN", session: id)
        sessions.noteSecret("SENTRY_AUTH_TOKEN", for: id)
        let read = await fake.secrets?() ?? [:]
        #expect(read == ["SENTRY_AUTH_TOKEN": "s3cr3t-value"])
        #expect(SavedSession(try #require(sessions.sessions.first)).secretNames == ["SENTRY_AUTH_TOKEN"], "names kept, never values")
        sessions.close(id)
        #expect(store.get(SessionSecrets.item(session: id, name: "SENTRY_AUTH_TOKEN")) == nil)
    }

    @Test func theHostListsSecretRequestWithSessionTools() {
        let names = LunaMCPHost.tools(ticket: false, sessionTools: true).compactMap { $0["name"] as? String }
        #expect(names.contains("secret_request"))
        #expect(!LunaMCPHost.tools(ticket: false).compactMap { $0["name"] as? String }.contains("secret_request"))
    }
}
