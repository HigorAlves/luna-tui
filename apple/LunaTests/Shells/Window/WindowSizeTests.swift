import AppKit
import SwiftUI
import Testing
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Luna's window is the user's to size: choosing a mode never moves it. Each case hosts the real `AgentsView` in the
/// window `openAgents` builds, drives it through the navigator and compares the window's frame with the size it was
/// given. What Jira holds (no machine, a machine with no site, a site with issues) is the case's.
@MainActor
@Suite(.serialized, .tags(.ui))
struct WindowSizeTests {
    enum Jira: String, CaseIterable { case noMachine, notSetUp, issues }

    private let nav = BoardNavigator.shared

    func seed(_ jira: Jira) {
        switch jira {
        case .noMachine:
            JiraStore.shared.preview(nil)
        case .notSetUp:
            JiraStore.shared.preview(JiraMachineReads(state: .notSetUp), machine: StubJiraMachine())
        case .issues:
            let site = "acme.atlassian.net"
            let me = JiraAccount(accountId: "H1", displayName: "Higor Alves", email: nil, timeZone: "America/Sao_Paulo")
            JiraStore.shared.preview(JiraMachineReads(sites: [JiraSiteFacts(site: site, account: me, readAt: Date())],
                                                      assigned: JiraFixture.assigned.map { var i = $0; i.site = site; return i },
                                                      state: .connected, readAt: Date()), machine: StubJiraMachine())
            JiraWindow.shared.selected = JiraFixture.assigned.first?.id
        }
    }

    func reset() {
        JiraStore.shared.preview(nil)
        JiraWindow.shared.selected = nil
    }

    /// Lays out and draws every 20 ms until the window's frame and its content's fitting size are the
    /// same on three passes in a row. A window that never settles fails the test after 2 s.
    func settle(_ window: NSWindow, sourceLocation: SourceLocation = #_sourceLocation) async {
        func look() -> [CGFloat] {
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            let fit = window.contentView?.fittingSize ?? .zero
            return [window.frame.width, window.frame.height, fit.width, fit.height]
        }
        var last = look(), same = 0
        let limit = Date().addingTimeInterval(2)
        while same < 2 {
            guard Date() < limit else { Issue.record("the window never settled", sourceLocation: sourceLocation); return }
            try? await Task.sleep(for: .milliseconds(20))
            let now = look()
            same = now == last ? same + 1 : 0
            last = now
        }
    }

    private var steps: [(String, () -> Void)] {
        [("jira", { nav.showJira() }), ("machine", { nav.showMachine() }), ("git", { nav.showGit() }),
         ("sessions", { nav.show(session: "none") }), ("inbox", { nav.showInbox() }), ("today", { nav.showToday() }),
         ("jira again", { nav.showJira() }),
         ("task page", { nav.show(task: BoardStore.shared.addTask(title: "A task whose page opens", column: BoardStage.triage.rawValue, project: nil).id) })]
    }

    @Test(arguments: Jira.allCases, [true, false])
    func switchingModesNeverResizesTheWindow(jira: Jira, atMinimum: Bool) async {
        seed(jira)
        let size = atMinimum ? AgentsView.minSize : AgentsView.openSize
        let window = AgentsView.makeWindow()
        window.setContentSize(size)
        window.orderBack(nil)
        defer { window.orderOut(nil); window.contentViewController = nil; reset(); nav.pageTask = nil; BoardStore.shared.update { $0 = Board() } }
        await settle(window)
        let content = window.contentRect(forFrameRect: window.frame).size
        #expect(content == size, "\(jira) at \(size): the window opened at \(content)")
        for (name, go) in steps {
            go()
            await settle(window)
            #expect(window.contentRect(forFrameRect: window.frame).size == size,
                    "\(name), Jira \(jira) at \(size): the window became \(window.contentRect(forFrameRect: window.frame).size)")
        }
    }
}

extension WindowSizeTests {
    /// The user's case: the window sits on Sessions, a machine connected, and Jira is chosen.
    @Test(arguments: Jira.allCases)
    func choosingJiraFromSessionsNeverGrowsTheWindow(jira: Jira) async {
        seed(jira)
        BoardNavigator.shared.show(session: "none")
        let window = AgentsView.makeWindow()
        window.setContentSize(AgentsView.minSize)
        window.orderBack(nil)
        defer { window.orderOut(nil); window.contentViewController = nil; reset() }
        await settle(window)
        #expect(window.contentRect(forFrameRect: window.frame).size == AgentsView.minSize)
        BoardNavigator.shared.showJira()
        await settle(window)
        #expect(window.contentRect(forFrameRect: window.frame).size == AgentsView.minSize, "Jira \(jira): the window became \(window.contentRect(forFrameRect: window.frame).size)")
    }
}

/// Luna's window on Jira, light and dark, at the minimum size and at a normal one. Opt-in:
/// `TEST_RUNNER_LUNA_SNAPSHOT_DIR=/some/dir xcodebuild … test -only-testing:LunaTests/WindowSizeSnapshot`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"] != nil), .tags(.snapshot))
struct WindowSizeSnapshot {
    @Test(arguments: [true, false])
    func jira(atMinimum: Bool) async throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"]!)
        let site = "acme.atlassian.net"
        let me = JiraAccount(accountId: "H1", displayName: "Higor Alves", email: nil, timeZone: "America/Sao_Paulo")
        JiraStore.shared.preview(JiraMachineReads(sites: [JiraSiteFacts(site: site, account: me, readAt: Date())],
                                                  assigned: JiraFixture.assigned.map { var i = $0; i.site = site; return i },
                                                  state: .connected, readAt: Date()), machine: StubJiraMachine())
        JiraWindow.shared.selected = JiraFixture.assigned.first?.id
        defer { JiraStore.shared.preview(nil); JiraWindow.shared.selected = nil }
        BoardNavigator.shared.showJira()
        for dark in [false, true] {
            let window = AgentsView.makeWindow()
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.setContentSize(atMinimum ? AgentsView.minSize : AgentsView.openSize)
            window.orderBack(nil)
            for _ in 0..<5 { try await Task.sleep(for: .milliseconds(150)); window.contentView?.layoutSubtreeIfNeeded(); window.displayIfNeeded() }
            let view = try #require(window.contentView)
            let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            try #require(rep.representation(using: .png, properties: [:])).write(to: dir.appendingPathComponent("jira-\(atMinimum ? "minimum" : "normal")-\(dark ? "dark" : "light").png"))
            window.orderOut(nil); window.contentViewController = nil
        }
    }
}

/// The mode switch as Xcode's navigator bar, light and dark: the real window's sidebar top with each mode
/// picked (Git counting 3), and the five picks at the sidebar's narrowest. Opt-in, as `WindowSizeSnapshot`:
/// `TEST_RUNNER_LUNA_SNAPSHOT_DIR=/some/dir xcodebuild … test -only-testing:LunaTests/ModeBarSnapshot`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"] != nil), .tags(.snapshot))
struct ModeBarSnapshot {
    private let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"] ?? "/")

    private func png(_ view: NSView, crop: CGRect? = nil, _ name: String) throws {
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        var image = try #require(rep.cgImage)
        if let crop {
            let scale = CGFloat(image.width) / view.bounds.width
            image = try #require(image.cropping(to: CGRect(x: crop.minX * scale, y: crop.minY * scale, width: crop.width * scale, height: crop.height * scale)))
        }
        try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])).write(to: dir.appendingPathComponent(name + ".png"))
    }

    @Test func theSidebarTopInEachMode() async throws {
        let nav = BoardNavigator.shared
        let go: [(AgentsView.Mode, () -> Void)] = [(.board, { nav.showToday(); nav.band = .board }), (.inbox, { nav.showInbox() }), (.sessions, { nav.show(session: "none") }),
                                                   (.git, { nav.showGit() }), (.jira, { nav.showJira() }), (.machine, { nav.showMachine() })]
        for dark in [false, true] {
            let window = AgentsView.makeWindow()
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.setContentSize(AgentsView.minSize)
            window.orderBack(nil)
            defer { window.orderOut(nil); window.contentViewController = nil }
            for (mode, show) in go {
                show()
                for _ in 0..<4 { try await Task.sleep(for: .milliseconds(150)); window.contentView?.layoutSubtreeIfNeeded(); window.displayIfNeeded() }
                try png(try #require(window.contentView), crop: CGRect(x: 0, y: 0, width: AgentsView.sidebarWidth.ideal, height: 110),
                        "modebar-window-\(mode.rawValue)-\(dark ? "dark" : "light")")
            }
        }
    }

    @Test func theFivePicksAtTheNarrowestSidebar() async throws {
        let modes = AgentsView.modes(gitBadge: 3)
        for dark in [false, true] {
            let host = NSHostingView(rootView: VStack(spacing: 10) {
                ForEach(modes) { one in WindowModeSwitch(modes: modes, selection: .constant(one.mode)) }
            }
            .padding(.horizontal, 10).padding(.vertical, 12).frame(width: AgentsView.sidebarWidth.min).background(SidebarGround())
            .environment(\.colorScheme, dark ? .dark : .light).lunaEnvironment())
            host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            host.frame = CGRect(x: 0, y: 0, width: AgentsView.sidebarWidth.min, height: ceil(host.fittingSize.height))
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(200))
            try png(host, "modebar-220-\(dark ? "dark" : "light")")
            window.contentView = nil
        }
    }
}
