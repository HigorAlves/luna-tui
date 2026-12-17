import SwiftUI
import LunaDesign

/// From Claude Code and Codex (Labs: Session tools), in the detail pane as
/// GxSidebar's card draws it: the sessions started outside Luna, read only,
/// newest first, ticked to Show in Luna; the next message resumes one here.
struct OutsideSessionsView: View {
    let reader: OutsideSessionsReader
    /// The ids of the sessions Luna already has: never listed.
    let skipping: Set<String>
    var onShow: ([OutsideSession]) -> Void
    var onBack: () -> Void
    @State private var picked: Set<String> = []

    var body: some View {
        let listed = reader.listed(skipping: skipping)
        VStack(spacing: 0) {
            WindowBand {
                Image(systemName: "square.and.arrow.down").foregroundStyle(.secondary)
                Text("From Claude Code and Codex").font(.system(size: 13, weight: .semibold))
                Text(reader.reading ? "Reading…" : "\(listed.count) found").font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
            } trailing: {
                Button("Back", action: onBack).buttonStyle(InspectorButtonStyle(tone: .grey))
                    .keyboardShortcut(.cancelAction)
                    .help("Back to the session (esc)")
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Sessions started outside Luna, read from ~/.claude/projects and Codex's thread list. Read only: nothing is written to them, and nothing leaves this Mac.")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(listed) { s in
                            Toggle(isOn: Binding(get: { picked.contains(s.id) }, set: { on in
                                if on { picked.insert(s.id) } else { picked.remove(s.id) }
                            })) {
                                HStack(spacing: 8) {
                                    Text(s.title).font(.system(size: 12.5)).lineLimit(1)
                                    Spacer(minLength: 8)
                                    Text(OutsideSessions.line(s)).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                            .toggleStyle(GreenCheckboxStyle())
                            .padding(.vertical, 4)
                            .help(s.folder)
                        }
                    }
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(WindowChrome.raised, in: .rect(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.07)))
                    HStack(spacing: 10) {
                        Button(OutsideSessions.showLabel(picked.count)) {
                            onShow(listed.filter { picked.contains($0.id) })
                            picked = []
                        }
                        .buttonStyle(InspectorButtonStyle(tone: .primary))
                        .disabled(picked.isEmpty)
                        Text("Its next message resumes it here").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    .padding(.top, 4)
                }
                .padding(.horizontal, 28).padding(.vertical, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .overlay {
                if reader.hasRead, !reader.reading, listed.isEmpty {
                    ContentUnavailableView("Nothing outside Luna", systemImage: "square.and.arrow.down",
                                           description: Text("No Claude Code transcript or Codex thread that Luna isn't already showing."))
                }
            }
        }
        // Read when shown, never watched; again only when a minute old.
        .task { await reader.read(skipping: skipping, ifOlderThan: 60) }
    }
}
