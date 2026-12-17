import SwiftUI
import LunaDesign

/// Ask Luna's last word, at glance height: the buddy's line once the plan
/// ran, with one Undo for the whole group and Save as desk; or what Luna will
/// not do and where the user does it; or why it could not.
///
/// The buddy's name is its voice in `theme.island`, as in the chat; what
/// lights is `SnapAccent`. State colours stay their own.
struct AskDoneView: View {
    let ask: AskController
    let accent: SnapAccent
    let theme: BuddyTheme
    let buddyName: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(IslandState.self) private var islandState

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch ask.phase {
            case let .done(line, undoable, canSave): done(line, undoable: undoable, canSave: canSave)
            case .refused(let refusal): refused(refusal)
            case .failed(let line): failed(line)
            default: EmptyView()
            }
        }
        .foregroundStyle(Color.white.opacity(0.94))
        .padding(.leading, IslandConst.contentLeading - 10)
        .padding(.trailing, 18)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .animation(Motion.fade(reduceMotion), value: ask.phase)
    }

    private func voice(_ line: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(buddyName.uppercased()).font(.system(size: 9, weight: .bold)).foregroundStyle(Color(hex: theme.island))
            Text(line).font(.system(size: 13)).foregroundStyle(Color(hex: "#C9CCD2")).lineLimit(2)
        }
    }

    private func done(_ line: String, undoable: Bool, canSave: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            voice(line)
            HStack(spacing: 7) {
                if undoable { PrimaryButton("Undo ⌃⌥Z") { Task { await ask.undo() } } }
                if canSave { SecondaryButton("Save as desk") { Task { await ask.saveDesk() } } }
                Spacer()
                Text("esc").font(.system(size: 10.5)).foregroundStyle(AskIslandView.faint)
            }
        }
    }

    private func refused(_ refusal: Refusal) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(refusal.message, systemImage: "hand.raised").font(.system(size: 13, weight: .medium))
            Text(refusal.whereToDoIt).font(.system(size: 12)).foregroundStyle(AskIslandView.secondary)
            HStack {
                SecondaryButton("OK") { ask.close() }
                Spacer()
                Text("esc").font(.system(size: 10.5)).foregroundStyle(AskIslandView.faint)
            }
        }
    }

    private func failed(_ line: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            voice(line)
            HStack(spacing: 7) {
                // No engine: Settings → Assistant is where one is chosen.
                if line == AskController.needsEngine {
                    SecondaryButton("Settings…") {
                        ask.close()
                        islandState.openSettings(at: .assistant)
                    }
                } else {
                    SecondaryButton("OK") { ask.close() }
                }
                Spacer()
                Text("esc").font(.system(size: 10.5)).foregroundStyle(AskIslandView.faint)
            }
        }
    }
}
