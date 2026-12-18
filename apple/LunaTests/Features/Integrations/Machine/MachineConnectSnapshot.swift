import AppKit
import LunaDesign
import SwiftUI
import Testing
@testable import Luna
import LunaCore
@testable import BuddyEngine

/// The one "Connect a Harness" state: its words, and its card drawn alone and in each screen that is the machine's.
struct MachineConnectCardTests {
    @Test func oneWordingForEveryScreen() {
        #expect(MachineConnectCard.title == "Connect a Harness" && MachineConnectCard.button == "Set up ›")
        #expect(MachineConnectCard.line("The board") == "The board is the Harness's. Set its address and token, and Luna shows what it keeps. Sessions, focus and the calendar work without it.")
        #expect(MachineConnectCard.line("Pull requests", plural: true).hasPrefix("Pull requests are the Harness's."))
    }
}

/// Renders the card and the screens that show it, light and dark, to PNGs. Git's and Jira's own screens are in
/// `GitSnapshot` and `JiraMachineSnapshot`.
/// Opt-in: `TEST_RUNNER_LUNA_SNAPSHOT_DIR=/some/dir xcodebuild … test -only-testing:LunaTests/MachineConnectSnapshot`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"] != nil), .tags(.snapshot))
struct MachineConnectSnapshot {
    private func draw(_ view: some View, _ name: String, width: CGFloat, height: CGFloat? = nil) throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"]!)
        for dark in [false, true] {
            NSAppearance.current = NSAppearance(named: dark ? .darkAqua : .aqua)
            let hosting = NSHostingView(rootView: view.frame(width: width, height: height).background(SettingsTheme.page).tint(SettingsTheme.accent).lunaEnvironment())
            hosting.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            hosting.frame = CGRect(origin: .zero, size: hosting.fittingSize)
            hosting.layoutSubtreeIfNeeded()
            let rep = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            try #require(rep.representation(using: .png, properties: [:])).write(to: dir.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
        }
    }

    @Test func theCard() throws {
        try draw(MachineConnectCard(subject: "The board"), "card", width: 520, height: 260)
        try draw(MachineConnectCard(subject: "These settings", plural: true, layout: .row).padding(24), "card-row", width: 556)
    }

    /// The page for each reason, as a screen of the window draws it.
    @Test func theUnavailablePage() throws {
        typealias H = HarnessUnavailable
        let board = H.Subject(name: "The board")
        let cases: [(H.Reason, H.Facts, String)] = [
            (.offline, .init(isSetUp: true, connection: .down, problem: .unreachable("The Harness isn't running at 127.0.0.1:4318."), address: "127.0.0.1:4318"), "offline"),
            (.tokenRefused, .init(isSetUp: true, connection: .down, problem: .tokenRefused("The Harness refused Luna's token."), address: "h.example.com"), "token"),
            (.trying, .init(isSetUp: true, connection: .connecting, problem: .unreachable("The Harness isn't running at 127.0.0.1:4318."), address: "127.0.0.1:4318"), "trying"),
            (.unread, .init(isSetUp: true, connection: .live, screenProblem: "The board couldn't be read: 500.", address: "127.0.0.1:4318"), "unread"),
        ]
        for (reason, facts, name) in cases {
            try draw(HarnessUnavailablePage(page: H.page(reason, subject: board, facts: facts), tryAgain: {}, openSettings: {}), "page-\(name)", width: 1100, height: 720)
        }
    }

    @Test func eachScreen() throws {
        let connection = MachineConnection.shared
        let was = connection.isSetUp
        defer { connection.isSetUp = was }
        try draw(BoardView(selectedTask: .constant(nil), filter: .constant(.init()), onOpenSession: { _ in }), "board", width: 1100, height: 520)
        try draw(InboxSlackView(board: Board(), onOpen: { _ in }), "slack-tab", width: 1100, height: 420)
        connection.isSetUp = false
        try draw(MachineModeView(), "machine-mode", width: 1100, height: 420)
        try draw(MachineGroupPane(pane: .machineJira, state: .hidden).padding(24), "settings-pane", width: 556)
    }
}
