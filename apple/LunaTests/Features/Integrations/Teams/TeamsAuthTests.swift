import Testing
import LunaCore
import Foundation
@testable import Luna
import LunaDesign

/// Microsoft's device code flow and renewal against a fake login.microsoftonline.com.
struct TeamsAuthTests {
    static let idToken: String = {
        let claims = Data(#"{"tid":"TEN-1","oid":"UME"}"#.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        return "e30.\(claims).sig"
    }()

    static let code: GraphWire.Answer = .json(["device_code": "DEV-1", "user_code": "F7KQ-29XM", "verification_uri": "https://microsoft.com/devicelogin",
                                               "expires_in": 900, "interval": 5, "message": "To sign in, use a web browser…"])
    static func pending(_ word: String) -> GraphWire.Answer {
        .json(["error": .string(word), "error_description": "AADSTS70016: pending"], status: 400)
    }
    static let tokens: GraphWire.Answer = .json(["token_type": "Bearer", "scope": "Chat.Read Presence.Read ChatMessage.Send User.Read",
                                                 "expires_in": 3599, "access_token": "AT-1", "refresh_token": "RT-1",
                                                 "id_token": .string(idToken)])

    private func auth(_ wire: GraphWire, now: @escaping @Sendable () -> Date = { Date(timeIntervalSince1970: 1_800_000_000) }) -> TeamsAuth {
        TeamsAuth(clientId: "client-1", tenant: "organizations", transport: wire.transport, sleep: wire.sleep, now: now)
    }

    @Test func theCodeIsAskedOfTheOrganizationsEndpointWithTheScopes() async throws {
        let wire = GraphWire([Self.code])
        let code = try await auth(wire).start(scopes: ["offline_access", "Chat.Read"])
        #expect(code.userCode == "F7KQ-29XM")
        #expect(code.verificationURL.absoluteString == "https://microsoft.com/devicelogin")
        #expect(code.interval == 5 && code.expiresIn == 900)
        let call = try #require(wire.calls.first)
        #expect(call.url == "https://login.microsoftonline.com/organizations/oauth2/v2.0/devicecode")
        #expect(call.method == "POST")
        #expect(call.headers["Content-Type"] == "application/x-www-form-urlencoded")
        #expect(call.form["client_id"] == "client-1")
        #expect(call.form["scope"] == "offline_access Chat.Read openid profile")
        #expect(call.headers["Authorization"] == nil, "a public client: no secret, no bearer")
    }

    @Test func pollingWaitsWhilePendingSlowsDownWhenToldAndEndsWithTheTokens() async throws {
        let wire = GraphWire([Self.pending("authorization_pending"), Self.pending("slow_down"), Self.pending("authorization_pending"), Self.tokens])
        let code = TeamsDeviceCode(deviceCode: "DEV-1", userCode: "F7KQ", verificationURL: URL(string: "https://microsoft.com/devicelogin")!,
                                   expiresIn: 900, interval: 5, message: "")
        let tokens = try await auth(wire).poll(code)
        #expect(wire.slept == [.seconds(5), .seconds(5), .seconds(10), .seconds(10)], "slow_down adds five seconds")
        #expect(wire.calls.allSatisfy { $0.form["grant_type"] == "urn:ietf:params:oauth:grant-type:device_code" && $0.form["device_code"] == "DEV-1" })
        #expect(wire.calls.first?.url == "https://login.microsoftonline.com/organizations/oauth2/v2.0/token")
        #expect(tokens.access == "AT-1" && tokens.refresh == "RT-1")
        #expect(tokens.scopes == ["Chat.Read", "Presence.Read", "ChatMessage.Send", "User.Read"])
        #expect(tokens.tenantId == "TEN-1", "the id token's tid")
        #expect(tokens.expiresAt == Date(timeIntervalSince1970: 1_800_000_000 + 3599))
    }

    @Test func declinedExpiredAndAnAdminsConsentStopThePolling() async throws {
        let code = TeamsDeviceCode(deviceCode: "D", userCode: "U", verificationURL: URL(string: "https://microsoft.com/devicelogin")!,
                                   expiresIn: 900, interval: 1, message: "")
        await #expect(throws: TeamsAuthError.declined) { try await auth(GraphWire([Self.pending("authorization_declined")])).poll(code) }
        await #expect(throws: TeamsAuthError.expired) { try await auth(GraphWire([Self.pending("expired_token")])).poll(code) }
        let admin = GraphWire([.json(["error": "invalid_grant", "error_description": "AADSTS65001: The user or administrator has not consented",
                                      "error_codes": [65001]], status: 400)])
        await #expect(throws: TeamsAuthError.needsAdmin("Your organization needs an admin to approve Luna first.")) { try await auth(admin).poll(code) }

        // The code's own end, even while Microsoft still says pending.
        let clock = TeamsCounter()
        let late = GraphWire(route: { _ in Self.pending("authorization_pending") })
        let short = TeamsDeviceCode(deviceCode: "D", userCode: "U", verificationURL: code.verificationURL, expiresIn: 3, interval: 1, message: "")
        await #expect(throws: TeamsAuthError.expired) {
            try await auth(late, now: { clock.bump(); return Date(timeIntervalSince1970: 1_800_000_000 + Double(clock.value)) }).poll(short)
        }
    }

    @Test func renewalUsesTheRefreshTokenAndKeepsItWhenNoNewOneComes() async throws {
        let wire = GraphWire([.json(["access_token": "AT-2", "expires_in": 3600, "scope": "Chat.Read"])])
        let t = try await auth(wire).refresh("RT-1", scopes: ["offline_access", "Chat.Read"])
        #expect(t.access == "AT-2" && t.refresh == "RT-1")
        let call = try #require(wire.calls.first)
        #expect(call.form["grant_type"] == "refresh_token")
        #expect(call.form["refresh_token"] == "RT-1")
        #expect(call.form["client_id"] == "client-1")
        #expect(call.form["scope"] == "offline_access Chat.Read")
        #expect(call.form["client_secret"] == nil)

        let gone = GraphWire([.json(["error": "invalid_grant", "error_description": "AADSTS70008: expired"], status: 400)])
        await #expect(throws: TeamsAuthError.signInAgain("Microsoft asks you to sign in again (invalid_grant).")) {
            try await auth(gone).refresh("RT-1", scopes: ["Chat.Read"])
        }
    }
}

/// The engine's side of the sign-in: tokens to the Keychain (a memory one
/// here), never to defaults; a 401 renews once.
@MainActor
struct TeamsSignInTests {
    @Test func aSignInKeepsBothTokensInTheKeychainAndNothingSecretInDefaults() async throws {
        let suite = "teams-signin-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let keychain = KeychainStore(memory: [:])
        let fake = FakeGraph()
        let wire = GraphWire(route: { fake.answer($0) })
        let inbox = TeamsInbox(defaults: defaults, keychain: keychain, live: false, transport: wire.transport, sleep: wire.sleep,
                               sorter: FakeSorter { _ in nil }, clock: { FakeGraph.now }, calendar: ChatTestCalendar.utc)
        #expect(!inbox.isSetUp)
        await inbox.finishSignIn(TeamsTokens(access: "AT-SECRET", refresh: "RT-SECRET", expiresAt: FakeGraph.now.addingTimeInterval(3600),
                                             scopes: TeamsSettings.baseScopes, tenantId: "TEN-1"), asked: TeamsSettings.baseScopes)
        #expect(inbox.isSetUp)
        #expect(keychain.get(TeamsSettings.accessTokenItem) == "AT-SECRET")
        #expect(keychain.get(TeamsSettings.refreshTokenItem) == "RT-SECRET")
        #expect(inbox.settings.account == TeamsAccount(userId: "UME", name: "Higor Alves", email: "higor@acme.com", tenantId: "TEN-1", tenantName: "Acme"))
        let everything = defaults.dictionaryRepresentation().compactMap { $0.value as? Data }.map { String(decoding: $0, as: UTF8.self) }.joined()
        #expect(!everything.contains("AT-SECRET") && !everything.contains("RT-SECRET"), "tokens never in defaults")
        #expect(wire.calls(prefix: "/me").first?.headers["Authorization"] == "Bearer AT-SECRET")

        inbox.signOut()
        #expect(keychain.get(TeamsSettings.accessTokenItem) == nil && keychain.get(TeamsSettings.refreshTokenItem) == nil)
        #expect(!inbox.isSetUp)
        #expect(inbox.state == .notSetUp)
    }

    @Test func anExpiredTokenOrA401IsRenewedOnceWithTheRefreshToken() async throws {
        let fake = FakeGraph()
        fake.refuseFirst = true
        let wire = GraphWire(route: { fake.answer($0) })
        let inbox = TeamsInboxTests.make(wire: wire)
        #expect(await inbox.poll())
        let refresh = wire.calls.filter { $0.path.hasSuffix("/oauth2/v2.0/token") }
        #expect(refresh.count == 1, "one renewal")
        #expect(refresh.first?.form["grant_type"] == "refresh_token")
        #expect(refresh.first?.form["refresh_token"] == "RT-1")
        #expect(refresh.first?.form["scope"] == TeamsSettings.baseScopes.joined(separator: " "))
        #expect(inbox.state == .connected)

        // Microsoft refuses the refresh token too: sign in again, and the loop stops.
        let gone = FakeGraph()
        gone.refuseAll = true
        let wire2 = GraphWire(route: { gone.answer($0) })
        let stuck = TeamsInboxTests.make(wire: wire2)
        #expect(await stuck.poll() == false)
        guard case .failed = stuck.state else { Issue.record("not failed"); return }
        #expect(!stuck.isSetUp, "a refused refresh token is forgotten")
    }
}
