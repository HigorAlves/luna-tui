import Testing
import LunaDesign
import SwiftUI
import AppKit
@testable import Luna
import LunaCore

/// Renders Settings → Snapping's tabs to PNGs, light and dark, for a person
/// to compare with the plan's Settings mockup and the other panes. Drawn
/// through an `NSHostingView`: the pickers and menus are AppKit controls.
/// Every service reads a throwaway defaults suite, so nothing of the user's
/// is shown or written. Opt-in:
/// `TEST_RUNNER_LUNA_SNAPSHOT_DIR=/some/dir xcodebuild … test -only-testing:LunaTests/SnappingPaneSnapshot`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"] != nil), .tags(.snapshot))
struct SnappingPaneSnapshot {

    private let displays = ["Built-in Retina Display", "Studio Display"]
    private let running = [AppChoice(id: "com.apple.Terminal", name: "Terminal"),
                           AppChoice(id: "com.apple.Safari", name: "Safari")]

    private func service() -> SnapService {
        let name = "SnappingPaneSnapshot-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        let s = SnapService(defaults: defaults, persists: false)
        s.displayNames = { [displays] in displays }
        return s
    }

    /// A tab with the pane's switch above it, set on that tab: for a tab
    /// opened in a state the pane cannot be handed.
    private struct Opened<Content: View>: View {
        let tab: SnappingTab
        @ViewBuilder let content: Content

        var body: some View {
            VStack(alignment: .leading, spacing: 12) {
                ThemedSegments(segments: SnappingTab.allCases.map { ThemedSegment(id: $0, label: $0.title) },
                               selection: .constant(tab))
                    .padding(.bottom, 6)
                content
            }
        }
    }

    private func write(_ pane: some View, _ name: String) throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"]!)
        for (look, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            // As the Settings window lays a pane out: its title, 28 pt in,
            // on the buddy's page, 540 pt wide beside the sidebar.
            let view = VStack(alignment: .leading, spacing: 12) {
                Text("Snapping").font(.system(size: 22, weight: .bold)).padding(.bottom, 8)
                pane
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 18)
            .frame(width: 540, alignment: .topLeading)
            .background(SettingsTheme.page)
            .tint(SettingsTheme.accent)
            let hosting = NSHostingView(rootView: view.lunaEnvironment())
            hosting.appearance = NSAppearance(named: appearance)
            hosting.frame = CGRect(origin: .zero, size: hosting.fittingSize)
            hosting.layoutSubtreeIfNeeded()
            let rep = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            let png = try #require(rep.representation(using: .png, properties: [:]))
            try png.write(to: dir.appendingPathComponent("snapping-\(name)-\(look).png"))
        }
    }

    @Test func palette() throws {
        let s = service()
        let review = SnapLayout(name: "Review",
                                zones: [.init(col: 0, row: 0, cols: 6, rows: 12), .init(col: 6, row: 0, cols: 12, rows: 12),
                                        .init(col: 18, row: 0, cols: 6, rows: 6), .init(col: 18, row: 6, cols: 6, rows: 6)],
                                shortcut: KeyboardShortcut(keyCode: 15, modifiers: [.control, .option]))
        s.layouts = [review]
        s.slots = s.slots.placing(.custom(review.id), at: 6)
        try write(SnappingPane(service: s, tab: .palette, granted: true, edgeTiling: false), "palette")
    }

    @Test func shortcuts() throws {
        let s = service()
        let store = try LunaStore(mode: .local(.testHost), inMemory: true)
        let desks = DeskService(context: { store.mainContext }, windows: { [] }, screens: { [] },
                                apply: { _, _ in .noWindow })
        desks.save(name: "Coding", slot: 1)
        s.attachDesks(desks)
        try write(SnappingPane(service: s, tab: .shortcuts, granted: true, edgeTiling: false), "shortcuts")
    }

    /// Left Half's ⌃⌥← taken by macOS or another app: its row says so.
    @Test func shortcutsWithOneRefused() throws {
        let s = service()
        s.bindHotkeys = { _, _ in [.command(.left): .system] }
        s.rebindShortcuts()
        try write(SnappingPane(service: s, tab: .shortcuts, granted: true, edgeTiling: false), "shortcuts-refused")
    }

    // MARK: - Desks

    private let builtIn = DeskScreen(frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
                                     usable: CGRect(x: 0, y: 25, width: 1512, height: 944), name: "Built-in Retina Display")
    private let studio = DeskScreen(frame: CGRect(x: 1512, y: -458, width: 2560, height: 1440),
                                    usable: CGRect(x: 1512, y: -433, width: 2560, height: 1400), name: "Studio Display")

    private func window(_ id: CGWindowID, _ bundle: String, _ name: String, _ bounds: CGRect) -> CandidateWindow {
        CandidateWindow(pid: pid_t(id), windowID: id, bundleId: bundle, ownerName: name, bounds: bounds, layer: 0)
    }

    /// The plan's desks, saved from windows set out by hand on a laptop
    /// with a studio display to its right.
    @Test func desks() throws {
        let s = service()
        let store = try LunaStore(mode: .local(.testHost), inMemory: true)
        let windows = Box<[CandidateWindow]>([])
        let screens = [builtIn, studio]
        let desks = DeskService(context: { store.mainContext }, windows: { windows.value }, screens: { screens },
                                apply: { _, _ in .noWindow })
        let xcode = "com.apple.dt.Xcode", terminal = "com.apple.Terminal", safari = "com.apple.Safari"
        windows.value = [window(1, xcode, "Xcode", CGRect(x: 0, y: 25, width: 1008, height: 944)),
                         window(2, terminal, "Terminal", CGRect(x: 1008, y: 25, width: 504, height: 944)),
                         window(3, safari, "Safari", CGRect(x: 1512, y: -433, width: 2560, height: 1400))]
        let coding = try #require(desks.save(name: "Coding", slot: 1))
        windows.value = [window(3, safari, "Safari", CGRect(x: 0, y: 25, width: 756, height: 944)),
                         window(1, xcode, "Xcode", CGRect(x: 756, y: 25, width: 756, height: 944)),
                         window(4, "com.tinyspeck.slackmacgap", "Slack", CGRect(x: 3432, y: -433, width: 640, height: 1400))]
        let review = try #require(desks.save(name: "Review", slot: 2))
        windows.value = [window(5, "us.zoom.xos", "zoom.us", CGRect(x: 378, y: 120, width: 756, height: 700))]
        desks.save(name: "Call", slot: 0)
        desks.setOpenMissingApps(coding.id, true)
        desks.setOfferOnConnect(review.id, true)
        s.attachDesks(desks)
        try write(SnappingPane(service: s, tab: .desks, granted: true, edgeTiling: false, screens: { screens }), "desks")

        let nothing = try LunaStore(mode: .local(.testHost), inMemory: true)
        let none = DeskService(context: { nothing.mainContext }, windows: { [] }, screens: { screens },
                               apply: { _, _ in .noWindow })
        let empty = service()
        empty.attachDesks(none)
        try write(SnappingPane(service: empty, tab: .desks, granted: true, edgeTiling: false, screens: { screens }), "desks-empty")
    }

    // MARK: - Layouts

    /// Review drawn as the plan's mockup has it, zone C selected; two more
    /// layouts in the list.
    @Test func layouts() throws {
        let s = service()
        let review = SnapLayout(name: "Review",
                                zones: [.init(col: 0, row: 0, cols: 6, rows: 12), .init(col: 6, row: 0, cols: 12, rows: 12),
                                        .init(col: 18, row: 0, cols: 6, rows: 6), .init(col: 18, row: 6, cols: 6, rows: 6)],
                                shortcut: KeyboardShortcut(keyCode: 15, modifiers: [.control, .option]))
        let streaming = SnapLayout(name: "Streaming",
                                   zones: [.init(col: 0, row: 0, cols: 16, rows: 9), .init(col: 16, row: 0, cols: 8, rows: 12)],
                                   shortcut: nil)
        let editors = SnapLayout(name: "Two editors",
                                 zones: [.init(col: 0, row: 0, cols: 12, rows: 12), .init(col: 12, row: 0, cols: 12, rows: 12)],
                                 shortcut: nil)
        s.bindHotkeys = { _, _ in [:] }
        s.layouts = [review, streaming, editors]
        s.slots = s.slots.placing(.custom(review.id), at: 6)
        try write(Opened(tab: .layouts) { LayoutsTab(service: s, layout: review.id, zone: 2) }, "layouts")
    }

    @Test func behaviour() throws {
        let s = service()
        let cards = s.cards
        func size(_ name: String) -> AppRule.Target {
            AppRulesSection.sizes(cards: cards).first { $0.name == name }!.target
        }
        s.rules = [
            AppRule(bundleId: "com.apple.Terminal", appName: "Terminal", target: size("Right Third"),
                    display: .windowsOwn, when: .everyNewWindow),
            AppRule(bundleId: "com.tinyspeck.slackmacgap", appName: "Slack", target: size("Right Sidebar"),
                    display: .named("Studio Display"), when: .firstWindow),
            AppRule(bundleId: "com.apple.mail", appName: "Mail", target: size("Center"),
                    display: .named("Built-in Retina Display"), when: .firstWindow),
        ]
        s.sessionEditor = "com.apple.dt.Xcode"
        try write(SnappingPane(service: s, tab: .behaviour, granted: true, edgeTiling: true,
                               running: { [running] in running }, installed: { [] }), "behaviour")
    }

    @Test func behaviourBeforeThePermission() throws {
        try write(SnappingPane(service: service(), granted: false, edgeTiling: false,
                               running: { [running] in running }, installed: { [] }), "behaviour-not-granted")
    }
}
