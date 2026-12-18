import Testing
import LunaDesign
import SwiftUI
import AppKit
@testable import Luna
import LunaCore
@testable import BuddyEngine

/// Renders the key surfaces to PNGs, light and dark: the sheet, the x menu,
/// the palette, each prompt, the strip and the footer, in Luna's colours and
/// in a light buddy's (Sol: `keys-sol-…`). Opt-in:
/// `TEST_RUNNER_LUNA_SNAPSHOT_DIR=/some/dir xcodebuild test -only-testing:LunaTests/KeysSnapshot`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"] != nil), .tags(.snapshot))
struct KeysSnapshot {
    private func write(_ view: some View, _ name: String, width: CGFloat, height: CGFloat) throws {
        for dark in [false, true] {
            let host = NSHostingView(rootView: view.frame(width: width, height: height)
                .background(SettingsTheme.page).environment(\.colorScheme, dark ? .dark : .light).lunaEnvironment())
            host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            host.frame = NSRect(x: 0, y: 0, width: width, height: height)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.hasShadow = false
            // Caught growing into place otherwise.
            window.animationBehavior = .none
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            window.setFrameOrigin(NSPoint(x: -9000, y: -9000))
            window.orderFrontRegardless()
            RunLoop.current.run(until: Date().addingTimeInterval(0.15))
            // The card alone has no root to put its caret where the words end.
            (window.firstResponder as? NSTextView).map { $0.setSelectedRange(NSRange(location: ($0.string as NSString).length, length: 0)) }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
            let rep = try #require(Self.shown(window) ?? Self.cached(host))
            window.close()
            let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"] ?? NSTemporaryDirectory())
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try rep.representation(using: .png, properties: [:])?.write(to: dir.appending(path: "keys-\(buddy == .luna ? "" : "\(buddy.rawValue)-")\(name)-\(dark ? "dark" : "light").png"))
        }
    }

    /// The window as the screen has it, this app's own: `cacheDisplay` turns a shadow upside down.
    private static func shown(_ window: NSWindow) -> NSBitmapImageRep? {
        typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let graphics = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_NOW),
              let symbol = dlsym(graphics, "CGWindowListCreateImage") else { return nil }
        // Including this window only, without its frame.
        return unsafeBitCast(symbol, to: Capture.self)(.null, 1 << 3, UInt32(window.windowNumber), 1)
            .map { NSBitmapImageRep(cgImage: $0.takeRetainedValue()) }
    }

    private static func cached(_ host: NSView) -> NSBitmapImageRep? {
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
        host.cacheDisplay(in: host.bounds, to: rep)
        return rep
    }

    private func overlay(_ demo: KeyDeskTests.Demo, _ name: String, height: CGFloat) throws {
        try write(KeyOverlayCard(desk: demo.desk), name, width: 640, height: height)
    }

    private static var prompts: [(String, KeyPrompt)] {
        let ticket = TicketTarget(id: "t", name: "LUNA-14", seq: 1)
        func ask(_ question: String, _ verb: String, _ accepts: KeyPrompt.Accepts, _ body: KeyPrompt.Body, facts: [KeyPrompt.Fact] = [], as account: String? = nil) -> KeyPrompt {
            KeyPrompt(ticket, question: question, facts: facts, verb: verb, as: account, accepts: accepts, body: body, stillValid: { _ in true }) { _, _ in }
        }
        let levels = ["Low", "Medium", "High"].map { KeyPrompt.Option(id: $0, title: $0) }
        return [
            ("merge", .destroy(PullTarget(repo: "acme/luna-notch", number: 27, head: "a"), question: "Merge acme/luna-notch #27 into main?",
                               facts: [.init(label: "Method", value: "Squash (the repository's)"), .init(label: "Branch", value: "Deleted after")], verb: "Merge", as: "HigorAlves", tone: .plain, stillValid: { _ in true }) { _ in }),
            ("close", .destroy(PullTarget(repo: "acme/luna-notch", number: 27, head: "a"), question: "Close acme/luna-notch #27 without merging?",
                               facts: [.init(label: "Branch", value: "Stays")], verb: "Close", as: "HigorAlves", stillValid: { _ in true }) { _ in }),
            ("approve", .approve(GateTarget(ticket: ticket, gate: "g", kind: "plan"), question: "Approve the plan of LUNA-14?", facts: [.init(label: "Plan", value: "3 steps")], as: "HigorAlves", stillValid: { _ in true }) { _ in }),
            ("base", ask("Approve luna-notch's base image?", "Approve", .yOnly, .none, facts: [.init(label: "Dockerfile", value: "docker/base sha256:1a2b3c"), .init(label: "Build", value: "Runs with network access")], as: "HigorAlves")),
            ("reason", ask("Send LUNA-14 back", "Send back", .yOrReturn, .text(.init(hint: "Why; the stage reads it", needed: "Say why it goes back")), as: "HigorAlves")),
            ("choice", ask("Archive LUNA-14 because", "Archive", .yOrReturn, .pick(.init(options: [
                .init(id: "duplicate", title: "Duplicate of another ticket"), .init(id: "rejected", title: "Decided against"),
                .init(id: "no_answer", title: "Nobody answered in time"),
            ], cursor: 1)))),
            ("budget", ask("LUNA-14's design budget is spent", "Continue", .yOnly, .pick(.init(options: [
                .init(id: "fresh", title: "A fresh design budget", key: "y", verb: "Fresh"), .init(id: "off", title: "Design off for this ticket", key: "o", verb: "Design off"),
            ])))),
            ("engines", ask("Build's engine", "Set", .yOrReturn, .pick(.init(options: [
                .init(id: "claude", title: "Claude Code", detail: "Opus 5.5"), .init(id: "codex", title: "Codex", off: "not signed in"),
            ])))),
            ("jira", ask("Link LUNA-14", "Link", .yOrReturn, .pick(.init(options: [
                .init(id: "new", title: "New issue from this ticket"), .init(id: "PLAT-1", title: "PLAT-1 The rung's spinner"),
            ], cursor: 1, search: .asks("Jira issue"), query: "rung", status: "1 found")))),
            ("criteria", ask("Approve, excusing untestable criteria", "Approve", .yOrReturn, .rows(.init(rows: [
                .init(id: "1", title: "The rung holds still under Reduce Motion", chosen: 1), .init(id: "2", title: "It reads well on a projector"),
            ], cursor: 1)))),
            ("record", ask("LUNA-14's triage record", "Correct", .yOrReturn, .rows(.init(rows: [
                .init(id: "risk", title: "Risk", values: levels, chosen: 1), .init(id: "size", title: "Size", values: levels),
            ])))),
        ]
    }

    private var buddy: BuddyID { IslandState.shared.buddySettings.buddy }

    @Test(arguments: [BuddyID.luna, .sol]) func pictures(_ buddy: BuddyID) throws {
        let restore = IslandState.shared.buddySettings
        defer { IslandState.shared.buddySettings = restore }
        IslandState.shared.buddySettings = BuddySettings()
        IslandState.shared.buddySettings.buddy = buddy
        let d = KeyDeskTests.Demo()
        d.facts.state = .gate
        d.desk.show(d.source.table)
        d.press("?"); try overlay(d, "sheet", height: 620)
        d.press("?"); try overlay(d, "sheet-long", height: 620); d.desk.close()
        d.press("?", "/"); d.desk.search("order"); try overlay(d, "sheet-search", height: 620); d.desk.close()
        d.press("x"); try overlay(d, "menu", height: 320); d.desk.close()
        d.press(":"); d.desk.type("f"); d.desk.paletteTake(KeyInput(KeyStroke(.tab))); try overlay(d, "palette", height: 320)
        d.desk.type("slots x"); d.desk.run(line: "slots x"); try overlay(d, "palette-problem", height: 240); d.desk.close()
        for (name, prompt) in Self.prompts {
            d.desk.ask(prompt); try overlay(d, "prompt-\(name)", height: 360); d.desk.close()
        }
        d.desk.ask(KeyDeskTests.Demo().words()); d.press("enter"); try overlay(d, "prompt-problem", height: 360); d.desk.close()
        try write(WhichKeyStrip(prefix: KeyStroke("g"), rows: d.desk.shown.whichKey(KeyStroke("g"))) { _ in }, "strip", width: 760, height: 80)
        try write(KeyFooter(desk: d.desk), "footer", width: 900, height: 40)
        try write(KeyFooter(desk: d.desk), "footer-narrow", width: 420, height: 40)
        try write(KeyNotice(text: "gq is not a key here: gg, gs, gr"), "notice", width: 760, height: 60)
    }
}
