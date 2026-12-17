import SwiftUI
import LunaDesign

/// Previous sessions (Labs: Session tools), in the detail pane: the sessions
/// Close kept, newest closed first, each with Restore and Delete for good
/// (which asks first). GxSidebar's card, at the width of the pane.
struct PreviousSessionsView: View {
    let previous: [SavedSession]
    let keepDays: Int?
    var onRestore: (UUID) -> Void
    var onDelete: (UUID) -> Void
    var onBack: () -> Void
    @State private var deleting: SavedSession?

    var body: some View {
        VStack(spacing: 0) {
            WindowBand {
                Image(systemName: "clock.arrow.circlepath").foregroundStyle(.secondary)
                Text("Previous sessions").font(.system(size: 13, weight: .semibold))
                Text(PreviousSessions.keptLine(count: previous.count, keepDays: keepDays))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
            } trailing: {
                Button("Back", action: onBack).buttonStyle(InspectorButtonStyle(tone: .grey))
                    .keyboardShortcut(.cancelAction)
                    .help("Back to the session (esc)")
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(previous, id: \.id) { row($0) }
                    Text("Close moves a session here with its model, mode and folder; Restore brings it back where it was. Delete for good asks first. Settings → Sessions sets how long they're kept.")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 6)
                }
                .padding(.horizontal, 28).padding(.vertical, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .overlay {
                if previous.isEmpty {
                    ContentUnavailableView("Nothing closed", systemImage: "clock.arrow.circlepath",
                                           description: Text("A session you close waits here, with Restore."))
                }
            }
        }
        .confirmationDialog("Delete “\(deleting?.title ?? "")” for good?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Delete for good", role: .destructive) { if let d = deleting { onDelete(d.id) }; deleting = nil }
            Button("Cancel", role: .cancel) { deleting = nil }
        } message: {
            Text("It leaves Luna. Claude Code's and Codex's own transcripts are never touched.")
        }
    }

    private func row(_ s: SavedSession) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(s.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Text([URL(fileURLWithPath: s.cwd).lastPathComponent, AgentKind(rawValue: s.kind)?.displayName,
                      s.closedAt.map { PreviousSessions.closedLine($0, now: Date()) }].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Button("Restore") { onRestore(s.id) }.buttonStyle(InspectorButtonStyle(tone: .grey))
            Button { deleting = s } label: { Image(systemName: "trash") }
                .buttonStyle(InspectorButtonStyle(tone: .plain, ink: .secondary))
                .help("Delete for good…")
                .accessibilityLabel("Delete for good")
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(WindowChrome.raised, in: .rect(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.07)))
    }
}
