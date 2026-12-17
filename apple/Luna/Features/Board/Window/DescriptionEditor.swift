import SwiftUI
import LunaDesign

/// A task's description, in Markdown: read as it renders, written as it is
/// typed. A click on it, or Edit, writes; Done or ⌘↩ shows it again. The
/// same text an agent reads as the ticket's brief.
struct DescriptionEditor: View {
    let text: String
    /// The inspector shows three lines; a click opens the editor. The page shows it whole.
    var lines: Int? = nil
    /// Raised by one: the page's edit key writes.
    var editRequest = 0
    /// Set by the page's edit key when the editor wasn't on screen yet: it opens as it appears, and clears it.
    var pendingEdit: Binding<Bool>? = nil
    let onChange: (String) -> Void

    @State private var editing = false
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TaskHeading(title: "Description") {
                if editing {
                    Text("Markdown").font(.system(size: 10.5)).foregroundStyle(.tertiary)
                    Button("Done") { finish() }.keyboardShortcut(.return, modifiers: .command)
                        .buttonStyle(.plain).font(.system(size: 11.5)).foregroundStyle(SettingsTheme.accent)
                } else {
                    Button("Edit") { begin() }.buttonStyle(.plain).font(.system(size: 11.5)).foregroundStyle(SettingsTheme.accent)
                }
            }
            if editing {
                TextEditor(text: $draft)
                    .font(.system(size: 12.5, design: .monospaced)).lineSpacing(3)
                    .scrollContentBackground(.hidden)
                    .focused($focused)
                    .frame(minHeight: 260)
                    .padding(8)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(SettingsTheme.accent.opacity(0.6)))
                    .onChange(of: draft) { _, v in onChange(v) }
                    .onKeyPress(.escape) { finish(); return .handled }
                Text("# Heading · **bold** · *italic* · `code` · - list · [link](https://…) · ```code block```")
                    .font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.tertiary)
            } else if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Button { begin() } label: {
                    Text("Describe the task. Markdown works; an agent reads this as its brief.")
                        .font(.system(size: 12.5)).foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else if let lines {
                // Plain and cut short beside the board, as the study draws it; a click edits.
                Text(text.replacingOccurrences(of: "\n", with: " "))
                    .font(.system(size: 12.5)).foregroundStyle(.primary.opacity(0.8)).lineSpacing(2)
                    .lineLimit(lines).truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture { begin() }
                    .help("Click to edit")
            } else {
                MarkdownView(text: text, baseSize: 12.5, tint: .primary, lineSpacing: 3, codeFill: Color.primary.opacity(0.07))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { begin() }
                    .help("Double-click to edit")
            }
        }
        .onChange(of: editRequest) { _, _ in if !editing { begin() } }
        .onAppear { if pendingEdit?.wrappedValue == true { pendingEdit?.wrappedValue = false; if !editing { begin() } } }
    }

    private func begin() {
        draft = text
        editing = true
        focused = true
    }

    private func finish() {
        editing = false
        focused = false
    }
}
