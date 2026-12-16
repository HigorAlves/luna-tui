import Testing
import LunaCore
import Foundation
@testable import Luna
import LunaDesign

/// Who can answer off the Mac: a key in the Keychain, or a CLI signed in.
/// The sign-in is read from what the CLIs say, never their tokens.
struct AssistantSignInTests {

    @Test func claudeCodeSaysWhetherItIsSignedInAndOnWhichPlan() {
        let status = #"{"loggedIn": true, "authMethod": "claude.ai", "subscriptionType": "max", "email": "a@b.c"}"#
        #expect(AssistantSignIn.claude(status: status) == .signedIn(plan: "Claude Max"))
        #expect(AssistantSignIn.claude(status: #"{"loggedIn": false}"#) == .signedOut)
        #expect(AssistantSignIn.claude(status: #"{"loggedIn": true, "authMethod": "api_key"}"#) == .signedIn(plan: "API key"))
        #expect(AssistantSignIn.claude(status: "not json") == .signedOut)
    }

    @Test func codexIsSignedInByItsAuthFileWithoutReadingATokenOut() throws {
        let chatgpt = #"{"auth_mode": "chatgpt", "OPENAI_API_KEY": null, "tokens": {"id_token": "x"}, "last_refresh": "2026"}"#
        #expect(AssistantSignIn.codex(auth: Data(chatgpt.utf8)) == .signedIn(plan: "ChatGPT"))
        let key = #"{"auth_mode": "apikey", "OPENAI_API_KEY": "sk-1", "tokens": null}"#
        #expect(AssistantSignIn.codex(auth: Data(key.utf8)) == .signedIn(plan: "API key"))
        #expect(AssistantSignIn.codex(auth: Data(#"{"auth_mode": "chatgpt", "tokens": null}"#.utf8)) == .signedOut)
        #expect(AssistantSignIn.codex(auth: nil) == .signedOut)
    }

    @Test func eachProviderIsReadyByTheAccessChosen() {
        let accounts = AssistantAccounts(claude: .apiKey, codex: .subscription)
        let none = AssistantSignIn.ready(accounts: accounts, hasKey: { _ in false }, signedIn: [])
        #expect(none.isEmpty)
        let keyed = AssistantSignIn.ready(accounts: accounts, hasKey: { $0 == .claude }, signedIn: [.claude])
        #expect(keyed == [.claude], "Claude by its key; Codex's key is not what it uses")
        let signed = AssistantSignIn.ready(accounts: accounts, hasKey: { _ in false }, signedIn: [.codex, .claude])
        #if APPSTORE
        #expect(signed.isEmpty, "the sandbox cannot run a CLI")
        #else
        #expect(signed == [.codex], "Claude waits for its key; Codex rides its sign-in")
        #endif
    }
}
