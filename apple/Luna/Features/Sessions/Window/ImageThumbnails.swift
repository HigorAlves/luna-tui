import SwiftUI
import LunaDesign
import AppKit

/// The images a prompt carried, over its bubble: small, rounded, opened in
/// Preview on a click, or Luna's own viewer when `onOpen` is given (Labs:
/// Session tools). One gone from disk shows its name alone.
struct ImageThumbnails: View {
    let images: [URL]
    var onOpen: ((URL) -> Void)? = nil

    var body: some View {
        HStack(spacing: 6) {
            ForEach(images, id: \.self) { url in
                Button { if let onOpen { onOpen(url) } else { NSWorkspace.shared.open(url) } } label: {
                    Group {
                        if let image = NSImage(contentsOf: url) {
                            Image(nsImage: image).resizable().scaledToFill()
                        } else {
                            Label(url.lastPathComponent, systemImage: "photo").font(.system(size: 10)).padding(6)
                        }
                    }
                    .frame(width: 72, height: 72)
                    .clipShape(.rect(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(SettingsTheme.cardStroke, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .help(url.lastPathComponent)
            }
        }
    }
}
