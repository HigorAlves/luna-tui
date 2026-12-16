import SwiftUI
import LunaDesign
import AppKit

/// Under a finished reply (Labs: Session tools): its time, Copy reply and ⋯; the last one says ⌘⇧C.
struct ReplyFooter: View {
    let reply: AgentMessage
    /// The thread's last finished reply: the one ⌘⇧C copies, and the line says so.
    var isLast = false
    var extra: [ReplyAction] = []
    @State private var copied = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// One more thing ⋯ offers for this reply.
    struct ReplyAction: Identifiable {
        let id: String
        let symbol: String
        let action: () -> Void
    }

    var body: some View {
        HStack(spacing: 12) {
            if let time = ReplyText.time(reply.sentAt) { Text(time).monospacedDigit() }
            Button {
                Pasteboard.copy(ReplyText.markdown(reply))
                copied = true
            } label: {
                Label(copied ? "Copied" : "Copy reply", systemImage: copied ? "checkmark" : "doc.on.doc")
                    .padding(.horizontal, 6).frame(height: 22).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help("Copy the reply as Markdown")
            Menu {
                Button("Copy as plain text", systemImage: "text.alignleft") { Pasteboard.copy(ReplyText.plain(reply.text)) }
                if let code = ReplyText.lastCodeBlock(reply.text) {
                    Button("Copy the last code block", systemImage: "chevron.left.forwardslash.chevron.right") { Pasteboard.copy(code) }
                }
                ForEach(extra) { item in Button(item.id, systemImage: item.symbol, action: item.action) }
            } label: {
                Image(systemName: "ellipsis").frame(width: 22, height: 22).contentShape(.rect)
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .help("More for this reply")
            if isLast { Text("⌘⇧C copies the last reply") }
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .animation(Motion.fade(reduceMotion), value: copied)
        .onChange(of: reply.text) { _, _ in copied = false }
    }
}

/// The general pasteboard, written in one place.
enum Pasteboard {
    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// A reply being read aloud (Labs: Session tools): how far, and Stop.
struct ReadingBar: View {
    let progress: String
    let onStop: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "speaker.wave.2.fill").foregroundStyle(SettingsTheme.accent)
            Text(progress).monospacedDigit()
            Button("Stop", action: onStop).controlSize(.small)
        }
        .font(.system(size: 11.5))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10).frame(height: 30)
        .background(SettingsTheme.accent.opacity(0.08), in: Capsule())
    }
}
