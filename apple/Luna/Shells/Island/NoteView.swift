import SwiftUI
import LunaDesign

/// A one-line message the island shows for a moment and then closes on
/// (`IslandState.noteMessage`), set beside the buddy.
struct NoteView: View {
    var state: IslandState

    var body: some View {
        Text(state.noteMessage ?? "")
            .font(.system(size: 15, weight: .semibold))
            .padding(.leading, 98)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background { CardBackground(wash: nil) }
    }
}

// MARK: - Integration card (Home's left card while an integration is focused)
