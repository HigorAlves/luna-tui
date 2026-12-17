import SwiftUI
import LunaDesign
import AppKit

/// Luna's own picture viewer (GxComposer.dc.html, pin 9): a sheet over the window with the session's
/// pictures, ‹ › and the arrow keys through them, "3 / 6", zoom by pinch or the buttons, pan by
/// dragging once zoomed. A picture gone from disk says so.
struct ImageViewer: View {
    let pictures: [SessionPictures.Picture]
    @State var index: Int
    let onClose: () -> Void
    @State private var zoom: Double = 1
    @State private var pinch: Double = 1
    @State private var offset: CGSize = .zero
    @State private var dragged: CGSize = .zero
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var picture: SessionPictures.Picture? { pictures.indices.contains(index) ? pictures[index] : nil }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                if let picture {
                    Image(systemName: picture.read ? "doc.text.magnifyingglass" : "paperclip").foregroundStyle(.secondary)
                    Text(picture.url.lastPathComponent).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                    if picture.read { Text("Read by the agent").font(.system(size: 11)).foregroundStyle(.secondary) }
                }
                Spacer()
                Text(SessionPictures.counter(index, count: pictures.count)).font(.system(size: 12).monospacedDigit()).foregroundStyle(.secondary)
                Button { setZoom(SessionPictures.zoomed(zoom, by: 0.5)) } label: { Image(systemName: "minus.magnifyingglass") }
                    .help("Zoom out").disabled(zoom <= 1)
                Button { setZoom(SessionPictures.zoomed(zoom, by: 2)) } label: { Image(systemName: "plus.magnifyingglass") }
                    .help("Zoom in").disabled(zoom >= SessionPictures.maxZoom)
                Button { if let picture { NSWorkspace.shared.activateFileViewerSelecting([picture.url]) } } label: { Image(systemName: "folder") }
                    .help("Show in Finder")
                Button("Done", action: onClose).keyboardShortcut(.cancelAction)
            }
            .buttonStyle(.borderless).padding(.horizontal, 14).padding(.vertical, 10)
            Divider()
            ZStack {
                Color.black.opacity(0.9)
                if let picture, let image = NSImage(contentsOf: picture.url) {
                    Image(nsImage: image).resizable().scaledToFit()
                        .scaleEffect(zoom * pinch)
                        .offset(x: offset.width + dragged.width, y: offset.height + dragged.height)
                        .gesture(MagnifyGesture()
                            .onChanged { pinch = $0.magnification }
                            .onEnded { v in pinch = 1; setZoom(SessionPictures.zoomed(zoom, by: v.magnification)) })
                        .simultaneousGesture(DragGesture()
                            .onChanged { v in if zoom > 1 { dragged = v.translation } }
                            .onEnded { v in if zoom > 1 { offset.width += v.translation.width; offset.height += v.translation.height }; dragged = .zero })
                        .onTapGesture(count: 2) { setZoom(zoom > 1 ? 1 : 2) }
                } else {
                    Label(picture.map { "\($0.url.lastPathComponent) is no longer on this Mac" } ?? "No pictures", systemImage: "photo")
                        .foregroundStyle(.white.opacity(0.75))
                }
                if pictures.count > 1 {
                    HStack {
                        stepButton(forward: false)
                        Spacer()
                        stepButton(forward: true)
                    }
                    .padding(.horizontal, 12)
                }
            }
            .clipped()
        }
        .frame(minWidth: 720, idealWidth: 960, minHeight: 520, idealHeight: 700)
        .focusable().focusEffectDisabled()
        .onKeyPress(.leftArrow) { step(forward: false); return .handled }
        .onKeyPress(.rightArrow) { step(forward: true); return .handled }
    }

    private func stepButton(forward: Bool) -> some View {
        Button { step(forward: forward) } label: {
            Image(systemName: forward ? "chevron.right" : "chevron.left")
                .font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 34, height: 34).background(.black.opacity(0.45), in: Circle())
        }
        .buttonStyle(.plain)
        .help(forward ? "Next picture (→)" : "Previous picture (←)")
    }

    private func step(forward: Bool) {
        index = SessionPictures.step(index, count: pictures.count, forward: forward)
        zoom = 1; offset = .zero
    }

    private func setZoom(_ value: Double) {
        withAnimation(Motion.select(reduceMotion)) {
            zoom = value
            if value <= 1 { offset = .zero }
        }
    }
}
