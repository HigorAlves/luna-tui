import SwiftUI
import LunaDesign

extension AgentsView.Mode {
    /// The switch's order, left to right: Sessions first, then the board and the Inbox beside it. ⌘1–⌘6 follow it.
    nonisolated static let ordered: [Self] = [.sessions, .board, .inbox, .git, .jira, .machine]

    nonisolated var name: String {
        switch self {
        case .board: "Board"
        case .inbox: "Inbox"
        case .sessions: "Sessions"
        case .git: "Git"
        case .jira: "Jira"
        case .machine: "Harness"
        }
    }

    /// Its glyph in the switch, an SF Symbol.
    nonisolated var symbol: String {
        switch self {
        case .board: "rectangle.split.3x1"
        case .inbox: "tray"
        case .sessions: "bubble.left.and.text.bubble.right"
        case .git: "arrow.triangle.branch"
        case .jira: "ticket"
        case .machine: "server.rack"
        }
    }

    /// The digit after ⌘ that picks it.
    nonisolated var key: Int { (Self.ordered.firstIndex(of: self) ?? 0) + 1 }

    /// What the glyph says on hover: its name and its key.
    nonisolated var help: String { "\(name) ⌘\(key)" }
}

/// One mode in the switch, with what it counts (the Inbox's asks, Git's pull requests that need you).
struct WindowModeItem: Identifiable, Equatable, Sendable {
    let mode: AgentsView.Mode
    var badge: Int? = nil
    /// The badge in words, for VoiceOver: "3 pull requests need you".
    var said: String? = nil
    var id: AgentsView.Mode { mode }
}

/// The window's mode switch, as Xcode's navigator bar draws it: a glyph per
/// mode in one row spread across the sidebar, the picked one in the theme's
/// accent and the rest secondary, a count on a glyph's corner. Each says its
/// name and key on hover; VoiceOver reads the name, and ⇥ reaches each one
/// with Full Keyboard Access.
struct WindowModeSwitch: View {
    let modes: [WindowModeItem]
    @Binding var selection: AgentsView.Mode
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Xcode's hit target.
    nonisolated static let target: CGFloat = 28
    /// Half a traffic light, and the room under the lights before the row.
    nonisolated static let lightRadius: CGFloat = 7
    nonisolated static let underLights: CGFloat = 10

    /// The row's top from the window's top: just under the traffic lights, wherever macOS puts them, never under the
    /// hidden toolbar's height (that left a band of nothing between the lights and the row). In full screen, near the top.
    nonisolated static func top(lights: TrafficLightsMetrics?) -> CGFloat {
        lights.map { $0.centerY + lightRadius + underLights } ?? underLights
    }
    nonisolated static let glyphSize: CGFloat = 14

    enum Ink: Equatable, Sendable { case accent, secondary }

    /// The picked glyph in the accent, the others secondary.
    nonisolated static func ink(_ mode: AgentsView.Mode, selection: AgentsView.Mode) -> Ink { mode == selection ? .accent : .secondary }

    /// The corner's count, nil for none.
    nonisolated static func badgeText(_ count: Int?) -> String? {
        guard let count, count > 0 else { return nil }
        return count > 99 ? "99+" : "\(count)"
    }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(modes) { item in
                let on = item.mode == selection
                Button { selection = item.mode } label: {
                    Image(systemName: item.mode.symbol)
                        .font(.system(size: Self.glyphSize, weight: on ? .semibold : .regular))
                        .foregroundStyle(Self.ink(item.mode, selection: selection) == .accent ? AnyShapeStyle(SettingsTheme.accent) : AnyShapeStyle(.secondary))
                        .frame(width: Self.target, height: Self.target)
                        .overlay(alignment: .topTrailing) {
                            if let text = Self.badgeText(item.badge) {
                                Text(text).font(.system(size: 9, weight: .bold)).monospacedDigit()
                                    .foregroundStyle(SettingsTheme.onAccent)
                                    .padding(.horizontal, 3.5).frame(minWidth: 13, minHeight: 13)
                                    .background(SettingsTheme.accent, in: Capsule())
                                    .fixedSize()
                                    .offset(x: 5, y: -1)
                            }
                        }
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help(item.mode.help)
                .accessibilityLabel(item.mode.name)
                .accessibilityValue(item.said ?? "")
                .accessibilityAddTraits(on ? .isSelected : [])
                .frame(maxWidth: .infinity)
            }
        }
        .frame(height: Self.target)
        .animation(Motion.press(reduceMotion), value: selection)
    }
}
