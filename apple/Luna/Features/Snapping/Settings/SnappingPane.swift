import SwiftUI
import LunaDesign
import AppKit
import BuddyEngine

/// A tab of Settings → Snapping, in the order the switch shows them.
enum SnappingTab: String, CaseIterable, Identifiable, Hashable, Sendable {
    case palette, shortcuts, desks, layouts, behaviour

    var id: String { rawValue }

    var title: String {
        switch self {
        case .palette:   "Palette"
        case .shortcuts: "Shortcuts"
        case .desks:     "Desks"
        case .layouts:   "Layouts"
        case .behaviour: "Behaviour"
        }
    }

    var symbol: String {
        switch self {
        case .palette:   "square.grid.2x2"
        case .shortcuts: "keyboard"
        case .desks:     "rectangle.3.group"
        case .layouts:   "rectangle.split.3x1"
        case .behaviour: "slider.horizontal.3"
        }
    }
}

/// Settings → Snapping: what the palette shows, the shortcuts, desks, your
/// own layouts and how it all behaves, one tab at a time on a switch in the
/// buddy's theme (`ThemedSegments`, as the Agents window and Assistant have
/// it: a stock segmented picker goes grey the moment the window is not key).
///
/// The App Store build has none of it: a sandboxed app cannot move another
/// app's windows, and the pane says so instead.
struct SnappingPane: View {
    @Bindable var service: SnapService
    @State private var tab: SnappingTab
    /// What the system says, which apps and displays there are, read live
    /// unless a snapshot sets them.
    private let granted: Bool?
    private let edgeTiling: Bool?
    private let running: @MainActor () -> [AppChoice]
    private let installed: @Sendable () async -> [AppChoice]
    private let screens: @MainActor () -> [DeskScreen]

    init(service: SnapService = .shared, tab: SnappingTab? = nil, granted: Bool? = nil, edgeTiling: Bool? = nil,
         running: @escaping @MainActor () -> [AppChoice] = { AppChoice.running() },
         installed: @escaping @Sendable () async -> [AppChoice] = { await Task.detached { AppChoice.installed() }.value },
         screens: @escaping @MainActor () -> [DeskScreen] = { DeskService.liveScreens() }) {
        self.service = service
        self.granted = granted
        self.edgeTiling = edgeTiling
        self.running = running
        self.installed = installed
        self.screens = screens
        _tab = State(initialValue: tab ?? Self.firstTab(hasPermission: granted ?? service.hasPermission))
    }

    /// The tabs the pane has: all five where windows can be moved, none in
    /// the App Store build.
    nonisolated static func tabs(available: Bool) -> [SnappingTab] {
        available ? SnappingTab.allCases : []
    }

    /// Where the pane opens: on Behaviour until Accessibility is given, since
    /// nothing else in it does anything before then; on the palette after.
    nonisolated static func firstTab(hasPermission: Bool) -> SnappingTab {
        hasPermission ? .palette : .behaviour
    }

    nonisolated static let unavailableNotice = "Window snapping is not available in the App Store build."
    nonisolated static let unavailableReason = "Moving another app's windows needs the Accessibility API, which a sandboxed app cannot use."

    private static let segments: [ThemedSegment<SnappingTab>] = SnappingTab.allCases.map {
        ThemedSegment(id: $0, label: $0.title)
    }

    var body: some View {
        let tabs = Self.tabs(available: service.isAvailable)
        VStack(alignment: .leading, spacing: 12) {
            if tabs.isEmpty {
                unavailable
            } else {
                ThemedSegments(segments: Self.segments.filter { tabs.contains($0.id) }, selection: $tab)
                    .padding(.bottom, 6)
                content
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch tab {
        case .palette:   PaletteTab(service: service)
        case .shortcuts: ShortcutsTab(service: service)
        case .desks:     DesksTab(service: service, screens: screens)
        case .layouts:   LayoutsTab(service: service)
        case .behaviour:
            BehaviourTab(service: service, granted: granted, edgeTiling: edgeTiling, running: running, installed: installed)
        }
    }

    private var unavailable: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsCard {
                SettingsRow(title: Self.unavailableNotice, symbol: "exclamationmark.triangle") { EmptyView() }
            }
            SettingsFootnote(text: Self.unavailableReason)
        }
    }
}
