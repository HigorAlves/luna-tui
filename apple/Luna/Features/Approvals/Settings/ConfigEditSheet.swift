import SwiftUI
import LunaDesign

/// Another CLI's file, line by line, before the user says yes (`ConfigEdit`):
/// what changes, that a dated backup is made first, and nothing written if
/// the file changes meanwhile. Codex's hooks and the skills' links use it.
struct ConfigEditSheet: View {
    let title: String
    let note: String
    let edit: ConfigEdit
    let action: String
    var destructive = false
    let cancel: () -> Void
    let confirm: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.system(size: 15, weight: .semibold))
            Text(note).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text(edit.file.path).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if edit.edited == nil {
                        Text("The file is removed: Luna made it and nothing else is in it.")
                            .font(.system(size: 11)).foregroundStyle(.secondary).padding(.bottom, 6)
                    }
                    ForEach(Array(edit.changes.enumerated()), id: \.offset) { _, line in
                        Text((line.mark == .removed ? "− " : "+ ") + line.text)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(line.mark == .removed ? Color.red : Color.green)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                }
                .padding(10)
            }
            .frame(height: 240)
            .background(SettingsTheme.tile, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(SettingsTheme.cardStroke))
            .accessibilityLabel("The lines that change")
            HStack {
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button(action, role: destructive ? .destructive : nil, action: confirm)
            }
        }
        .padding(18)
        .frame(width: 580)
    }
}
