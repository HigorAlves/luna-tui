import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// A key in the message: held on the Mac before the first send of a key-like string, never logged,
/// kept or sent; Take it out or Send anyway.
struct SecretLikeTests {
    private let anthropic = "sk-ant-api03-" + String(repeating: "Ab3x", count: 20) + "4f2c"
    private let openai = "sk-proj-" + String(repeating: "Zq9P", count: 12)
    private let legacyOpenAI = "sk-" + String(repeating: "aB3d", count: 12)
    private let github = "ghp_" + String(repeating: "A1b2", count: 9)
    private let pat = "github_pat_" + String(repeating: "11ABCDEFG0", count: 4)
    private let aws = "AKIAIOSFODNN7EXAMPLE"
    private let slack = "xoxb-1234567890-0987654321-" + "AbCdEfGhIjKlMnOp"
    private let app = "xapp-1-A0123456789-" + "abcdef0123456789"

    @Test func findsEachKnownShape() {
        for (key, kind) in [(anthropic, SecretLike.Kind.anthropic), (openai, .openai), (legacyOpenAI, .openai), (github, .github),
                            (pat, .github), (aws, .aws), (slack, .slack), (app, .slack)] {
            let found = SecretLike.matches(in: "use \(key) please")
            #expect(found.map(\.kind) == [kind], "\(kind)")
        }
    }

    @Test func findsAPrivateKeyBlock() {
        let pem = "-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXktdjEAAAAA\n-----END OPENSSH PRIVATE KEY-----"
        let found = SecretLike.matches(in: "here:\n\(pem)\nthanks")
        #expect(found.map(\.kind) == [.privateKey])
        #expect(SecretLike.takingOut(found, from: "here:\n\(pem)\nthanks") == "here:\n\nthanks")
    }

    @Test func findsALongRandomValueAfterKeyOrToken() {
        let found = SecretLike.matches(in: "set token=Q7xLm2Pz9Rt4Vb8Nc1Kd6Hs3Jf5Wq0Ey in the env")
        #expect(found.map(\.kind) == [.assigned])
    }

    @Test func ordinaryProseAndShasAreLeftAlone() {
        #expect(SecretLike.matches(in: "Fix the failing routing test, then ask the key questions about tokens.").isEmpty)
        #expect(SecretLike.matches(in: "Revert 3f9c2a7e1b4d5c6f7a8b9c0d1e2f3a4b5c6d7e8f please").isEmpty, "a git SHA is no key")
        #expect(SecretLike.matches(in: "commit=3f9c2a7e1b4d5c6f7a8b9c0d1e2f3a4b5c6d7e8f and token=3f9c2a7e1b4d5c6f7a8b9c0d1e2f3a4b5c6d7e8f").isEmpty)
        #expect(SecretLike.matches(in: "the task-runner-for-the-sk-project is fine").isEmpty)
        #expect(SecretLike.matches(in: "key=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa").isEmpty, "no randomness, no key")
    }

    @Test func anExampleFenceIsLeftAlone() {
        let text = "Like this:\n```example\nANTHROPIC_API_KEY=\(anthropic)\n```\nbut mine is \(github)"
        #expect(SecretLike.matches(in: text).map(\.kind) == [.github])
    }

    @Test func masksToItsPrefixAndLastFour() {
        let m = SecretLike.matches(in: anthropic)
        #expect(m.first?.masked == "sk-ant-api03-…4f2c")
        #expect(SecretLike.matches(in: github).first?.masked == "ghp_…A1b2")
        #expect(SecretLike.matches(in: aws).first?.masked == "AKIA…MPLE")
        #expect(!(m.first?.masked.contains("Ab3xAb3x") ?? true), "never the key itself")
    }

    @Test func takeItOutRemovesEachMatch() {
        let text = "one \(github) two \(aws) three"
        #expect(SecretLike.takingOut(SecretLike.matches(in: text), from: text) == "one  two  three")
    }

    @Test func heldOnceAfterSendAnyway() {
        let text = "deploy with \(github)"
        var allowed = SecretLike.Allowed()
        #expect(SecretLike.held(text, allowed: allowed).count == 1)
        allowed.allow(SecretLike.matches(in: text))
        #expect(SecretLike.held(text, allowed: allowed).isEmpty, "Send anyway: not asked again for that key")
        #expect(SecretLike.held("and \(aws)", allowed: allowed).count == 1, "another key still asks")
    }

    @Test func theWordsNameTheMaskAndTheAgent() {
        let m = SecretLike.matches(in: anthropic)
        #expect(SecretLike.title(m) == "This looks like an API key")
        #expect(SecretLike.detail(m, agent: "Claude Code") == "sk-ant-api03-…4f2c would go to Claude Code and stay in its transcript.")
        let two = SecretLike.matches(in: "\(github) \(aws)")
        #expect(SecretLike.title(two) == "This looks like 2 API keys")
        #expect(SecretLike.detail(two, agent: "Codex") == "ghp_…A1b2 and 1 more would go to Codex and stay in its transcript.")
        let pem = SecretLike.matches(in: "-----BEGIN RSA PRIVATE KEY-----\nMIIabc\n-----END RSA PRIVATE KEY-----")
        #expect(SecretLike.title(pem) == "This looks like a private key")
    }
}
