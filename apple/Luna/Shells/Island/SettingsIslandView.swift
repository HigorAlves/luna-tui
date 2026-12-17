import SwiftUI
import LunaDesign
import BuddyEngine

/// Quick settings, behind the gear: sound, auto-close, the buddy, and what
/// each connection knows. Everything else is one click away in Settings
/// (docs/design/island/island-redesign.html, "Quick settings").
struct SettingsIslandView: View {
    @Bindable var state: IslandState
    /// Where the chat's next answer would come from.
    var assistant: AssistantService = .shared

    private var accent: Color { Color(hex: state.theme.island) }

    private var statuses: [ConnectionStatus] {
        let followed = Dictionary(uniqueKeysWithValues: Integration.shown()
            .filter { $0 != .github && state.activeIntegrations.contains($0.agentId) }
            .map { ($0, $0.isConfigured) })
        return ConnectionStatus.all(sessions: state.claudeSessions.count,
                                    modInstalled: state.modInstalled,
                                    chat: assistant.nextRoute,
                                    calendar: state.calendarAccess,
                                    githubLogin: state.githubSnapshot?.login,
                                    followed: followed)
    }

    var body: some View {
        CardBackground(wash: nil) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: state.soundEnabled ? "speaker.wave.2.fill" : "speaker.slash.fill")
                        .font(.system(size: 12)).foregroundColor(Color(hex: IslandStyle.quietHex)).frame(width: 16)
                    Text("Sound").font(.system(size: 12)).foregroundColor(Color(hex: "#C5C8CD"))
                    Toggle("Sound", isOn: $state.soundEnabled)
                        .toggleStyle(.switch).labelsHidden().controlSize(.mini).tint(accent)
                    Slider(value: $state.soundVolume, in: 0...0.2)
                        .controlSize(.mini).tint(accent).frame(width: 84)
                        .opacity(state.soundEnabled ? 1 : 0.4)
                        .disabled(!state.soundEnabled)
                    Spacer(minLength: 8)
                    Text("Auto-close").font(.system(size: 11)).foregroundColor(Color(hex: IslandStyle.quietHex))
                    autoClose
                }
                .frame(height: 26)

                HStack(spacing: 10) {
                    Image(systemName: "person.fill").font(.system(size: 11)).foregroundColor(Color(hex: IslandStyle.quietHex)).frame(width: 16)
                    Text("Buddy").font(.system(size: 12)).foregroundColor(Color(hex: "#C5C8CD"))
                    Text(state.buddySettings.buddy.displayName).font(.system(size: 12, weight: .medium)).foregroundStyle(accent)
                    Button("Change…") { state.openSettings(at: .buddy) }
                        .buttonStyle(.plain).font(.system(size: 11)).foregroundColor(Color(hex: "#6E7276"))
                    Spacer(minLength: 8)
                    Button("Open Settings") { NotificationCenter.default.post(name: .openFullSettings, object: nil) }
                        .buttonStyle(.plain)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(Color(hex: "#F3F7FC"))
                        .padding(.horizontal, 10).padding(.vertical, 3)
                        .background(Color.white.opacity(0.10), in: .capsule)
                }
                .frame(height: 26)

                // More connections than the card is wide: the row scrolls, and
                // its right edge fades to say so.
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(Array(statuses.enumerated()), id: \.offset) { _, s in
                            Button { go(s.action) } label: { StatusBadge(status: s) }
                                .buttonStyle(.plain)
                                .help(s.ok ? "Open \(s.name)" : "Fix \(s.name)")
                        }
                    }
                    .padding(.leading, 2)
                    .padding(.trailing, 24)
                }
                .frame(height: 26)
                .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.9),
                                             .init(color: .clear, location: 1)],
                                     startPoint: .leading, endPoint: .trailing))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
        }
        .padding(.leading, IslandConst.contentLeading - 10)
    }

    /// 10, 15 or 30 seconds, or Off. A value set in Settings that is none of
    /// these shows as itself, so nothing goes unlit.
    private var autoClose: some View {
        let options: [(String, Double)] = [("10s", 10), ("15s", 15), ("30s", 30), ("Off", 0)]
        let custom = !options.contains { $0.1 == state.autoCloseInterval }
        return HStack(spacing: 2) {
            if custom { segment("\(Int(state.autoCloseInterval))s", on: true) {} }
            ForEach(options, id: \.1) { label, value in
                segment(label, on: state.autoCloseInterval == value) { state.autoCloseInterval = value }
            }
        }
        .padding(2)
        .background(Color.white.opacity(0.06), in: .rect(cornerRadius: 8))
    }

    private func segment(_ label: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 10.5))
                .foregroundColor(on ? Color(hex: "#F3F7FC") : Color(hex: IslandStyle.quietHex))
                .padding(.horizontal, 7).padding(.vertical, 2)
                .background(on ? Color(hex: "#2A2D33") : .clear, in: .rect(cornerRadius: 6))
        }
        .buttonStyle(.plain)
    }

    private func go(_ action: ConnectionStatus.Action) {
        switch action {
        case .settings(let pane): state.openSettings(at: pane)
        case .tab(let tab): state.open(tab)
        case .integration(let i): state.openIntegration(i)
        }
    }
}

struct StatusBadge: View {
    let status: ConnectionStatus

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(status.ok ? Color(hex: BotState.finished.hex) : Color(hex: BotState.error.hex))
                .frame(width: 6, height: 6)
            Text(status.name).font(.system(size: 10.5, weight: .medium)).foregroundColor(Color(hex: "#C5C8CD"))
            if !status.detail.isEmpty {
                Text(status.detail).font(.system(size: 10.5)).foregroundColor(Color(hex: IslandStyle.quietHex))
            }
        }
        .fixedSize()
    }
}

// MARK: - Color extension (lighten)
