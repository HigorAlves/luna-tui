import SwiftUI
import LunaDesign
import AppKit

/// Settings → Sessions → Snippets (docs/notch/SESSION-ROADMAP.md §4.15): saved
/// prompts offered under `/` in a session's composer, in every project or
/// one; their placeholders ({ticket}, {ticket.title}, {branch}, {pr},
/// {folder}) filled from the session when picked. An unknown one is named
/// in place and left for the user to fill.
struct SnippetsSection: View {
    @Environment(SnippetStore.self) private var store
    @State private var editing: PromptSnippet?

    var body: some View {
        SettingsSectionHeader(title: "Snippets", symbol: "text.quote").padding(.top, 10)
        SettingsCard {
            if store.all.isEmpty {
                SettingsRow(title: "No snippets yet", symbol: "text.quote",
                            subtitle: "Save a prompt you send often; type / in a session to use it.") {
                    Button("New snippet…") { editing = PromptSnippet(name: "", text: "") }.controlSize(.small)
                }
            } else {
                ForEach(store.all) { s in
                    SettingsRow(title: s.name, symbol: s.folder == nil ? "text.quote" : "folder",
                                subtitle: "/\(Snippets.command(s)) · " + (s.folder.map { ($0 as NSString).lastPathComponent } ?? "every project")) {
                        HStack(spacing: 6) {
                            Button("Edit…") { editing = s }.controlSize(.small)
                            Button(role: .destructive) { store.remove(s.id) } label: { Image(systemName: "trash") }
                                .controlSize(.small).help("Delete this snippet")
                        }
                    }
                }
                SettingsRow(title: "Add another", symbol: "plus") {
                    Button("New snippet…") { editing = PromptSnippet(name: "", text: "") }.controlSize(.small)
                }
            }
        }
        .sheet(item: $editing) { s in
            SnippetSheet(snippet: s, onSave: { store.save($0); editing = nil }, onCancel: { editing = nil })
        }
        SettingsFootnote(text: "Placeholders: {ticket}, {ticket.title}, {branch}, {pr}, {folder}.")
    }
}

/// A snippet's sheet: Settings → Sessions' New and Edit, and a prompt's Save as snippet….
struct SnippetSheet: View {
    @State var snippet: PromptSnippet
    let onSave: (PromptSnippet) -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(snippet.name.isEmpty ? "New snippet" : "Edit snippet").font(.system(size: 15, weight: .semibold))
            TextField("Name", text: $snippet.name).textFieldStyle(.roundedBorder)
            Text("/\(Snippets.command(snippet))").font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
            TextEditor(text: $snippet.text)
                .font(.system(size: 12, design: .monospaced))
                .frame(minHeight: 140)
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(SettingsTheme.tile, in: .rect(cornerRadius: 8))
            let unknown = Snippets.unknown(snippet.text)
            if !unknown.isEmpty {
                Label("Luna doesn't know " + unknown.map { "{\($0)}" }.joined(separator: ", ") + ": it stays as written for you to fill.",
                      systemImage: "exclamationmark.triangle")
                    .font(.system(size: 11)).foregroundStyle(InspectorInk.approval)
            }
            HStack {
                Text(snippet.folder.map { "Only in " + ($0 as NSString).lastPathComponent } ?? "In every project")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                Button(snippet.folder == nil ? "One project…" : "Every project") {
                    if snippet.folder != nil { snippet.folder = nil; return }
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = false; panel.canChooseDirectories = true
                    if panel.runModal() == .OK, let url = panel.url { snippet.folder = url.standardizedFileURL.path }
                }
                .controlSize(.small)
                Spacer()
                Button("Cancel", action: onCancel).keyboardShortcut(.cancelAction)
                Button("Save") { onSave(snippet) }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                    .disabled(snippet.name.trimmingCharacters(in: .whitespaces).isEmpty || snippet.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 480)
    }
}
