import SwiftUI
import LunaDesign

/// "Binds LUNA-14" on the draft (`StartWork`): sent with it there, the ticket
/// is this session's; its × takes that off the message, the words staying.
struct BindChip: View {
    let name: String
    let onRemove: () -> Void

    nonisolated static func title(_ name: String) -> String { "Binds \(name)" }

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "hammer").font(.system(size: 10))
                Text(Self.title(name)).lineLimit(1)
            }
            .padding(.leading, 9).padding(.trailing, 6)
            .accessibilityElement(children: .combine)
            Button(action: onRemove) {
                Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
                    .padding(.horizontal, 7).frame(maxHeight: .infinity).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help("Send it without binding the ticket")
            .accessibilityLabel("Don't bind \(name)")
        }
        .font(.system(size: 12)).foregroundStyle(SettingsTheme.accent).fixedSize()
        .frame(height: 26)
        .background(SettingsTheme.accentWash, in: .rect(cornerRadius: 7, style: .continuous))
        .help("\(name) becomes this session's as you send it: the Harness then leaves it to this session")
    }
}
