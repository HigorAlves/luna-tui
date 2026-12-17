import Foundation
import LunaCore

/// Sends one request and hands back what came: Slack's transport, shared.
/// Injected, so tests answer from canned responses and nothing leaves.
typealias TeamsTransport = ChatTransport

/// What Microsoft's device code endpoint hands back: the code you type on
/// Microsoft's page, where, and how long Luna may wait.
struct TeamsDeviceCode: Equatable, Sendable {
    var deviceCode: String
    var userCode: String
    var verificationURL: URL
    var expiresIn: TimeInterval
    var interval: TimeInterval
    /// Microsoft's own sentence ("To sign in, use a web browser to open…").
    var message: String
}

/// A sign-in's tokens. The two strings only ever go to the Keychain.
struct TeamsTokens: Equatable, Sendable {
    var access: String
    var refresh: String?
    var expiresAt: Date
    /// The scopes the access token is good for, as Microsoft spelled them.
    var scopes: [String]
    /// The tenant from the id token's `tid`, when one came.
    var tenantId: String?
    /// Microsoft's `expires_in`: the engine dates it on its own clock.
    var expiresIn: TimeInterval? = nil
}

/// Sign-in's failures in words the pane shows.
enum TeamsAuthError: Error, Equatable, Sendable, LocalizedError {
    /// You said no on Microsoft's page.
    case declined
    /// The code ran out before you finished.
    case expired
    /// Microsoft didn't know the code or the client ID.
    case refused(String)
    /// Your organization needs an admin to approve a permission first (AADSTS65001, 90094, 90095).
    case needsAdmin(String)
    /// The refresh token no longer works (`invalid_grant`): sign in again.
    case signInAgain(String)
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .declined: "Sign-in was declined on Microsoft's page."
        case .expired: "The code ran out. Sign in again for a new one."
        case .refused(let w), .needsAdmin(let w), .signInAgain(let w), .failed(let w): w
        }
    }
}

/// Microsoft's OAuth 2.0 device authorization grant, by hand (no MSAL):
/// `POST login.microsoftonline.com/{tenant}/oauth2/v2.0/devicecode`, then
/// `/token` polled with `urn:ietf:params:oauth:grant-type:device_code`
/// every `interval` seconds until you finish on Microsoft's page; renewal
/// is `grant_type=refresh_token` on the same `/token`. A public client: no
/// secret, no redirect URI (learn.microsoft.com, v2-oauth2-device-code and
/// v2-oauth2-auth-code-flow, checked 2026-11-02).
struct TeamsAuth: Sendable {
    static let authority = "https://login.microsoftonline.com"
    /// RFC 8628: `slow_down` adds five seconds to the interval.
    static let slowDownStep: TimeInterval = 5

    let clientId: String
    let tenant: String
    let transport: TeamsTransport
    let sleep: @Sendable (Duration) async -> Void
    let now: @Sendable () -> Date

    init(clientId: String, tenant: String, transport: TeamsTransport = .live,
         sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) },
         now: @escaping @Sendable () -> Date = { Date() }) {
        self.clientId = clientId
        self.tenant = tenant
        self.transport = transport
        self.sleep = sleep
        self.now = now
    }

    private func endpoint(_ name: String) -> URL? {
        URL(string: "\(Self.authority)/\(tenant)/oauth2/v2.0/\(name)")
    }

    /// Asks for a code. `openid profile` come along so the id token says the tenant.
    func start(scopes: [String]) async throws -> TeamsDeviceCode {
        let all = Self.scopeString(scopes + ["openid", "profile"])
        let a = try await post("devicecode", [("client_id", clientId), ("scope", all)])
        if let e = a["error"]?.string { throw Self.error(e, a) }
        guard let device = a["device_code"]?.string, let user = a["user_code"]?.string,
              let uri = a["verification_uri"]?.string, let url = URL(string: uri) else {
            throw TeamsAuthError.failed("Microsoft's sign-in answered without a code.")
        }
        return TeamsDeviceCode(deviceCode: device, userCode: user, verificationURL: url,
                               expiresIn: TimeInterval(a["expires_in"]?.int ?? 900),
                               interval: TimeInterval(max(1, a["interval"]?.int ?? 5)),
                               message: a["message"]?.string ?? "")
    }

    /// Polls `/token` until you finish: `authorization_pending` waits the
    /// interval, `slow_down` five seconds more, `expired_token` (or the
    /// code's own end) and `authorization_declined` stop. Cancelling the
    /// task stops it too.
    func poll(_ code: TeamsDeviceCode) async throws -> TeamsTokens {
        let ends = now().addingTimeInterval(code.expiresIn)
        var interval = code.interval
        while true {
            await sleep(.milliseconds(Int(interval * 1000)))
            try Task.checkCancellation()
            guard now() < ends else { throw TeamsAuthError.expired }
            let a = try await post("token", [("grant_type", "urn:ietf:params:oauth:grant-type:device_code"),
                                             ("client_id", clientId), ("device_code", code.deviceCode)])
            switch a["error"]?.string {
            case nil: return try tokens(a)
            case "authorization_pending": continue
            case "slow_down": interval += Self.slowDownStep
            case "authorization_declined": throw TeamsAuthError.declined
            case "expired_token": throw TeamsAuthError.expired
            case let e?: throw Self.error(e, a)
            }
        }
    }

    /// A new access token (and refresh token) from the refresh token. The
    /// scopes must be the sign-in's or fewer.
    func refresh(_ refreshToken: String, scopes: [String]) async throws -> TeamsTokens {
        let a = try await post("token", [("client_id", clientId), ("grant_type", "refresh_token"),
                                         ("refresh_token", refreshToken), ("scope", Self.scopeString(scopes))])
        if let e = a["error"]?.string {
            if e == "invalid_grant" || e == "interaction_required" {
                throw TeamsAuthError.signInAgain("Microsoft asks you to sign in again (\(e)).")
            }
            throw Self.error(e, a)
        }
        var t = try tokens(a)
        if t.refresh == nil { t.refresh = refreshToken }
        return t
    }

    // MARK: - The wire

    private func post(_ name: String, _ form: [(String, String)]) async throws -> JSONValue {
        guard let url = endpoint(name) else { throw TeamsAuthError.failed("The tenant isn't a valid address: \(tenant)") }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(ChatTransport.form(form).utf8)
        let data: Data
        let response: HTTPURLResponse
        do { (data, response) = try await transport.send(request) } catch {
            if error is CancellationError || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            throw TeamsAuthError.failed("Microsoft's sign-in: \(error.localizedDescription)")
        }
        guard let json = try? JSONDecoder().decode(JSONValue.self, from: data) else {
            throw TeamsAuthError.failed("Microsoft's sign-in answered HTTP \(response.statusCode)")
        }
        // Errors come as 400 with `error`; anything else non-2xx without one is a failure.
        if !(200..<300).contains(response.statusCode), json["error"] == nil {
            throw TeamsAuthError.failed("Microsoft's sign-in answered HTTP \(response.statusCode)")
        }
        return json
    }

    private func tokens(_ a: JSONValue) throws -> TeamsTokens {
        guard let access = a["access_token"]?.string, !access.isEmpty else {
            throw TeamsAuthError.failed("Microsoft answered without a token.")
        }
        let scopes = (a["scope"]?.string ?? "").split(separator: " ").map(String.init)
        let lifetime = TimeInterval(a["expires_in"]?.int ?? 3600)
        return TeamsTokens(access: access, refresh: a["refresh_token"]?.string, expiresAt: now().addingTimeInterval(lifetime),
                           scopes: scopes, tenantId: a["id_token"]?.string.flatMap(Self.tenant(fromIdToken:)), expiresIn: lifetime)
    }

    /// The `tid` claim of an id token (ours: `openid` was asked). Read for
    /// the tenant only; Graph's access token is never opened.
    static func tenant(fromIdToken jwt: String) -> String? {
        let parts = jwt.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var b64 = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b64.count % 4 != 0 { b64 += "=" }
        guard let data = Data(base64Encoded: b64), let claims = try? JSONDecoder().decode(JSONValue.self, from: data) else { return nil }
        return claims["tid"]?.string
    }

    static func scopeString(_ scopes: [String]) -> String {
        var seen = Set<String>()
        return scopes.filter { seen.insert($0.lowercased()).inserted }.joined(separator: " ")
    }

    /// Microsoft's error, in words: an admin's consent needed, a client ID it
    /// doesn't know, or its own description.
    static func error(_ code: String, _ a: JSONValue) -> TeamsAuthError {
        let description = (a["error_description"]?.string ?? code).split(separator: "\n").first.map(String.init) ?? code
        let codes = (a["error_codes"]?.array ?? []).compactMap(\.int)
        if codes.contains(where: { [65001, 90094, 90095].contains($0) }) || description.contains("AADSTS65001")
            || description.contains("AADSTS90094") || description.contains("AADSTS90095") {
            return .needsAdmin("Your organization needs an admin to approve Luna first.")
        }
        if codes.contains(700016) || description.contains("AADSTS700016") || code == "unauthorized_client" {
            return .refused("Microsoft doesn't know that Client ID in this organization (\(code)).")
        }
        if code == "bad_verification_code" { return .refused("Microsoft didn't recognize the code.") }
        if code == "invalid_client" { return .refused("Allow public client flows in the app's Authentication settings (\(code)).") }
        return .failed("Microsoft's sign-in: \(description)")
    }
}
