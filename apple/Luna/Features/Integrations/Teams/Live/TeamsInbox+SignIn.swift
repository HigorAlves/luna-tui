import Foundation
import LunaCore
import Observation
import AppKit

// The sign-in, tokens and settings edits of `TeamsInbox`.
@MainActor
extension TeamsInbox {
    /// Signed in and `integrations.teams` is on (Labs): Luna can read. Off,
    /// Teams is as if never set up; the tokens stay in the Keychain.
    var isSetUp: Bool { isEnabled() && hasTokens }

    /// Teams' Inbox tab and the sidebar's line: once signed in, or while
    /// Microsoft refused the sign-in it had; never with the flag off.
    var showsTab: Bool {
        isEnabled() && InboxTeams.shows(signedIn: isSetUp, state: state, hasAccount: settings.account != nil)
    }

    var accessToken: String? {
        let t = defaults == nil ? heldAccess : keychain.get(TeamsSettings.accessTokenItem)
        return t?.isEmpty == false ? t : nil
    }

    var refreshToken: String? {
        let t = defaults == nil ? heldRefresh : keychain.get(TeamsSettings.refreshTokenItem)
        return t?.isEmpty == false ? t : nil
    }

    func keep(_ tokens: TeamsTokens) {
        if defaults == nil {
            heldAccess = tokens.access
            if let r = tokens.refresh { heldRefresh = r }
        } else {
            keychain.set(TeamsSettings.accessTokenItem, value: tokens.access)
            if let r = tokens.refresh { keychain.set(TeamsSettings.refreshTokenItem, value: r) }
        }
        hasTokens = true
        settings.tokenExpires = tokens.expiresIn.map { clock().addingTimeInterval($0) } ?? tokens.expiresAt
        if !tokens.scopes.isEmpty { settings.granted = tokens.scopes }
        if settings.has(.channelRead) { settings.channelsRefused = false }
        saveSettings()
    }

    func forgetTokens() {
        if defaults == nil { heldAccess = nil; heldRefresh = nil } else {
            keychain.remove(TeamsSettings.accessTokenItem)
            keychain.remove(TeamsSettings.refreshTokenItem)
        }
        hasTokens = false
        settings.tokenExpires = nil
    }

    func auth() -> TeamsAuth {
        TeamsAuth(clientId: settings.effectiveClientId, tenant: settings.effectiveTenant, transport: transport, sleep: sleep,
                  now: { Date() })
    }

    /// Sign in (or ask again for more): Microsoft's device code. The code
    /// shows in Settings; Microsoft's page opens only from your click
    /// (`openVerification`). `channels` also asks for ChannelMessage.Read.All.
    func startSignIn(channels: Bool = false) {
        guard !settings.effectiveClientId.isEmpty else {
            signIn = .failed("Enter your Client ID first: How to register Luna in Azure says where it is.")
            return
        }
        signingIn?.cancel()
        signIn = .asking
        let wantsChannels = channels || settings.has(.channelRead)
        let scopes = settings.scopes(channels: wantsChannels)
        let auth = auth()
        signingIn = Task { [weak self] in
            do {
                let code = try await auth.start(scopes: scopes)
                guard let self, !Task.isCancelled else { return }
                self.signIn = .code(code)
                let tokens = try await auth.poll(code)
                guard !Task.isCancelled else { return }
                await self.finishSignIn(tokens, asked: scopes)
            } catch is CancellationError {
                return
            } catch {
                guard let self, !Task.isCancelled else { return }
                if wantsChannels, case TeamsAuthError.needsAdmin = error { self.settings.channelsRefused = true; self.saveSettings() }
                self.signIn = .failed(error.localizedDescription)
            }
        }
    }

    /// A sign-in's tokens: who you are, then a read.
    func finishSignIn(_ tokens: TeamsTokens, asked: [String]) async {
        keep(tokens)
        settings.asked = asked
        saveSettings()
        signIn = nil
        do {
            let client = self.client()
            let me = try await client.me()
            let org = try? await client.organization()
            let domain = me.email.split(separator: "@").last.map(String.init) ?? ""
            settings.account = TeamsAccount(userId: me.id, name: me.name, email: me.email,
                                            tenantId: tokens.tenantId ?? org?.id ?? settings.account?.tenantId ?? "",
                                            tenantName: org.map(\.name).flatMap { $0.isEmpty ? nil : $0 } ?? domain)
            saveSettings()
            state = .connected
            problem = nil
            refused = false
            failures = 0
            if live { configurationChanged() } else { _ = await poll(force: true) }
        } catch {
            take(error)
        }
    }

    func cancelSignIn() {
        signingIn?.cancel()
        signingIn = nil
        signIn = nil
    }

    /// Microsoft's page, in your browser: only from your click, never in the test host.
    func openVerification() {
        guard !HookServer.isTestHost, case .code(let code) = signIn else { return }
        NSWorkspace.shared.open(code.verificationURL)
    }

    /// Sign out, after the pane's confirmation: both tokens leave the
    /// Keychain, who you were and what was read are forgotten. Your rules stay.
    func signOut() {
        loop?.cancel()
        loop = nil
        cancelSignIn()
        forgetTokens()
        settings.account = nil
        settings.granted = []
        settings.asked = []
        settings.channelsRefused = false
        saveSettings()
        items = [:]
        cursors = TeamsCursors()
        seen = [:]
        members = [:]
        teams = nil
        people = []
        channelChoices = []
        presence = nil
        lastRead = nil
        lastReadNew = 0
        problem = nil
        backOffUntil = nil
        slow = false
        refused = false
        failures = 0
        channelFailures = [:]
        fillFailures = [:]
        fillTried = []
        emails = [:]
        save()
        recompute(notify: false)
        state = .notSetUp
    }

    /// The token for a call: renewed a minute before it runs out.
    func currentToken() async throws -> String {
        guard isEnabled() else { throw TeamsError.signInNeeded("Microsoft Teams is off in Labs.") }
        guard let access = accessToken else { throw TeamsError.signInNeeded("Sign in to Teams first.") }
        if let ends = settings.tokenExpires, clock().addingTimeInterval(Self.renewAhead) >= ends { return try await renewToken() }
        return access
    }

    /// One renewal at a time, with the refresh token. Microsoft refusing it
    /// (or the client) → sign in again; Microsoft out of reach (offline, its
    /// 5xx, a timeout) → a failed read, tried again later with the same token.
    func renewToken() async throws -> String {
        if let running = renewing { return try await running.value }
        guard let refresh = refreshToken else { throw TeamsError.signInNeeded("Teams needs you to sign in again.") }
        let auth = auth()
        let scopes = settings.asked.isEmpty ? settings.scopes(channels: false) : settings.asked
        let task = Task<String, Error> { @MainActor [weak self] in
            do {
                let tokens = try await auth.refresh(refresh, scopes: scopes)
                self?.keep(tokens)
                return tokens.access
            } catch let e as TeamsAuthError {
                switch e {
                case .signInAgain:
                    self?.forgetTokens()
                    throw TeamsError.signInNeeded(e.localizedDescription)
                case .failed(let words):
                    throw TeamsError.failed(words)
                case .declined, .expired, .refused, .needsAdmin:
                    throw TeamsError.signInNeeded(e.localizedDescription)
                }
            }
        }
        renewing = task
        defer { renewing = nil }
        return try await task.value
    }

    func client(transport: TeamsTransport? = nil) -> TeamsClient {
        TeamsClient(token: { [weak self] in
            guard let self else { throw CancellationError() }
            return try await self.currentToken()
        }, renew: { [weak self] in
            guard let self else { throw CancellationError() }
            return try await self.renewToken()
        }, transport: transport ?? self.transport, sleep: sleep)
    }

    /// Edits the switches, the lists and the rules.
    func editSettings(_ change: (inout TeamsSettings) -> Void) {
        var next = settings
        change(&next)
        guard next != settings else { return }
        if next.rules != settings.rules {
            let edited = next.rules
            rules.edit { $0 = edited }
        }
        let reads = next.readEveryMinutes != settings.readEveryMinutes || next.channels != settings.channels || next.enabled != settings.enabled
        settings = next
        saveSettings()
        recompute(notify: false)
        if reads, live, !reading { configurationChanged() }
    }

    /// Mark read on asks for Chat.ReadWrite when it isn't there yet: a sign-in from this click.
    func setMarkRead(_ on: Bool) {
        editSettings { $0.markRead = on }
        if on, isSetUp, !settings.has(.markRead) { startSignIn() }
    }

    func saveSettings() {
        defaults?.set(try? JSONEncoder().encode(settings), forKey: Self.settingsKey)
    }
}
