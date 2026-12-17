import SwiftUI
import LunaDesign

/// The machine's digest over the notch's Inbox and Home's Up next: one line in the buddy's voice, Open ↗ for the window's
/// Inbox on it, ✕ to mark it seen. It opens nothing unasked and goes only when
/// marked seen, or when the machine has nothing more to say.
struct InboxDigestStrip: View {
    let line: String
    @Environment(BoardNavigator.self) private var nav
    @Environment(InboxMachine.self) private var machine
    var onOpen: (() -> Void)?
    var onSeen: (() -> Void)?

    var body: some View {
        HStack(spacing: 8) {
            Text(line).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(NotchInk.theme).lineLimit(1).truncationMode(.tail).help(line)
            Spacer(minLength: 4)
            Button(action: { (onOpen ?? { nav.showDigest() })() }) {
                Text("Open ↗").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(NotchInk.secondary).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Open the digest")
            Button(action: { (onSeen ?? { Task { await machine.digestSeen() } })() }) {
                Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundStyle(NotchInk.tertiary).frame(width: 14, height: 14).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help("Mark it seen")
            .accessibilityLabel("Mark the digest seen")
        }
    }
}
