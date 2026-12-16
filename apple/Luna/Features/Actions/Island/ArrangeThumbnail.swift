import AppKit
import SwiftUI
import LunaDesign

/// The small picture beside one of Luna's choices (`AskOption.Thumbnail`): a
/// style's frames on a dark display, a saved desk's tiles, an app's icon, or
/// the place a window would go. A still drawing: nothing in it moves.
///
/// The frames that move light in the buddy's colour (`SnapAccent`), as the
/// palette's zones do; a desk keeps its apps' own hues (`DeskThumbnail`).
struct ArrangeThumbnail: View {
    let thumbnail: AskOption.Thumbnail
    let accent: SnapAccent

    static let size = CGSize(width: 44, height: 28)

    /// The display's own dark, the desk thumbnail's.
    private static let ground = Color(hex: "#1A2740")

    var body: some View {
        switch thumbnail {
        case let .style(style, count, portrait):
            frames(Self.frames(style: style, count: count, portrait: portrait), portrait: portrait)
        case .zone(let frame):
            frames([frame], portrait: false)
        case .desk(let desk):
            DeskThumbnail(tiles: desk.displays.first ?? [], size: Self.size,
                          colours: DeskThumbnail.colours(for: DeskThumbnail.apps(in: desk.displays)))
        case .app(let bundleId):
            ZStack {
                RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.white.opacity(0.05))
                if let icon = Self.icon(of: bundleId) {
                    Image(nsImage: icon).resizable().frame(width: 22, height: 22)
                } else {
                    Image(systemName: "macwindow").font(.system(size: 13)).foregroundStyle(Color(hex: "#A0A5AC"))
                }
            }
            .frame(width: Self.size.width, height: Self.size.height)
            .accessibilityHidden(true)
        }
    }

    /// Grid frames on the display, lit.
    private func frames(_ frames: [GridFrame], portrait: Bool) -> some View {
        Canvas { context, size in
            let display = Self.display(portrait: portrait, in: size)
            context.fill(Path(roundedRect: display, cornerRadius: 4, style: .continuous), with: .color(Self.ground))
            for frame in frames {
                let rect = Self.rect(frame, in: display).insetBy(dx: 0.5, dy: 0.5)
                let tile = Path(roundedRect: rect, cornerRadius: 2, style: .continuous)
                context.fill(tile, with: .color(accent.color.opacity(0.55)))
                context.stroke(tile, with: .color(accent.color), lineWidth: 1)
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .accessibilityHidden(true)
    }

    /// A style's frames: exactly what arranging that way would place.
    nonisolated static func frames(style: LunaRequest.Style, count: Int, portrait: Bool) -> [GridFrame] {
        ArrangeStyles.frames(style, count: count, portrait: portrait)
    }

    /// The display in the thumbnail: the whole of it, or standing in its
    /// middle when the display is tall.
    nonisolated static func display(portrait: Bool, in size: CGSize) -> CGRect {
        guard portrait else { return CGRect(origin: .zero, size: size) }
        let width = (size.height * 10 / 16).rounded()
        return CGRect(x: (size.width - width) / 2, y: 0, width: width, height: size.height)
    }

    /// A grid frame's share of the display, inside a 2 pt edge.
    nonisolated static func rect(_ frame: GridFrame, in display: CGRect) -> CGRect {
        let inner = display.insetBy(dx: 2, dy: 2)
        let col = inner.width / CGFloat(WindowGrid.columns), row = inner.height / CGFloat(WindowGrid.rows)
        return CGRect(x: inner.minX + CGFloat(frame.col) * col, y: inner.minY + CGFloat(frame.row) * row,
                      width: CGFloat(frame.cols) * col, height: CGFloat(frame.rows) * row)
    }

    /// An app's icon, from where it is installed.
    @MainActor static func icon(of bundleId: String?) -> NSImage? {
        guard let bundleId, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) else { return nil }
        return NSWorkspace.shared.icon(forFile: url.path)
    }
}
