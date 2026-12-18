import AppKit
import LunaDesign
import LunaMachine
import SwiftUI
import Testing
@testable import Luna
import LunaCore

/// Renders the machine's credentials card and its sheets to PNGs, light and dark. Nothing is asked of a network.
/// Opt-in: `TEST_RUNNER_LUNA_SNAPSHOT_DIR=/some/dir xcodebuild … test -only-testing:LunaTests/MachineCredentialsSnapshot`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"] != nil), .tags(.snapshot))
struct MachineCredentialsSnapshot {
    private let machine = FakeMachine()
    private nonisolated static let acme = #"{"teamId":"T1","teamName":"Acme","userId":"U1","userName":"higor"}"#

    private func desk() -> CredentialDesk {
        CredentialDesk(.slack) { [machine] in MachineClient(transport: machine, tokenPath: "/nowhere", token: { "t" }) }
    }

    private func draw(_ view: some View, _ name: String, width: CGFloat? = 500) throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"]!)
        for dark in [false, true] {
            let hosting = NSHostingView(rootView: view.frame(width: width, alignment: .leading).padding(width == nil ? 0 : 24).background(SettingsTheme.page).tint(SettingsTheme.accent).lunaEnvironment())
            hosting.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            hosting.frame = CGRect(origin: .zero, size: hosting.fittingSize)
            hosting.layoutSubtreeIfNeeded()
            let rep = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            try #require(rep.representation(using: .png, properties: [:])).write(to: dir.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
        }
    }

    private func card(_ desk: CredentialDesk) -> some View {
        MachineCredentialsCard(desk: desk, title: "Slack workspaces", symbol: "bubble.left", flash: { _ in })
    }

    @Test func cards() async throws {
        machine.credentials(FakeMachine.credential("a", kind: .slack, identity: Self.acme),
                            #"{"id":"env-slack","kind":"slack","set":true,"last4":"77c1","source":"env","host":"slack.com","identity":{"teamId":"T2","teamName":"Globex","userId":"U9","userName":"higor.alves"},"scopes":null,"updatedAt":null,"problem":{"code":"missing_scope","message":"Slack says the token lacks search:read"}}"#,
                            FakeMachine.credential("b", kind: .slack, last4: nil))
        let d = desk()
        await d.load()
        try draw(card(d), "credentials")

        machine.answer("POST /settings/credentials/a/test", 200, #"{"ok":false,"error":"unauthorized","message":"Slack refused the token (invalid_auth)"}"#)
        await d.test("a")
        try draw(card(d), "credentials-failed")
        machine.answer("POST /settings/credentials/a/test", 200, #"{"ok":true,"identity":\#(Self.acme),"scopes":[],"expiresAt":null}"#)
        await d.test("a")
        try draw(card(d), "credentials-tested")
        machine.fail("GET /settings/credentials", .cannotConnectToHost)
        await d.load()
        try draw(card(d), "credentials-offline")
    }

    @Test func emptyAndSheets() async throws {
        machine.credentials()
        let d = desk()
        await d.load()
        try draw(card(d), "credentials-empty")
        try draw(MachineCredentialForm(kind: .slack, title: "Add a workspace", place: "the Luna machine on this Mac", verb: "Add", close: {}, send: { _ in }), "credentials-add", width: nil)
        try draw(MachineCredentialForm(kind: .jira, title: "Add a site", place: "the Luna machine at host.example", verb: "Add", close: {}, send: { _ in }), "credentials-add-jira", width: nil)
    }
}
