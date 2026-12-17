import SwiftUI
import LunaDesign
import BuddyEngine

/// The bigger editor (GxComposer.dc.html, pin 31; Labs: Session tools): ⌘⇧E in the box opens the draft
/// in a sheet at the window's size, numbered line by line, with what the message runs on under it.
/// ↩ is a new line here; ⌘↩ sends, as Send does, and esc keeps the words in the box.
struct PromptEditorSheet: View {
    @Binding var draft: String
    /// What the message runs on, as the box's chips say it ("Opus 5.5 · High · Standard").
    let runsOn: String
    let canSend: (String) -> Bool
    let onSend: () -> Void
    let onClose: () -> Void
    @FocusState private var focused: Bool

    /// The gutter's numbers, one per line of the text (wrapped lines take one number).
    nonisolated static func lineNumbers(_ text: String) -> String {
        let count = max(1, text.split(separator: "\n", omittingEmptySubsequences: false).count)
        return (1...count).map(String.init).joined(separator: "\n")
    }

    var body: some View {
        let font = Font.system(size: AgentTypography.current.body, design: .monospaced)
        VStack(spacing: 0) {
            HStack {
                Text("Message").font(.system(size: 13, weight: .semibold))
                Spacer()
                Text(runsOn).font(.system(size: 12)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            Divider()
            ScrollView {
                HStack(alignment: .top, spacing: 10) {
                    Text(Self.lineNumbers(draft)).font(font).foregroundStyle(.tertiary)
                        .multilineTextAlignment(.trailing).frame(minWidth: 24, alignment: .trailing)
                        .padding(.top, 8)
                    TextEditor(text: $draft).font(font).scrollDisabled(true).scrollContentBackground(.hidden)
                        .focused($focused)
                        .frame(maxWidth: .infinity, minHeight: 300, alignment: .topLeading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 16).padding(.vertical, 8)
            }
            .background(SettingsTheme.page)
            Divider()
            HStack(spacing: 10) {
                HStack(spacing: 4) { ListKeycap("↩"); Text("new line") }
                HStack(spacing: 4) { ListKeycap("⌘↩"); Text("send") }
                Spacer()
                Button("Close", action: onClose).keyboardShortcut(.cancelAction)
                Button { onSend() } label: { Label("Send", systemImage: "arrow.up") }
                    .buttonStyle(.borderedProminent).tint(SettingsTheme.accent)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!canSend(draft))
            }
            .font(.system(size: 11)).foregroundStyle(.secondary)
            .padding(.horizontal, 16).padding(.vertical, 10)
        }
        .frame(minWidth: 640, idealWidth: 900, minHeight: 460, idealHeight: 680)
        .onAppear { focused = true }
    }
}

/// The session's note (pin 33): the user's own words about it, shown as a chip over the box and edited
/// in a small popover. Never sent; kept with the session (`SavedSession.note`).
struct SessionNoteChip: View {
    let note: String?
    let onSave: (String) -> Void
    @State private var editing = false
    @State private var text = ""

    var body: some View {
        Button { text = note ?? ""; editing = true } label: {
            HStack(spacing: 5) {
                Image(systemName: "note.text").font(.system(size: 10))
                Text(note.map { "Note · \($0)" } ?? "Note").lineLimit(1).truncationMode(.tail)
            }
            .font(.system(size: 11.5))
            .foregroundStyle(note == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(Color(hex: BotState.approval.hex).mix(with: .black, by: 0.45)))
            .padding(.horizontal, 8).frame(height: 22)
            .background(note == nil ? AnyShapeStyle(.clear) : AnyShapeStyle(Color(hex: BotState.approval.hex).opacity(0.14)),
                        in: .rect(cornerRadius: 6, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .frame(maxWidth: 320, alignment: .leading)
        .help("A note for you about this session: it is never sent")
        .popover(isPresented: $editing, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Note").font(.system(size: 13, weight: .semibold))
                TextField("Yours only: never sent to the agent", text: $text, axis: .vertical)
                    .textFieldStyle(.roundedBorder).lineLimit(1...5)
                    .onSubmit { onSave(text); editing = false }
                HStack {
                    if note != nil { Button("Remove") { onSave(""); editing = false } }
                    Spacer()
                    Button("Save") { onSave(text); editing = false }.keyboardShortcut(.defaultAction)
                }
                .controlSize(.small)
            }
            .padding(12).frame(width: 300)
        }
    }
}
