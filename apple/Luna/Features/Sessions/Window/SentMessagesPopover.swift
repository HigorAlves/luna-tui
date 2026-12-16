import SwiftUI
import LunaDesign

/// Sent messages (GxComposer.dc.html, pin 4): the search, This session | All, and a row per prompt
/// with Jump and Put back. Nothing is sent from here.
struct SentMessagesPopover: View {
    let sessions: [AgentSession]
    let current: UUID?
    /// Shows the prompt in its thread, selecting its session first.
    let onJump: (UUID, UUID) -> Void
    /// Fills the composer with the words.
    let onPutBack: (String) -> Void
    @State private var query = ""
    @State private var scope: SentMessages.Scope = .session
    @State private var hovered: String?
    @FocusState private var fieldFocused: Bool

    var body: some View {
        let rows = SentMessages.rows(sessions, current: current, scope: scope, query: query)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(SentMessages.searchPrompt, text: $query).textFieldStyle(.plain).focused($fieldFocused)
                }
                .font(.system(size: 12))
                .padding(.horizontal, 8).frame(height: 26)
                .background(SettingsTheme.tile, in: .rect(cornerRadius: 7, style: .continuous))
                ThemedSegments(segments: [ThemedSegment(id: SentMessages.Scope.session, label: "This session"),
                                          ThemedSegment(id: SentMessages.Scope.all, label: "All")],
                               selection: $scope, raised: true, labelSize: 11)
                    .fixedSize()
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            Divider()
            if rows.isEmpty {
                Text(query.isEmpty ? SentMessages.empty : SentMessages.noMatch)
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .padding(.horizontal, 14).padding(.vertical, 12)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 1) {
                        ForEach(rows) { row(for: $0) }
                    }
                    .padding(6)
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: 340)
            }
        }
        .frame(width: 420)
        .onAppear { fieldFocused = true }
    }

    private func row(for row: SentMessages.Row) -> some View {
        let p = row.prompt
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(SentMessages.firstLine(p.text)).font(.system(size: 12.5)).lineLimit(1).truncationMode(.tail)
                Text(SentMessages.meta(p, title: scope == .all ? row.sessionTitle : nil))
                    .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Button("Jump") { onJump(row.session, p.id) }
                .buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(.secondary)
                .disabled(!SentMessages.canJump(p))
                .help(SentMessages.canJump(p) ? "Show it in its thread" : "A rewind took it out of the thread")
            Button("Put back") { onPutBack(p.text) }
                .buttonStyle(.plain).font(.system(size: 11))
                .foregroundStyle(hovered == row.id ? AnyShapeStyle(SettingsTheme.accent) : AnyShapeStyle(.secondary))
                .help("Fill the composer with it; nothing is sent")
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(hovered == row.id ? SettingsTheme.accentWash : .clear, in: .rect(cornerRadius: 8, style: .continuous))
        .contentShape(.rect)
        .onHover { if $0 { hovered = row.id } else if hovered == row.id { hovered = nil } }
    }
}
