import Testing
import LunaDesign
import SwiftUI
import AppKit
@testable import Luna
import LunaCore
@testable import BuddyEngine

/// Renders Settings → Chat → Microsoft Teams to PNGs, to compare with
/// `TeamsSettings.dc.html`: signed in with channels waiting on the admin
/// (light and dark), a failed read and a refused sign-in, and not signed in
/// with Microsoft's code showing. Drawn
/// through an `NSHostingView` (the fields and pop-ups are AppKit's). The
/// inbox is held in memory and answers nothing: no network.
/// Opt-in: `TEST_RUNNER_LUNA_SNAPSHOT_DIR=/some/dir xcodebuild … test -only-testing:LunaTests/TeamsSettingsSnapshot`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"] != nil), .tags(.snapshot))
struct TeamsSettingsSnapshot {
    private static let nowhere = TeamsTransport { _ in throw CancellationError() }

    private func ask(_ id: String, _ p: ChatPriority, flag: TeamsFlag? = nil, kind: TeamsItemKind = .groupChat) -> TeamsItem {
        TeamsItem(id: id, kind: kind, place: TeamsPlace(kind: .group, id: id, name: "Release sync"),
                  author: TeamsAuthor(id: "U\(id)", name: "Carla Borges", isApp: false), text: "Can we cut beta.15 today?",
                  messageId: id, at: Date().addingTimeInterval(-120), flag: flag,
                  triage: ChatTriage(priority: p, category: .question, expectsReply: true, summary: "", why: "", by: .rules),
                  arrivedAt: Date())
    }

    private func signedIn() -> TeamsInbox {
        let rules = ChatRulesStore(defaults: nil)
        rules.edit {
            $0.vips = [ChatPerson(name: "Mika Kato", email: "mika@acme.com"), ChatPerson(name: "João Rocha"),
                       ChatPerson(name: "Carla Borges", email: "carla@acme.com", teamsId: "A3")]
            $0.alwaysP0 = ["crash", "outage", "security"]
        }
        let inbox = TeamsInbox(defaults: nil, live: false, transport: Self.nowhere, rules: rules)
        inbox.editSettings {
            $0.clientId = "6731de76-14a6-49ae-97bc-6eba6914391e"
            $0.account = TeamsAccount(userId: "UME", name: "Higor Alves", email: "higor@acme.com", tenantId: "TEN", tenantName: "Acme")
            $0.granted = TeamsSettings.baseScopes
            $0.channels = [TeamsChannelRef(teamId: "T1", channelId: "C1", team: "Platform", channel: "releases"),
                           TeamsChannelRef(teamId: "T1", channelId: "C2", team: "Platform", channel: "incidents"),
                           TeamsChannelRef(teamId: "T2", channelId: "C3", team: "Design", channel: "luna")]
            $0.muted = [TeamsChannelRef(teamId: "T3", channelId: "C4", team: "General", channel: "random")]
            $0.sortTheRest = true
        }
        // A token held in memory, so the pane's load asks the transport (which answers nothing) instead of failing.
        inbox.adopt(TeamsTokens(access: "AT", refresh: "RT", expiresAt: Date().addingTimeInterval(3600), scopes: TeamsSettings.baseScopes,
                                tenantId: "TEN"), account: inbox.settings.account)
        inbox.preview(state: .connected, signedIn: true,
                      items: [ask("a", .p0, flag: .urgent, kind: .channelPost), ask("b", .p1, flag: .important), ask("c", .p2, kind: .meetingChat), ask("d", .p2)],
                      presence: TeamsPresence(availability: "Busy"), lastRead: Date().addingTimeInterval(-40), lastReadNew: 3)
        return inbox
    }

    private func notSignedIn() -> TeamsInbox {
        let inbox = TeamsInbox(defaults: nil, live: false, transport: Self.nowhere)
        inbox.editSettings { $0.clientId = "6731de76-14a6-49ae-97bc-6eba6914391e" }
        inbox.preview(state: .notSetUp, signedIn: false,
                      signIn: .code(TeamsDeviceCode(deviceCode: "D", userCode: "F7KQ-29XM", verificationURL: URL(string: "https://microsoft.com/devicelogin")!,
                                                    expiresIn: 900, interval: 5, message: "")))
        return inbox
    }

    private func write(_ view: some View, _ name: String, dark: Bool) throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"]!)
        let page = VStack(alignment: .leading, spacing: 12) {
            Text("Microsoft Teams").font(.system(size: 22, weight: .bold)).padding(.bottom, 8)
            view
        }
        let hosting = NSHostingView(rootView: page.padding(28).frame(width: 556).background(SettingsTheme.page).tint(SettingsTheme.accent).lunaEnvironment())
        hosting.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        hosting.frame = CGRect(origin: .zero, size: hosting.fittingSize)
        hosting.layoutSubtreeIfNeeded()
        let rep = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        let png = try #require(rep.representation(using: .png, properties: [:]))
        try png.write(to: dir.appendingPathComponent("\(name).png"))
    }

    @Test func renderSignedInWithChannelsWaitingOnTheAdminLightAndDark() throws {
        for dark in [false, true] {
            try write(TeamsSettingsPane(inbox: signedIn(), flash: { _ in }, showsHowTo: false), "teams-settings-\(dark ? "dark" : "light")", dark: dark)
        }
    }

    @Test func renderAFailedReadSignedInAndASignInMicrosoftRefused() throws {
        let failing = signedIn()
        failing.preview(state: .failed("/me/chats: The Internet connection appears to be offline."), signedIn: true,
                        presence: TeamsPresence(availability: "Busy"), lastRead: Date().addingTimeInterval(-300))
        try write(TeamsSettingsPane(inbox: failing, flash: { _ in }, showsHowTo: false), "teams-settings-failed", dark: false)
        let gone = signedIn()
        gone.preview(state: .failed("Microsoft asks you to sign in again (invalid_grant)."), signedIn: false)
        try write(TeamsSettingsPane(inbox: gone, flash: { _ in }, showsHowTo: false), "teams-settings-sign-in-again", dark: true)
    }

    @Test func renderNotSignedInShowingTheCode() throws {
        try write(TeamsSettingsPane(inbox: notSignedIn(), flash: { _ in }, showsHowTo: true), "teams-settings-sign-in", dark: false)
    }
}
