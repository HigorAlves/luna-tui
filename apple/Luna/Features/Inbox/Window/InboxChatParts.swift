import SwiftUI
import LunaDesign
import BuddyEngine

// The pieces the Inbox's rows share: the priority's badge and the Undo toast.

/// P0 solid red, P1 red tint, P2 grey, P3 fainter.
struct ChatPriorityBadge: View {
    let badge: InboxChat.Badge

    var body: some View {
        let red = Color(hex: BotState.error.hex)
        let (fill, ink): (Color, Color) = switch badge.style {
        case .solid: (red, .white)
        case .tint: (red.opacity(0.15), InspectorInk.removed)
        case .grey: (Color.primary.opacity(0.07), GitInk.strong)
        case .faint: (Color.primary.opacity(0.04), Color.secondary)
        }
        Text(badge.label).font(.system(size: 10, weight: .bold))
            .foregroundStyle(ink)
            .padding(.horizontal, 6).padding(.vertical, 1)
            .background(fill, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
    }
}

/// "Done: LUNA-48" with Undo, for a moment.
struct ChatUndoToast: View {
    let line: String
    let count: Int
    let onUndo: () -> Void
    let onExpire: (Int) -> Void

    var body: some View {
        HStack(spacing: 10) {
            Text(line).font(.system(size: 12)).lineLimit(1)
            Button("Undo", action: onUndo).buttonStyle(InspectorButtonStyle(tone: .tinted, height: 24))
        }
        .padding(.leading, 14).padding(.trailing, 6).padding(.vertical, 5)
        .background(WindowChrome.raised, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.1)))
        .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
        .padding(.bottom, 64)
        .transition(.opacity.combined(with: .move(edge: .bottom)))
        .task(id: count) {
            do { try await Task.sleep(for: .seconds(6)); onExpire(count) } catch {}
        }
    }
}
