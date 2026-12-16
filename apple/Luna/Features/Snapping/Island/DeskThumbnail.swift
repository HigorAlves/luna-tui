import SwiftUI
import LunaDesign

/// One display of a desk in small: its windows as tiles on a screen's dark
/// ground. The palette's Desks side and Settings → Snapping → Desks draw it
/// alike, so a desk looks the same wherever it is listed.
///
/// A tile's colour is its app's: one of eight hues, picked by a hash of the
/// app that is the same on every launch, so Safari keeps its hue from desk to
/// desk. Within one desk no two apps share a hue (`colours(for:)`): an app
/// whose hue an earlier app already has takes the next free one.
struct DeskThumbnail: View {
    let tiles: [DeskSummary.Tile]
    let size: CGSize
    /// Each app's place in `hues`, settled for the whole desk.
    let colours: [String: Int]

    /// The tiles' eight hues: the island's three first (sky, white, violet),
    /// then emerald, amber, rose, lime and fuchsia — far enough apart on the
    /// thumbnail's own dark ground, which it keeps on the island and on
    /// Settings' light and dark pages alike.
    private static let hues = [Color(hex: "#38BDF8").opacity(0.85), Color.white.opacity(0.45),
                               Color(hex: "#A58CF5").opacity(0.8), Color(hex: "#34D399").opacity(0.8),
                               Color(hex: "#FBBF24").opacity(0.8), Color(hex: "#FB7185").opacity(0.8),
                               Color(hex: "#A3E635").opacity(0.75), Color(hex: "#E879F9").opacity(0.8)]
    nonisolated static let colourCount = 8

    /// An app's own hue, as a place in the eight: FNV-1a over the app's
    /// UTF-8, then a finalizer that mixes the high bits into the low ones
    /// (FNV's low bits alone fall on one colour far too often). Never
    /// Swift's `hashValue`, which changes with every launch.
    nonisolated static func colourIndex(of app: String) -> Int {
        var h: UInt32 = 0x811C_9DC5
        for byte in app.utf8 {
            h ^= UInt32(byte)
            h = h &* 0x0100_0193
        }
        h ^= h >> 16
        h = h &* 0x7FEB_352D
        h ^= h >> 15
        h = h &* 0x846C_A68B
        h ^= h >> 16
        return Int(h % UInt32(colourCount))
    }

    /// A desk's apps, each once, display by display in its tiles' order: the
    /// order `colours(for:)` settles them in.
    nonisolated static func apps(in displays: [[DeskSummary.Tile]]) -> [String] {
        var apps: [String] = []
        for tile in displays.joined() where !apps.contains(tile.app) { apps.append(tile.app) }
        return apps
    }

    /// The hue each of a desk's apps takes. In order, an app keeps its own
    /// hue unless an app before it has it; then it takes the next free one,
    /// round past the last. So up to eight apps never share, an app keeps its
    /// hue in every desk where nothing before it collides, and the answer is
    /// the same every time. A ninth app, with every hue taken, shows its own.
    nonisolated static func colours(for apps: [String]) -> [String: Int] {
        var colours: [String: Int] = [:]
        var taken = Set<Int>()
        for app in apps where colours[app] == nil {
            let own = colourIndex(of: app)
            let hue = (0..<colourCount).lazy.map { (own + $0) % colourCount }.first { !taken.contains($0) } ?? own
            colours[app] = hue
            taken.insert(hue)
        }
        return colours
    }

    /// Where each window sits in a thumbnail of `size`: its share of the
    /// display, 2 pt in from the edge and half a point off each side, so
    /// two windows side by side show a seam.
    nonisolated static func place(_ windows: [CGRect], size: CGSize) -> [CGRect] {
        let inner = CGRect(origin: .zero, size: size).insetBy(dx: 2, dy: 2)
        return windows.map { w in
            CGRect(x: inner.minX + w.minX * inner.width, y: inner.minY + w.minY * inner.height,
                   width: w.width * inner.width, height: w.height * inner.height)
                .insetBy(dx: 0.5, dy: 0.5)
        }
    }

    var body: some View {
        let rects = Self.place(tiles.map(\.rect), size: size)
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color(hex: "#1A2740"))
            ForEach(Array(zip(tiles, rects).enumerated()), id: \.offset) { _, pair in
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(Self.hues[colours[pair.0.app] ?? Self.colourIndex(of: pair.0.app)])
                    .frame(width: pair.1.width, height: pair.1.height)
                    .offset(x: pair.1.minX, y: pair.1.minY)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
        .accessibilityHidden(true)
    }

    /// A desk's first display and its second, smaller, as the plan draws
    /// them; a desk on one display keeps the second's room, so the names
    /// beside a list of them line up. Its apps' hues are settled across
    /// both, so an app on each display is one colour on each.
    struct Pair: View {
        let displays: [[DeskSummary.Tile]]

        var body: some View {
            let colours = DeskThumbnail.colours(for: DeskThumbnail.apps(in: displays))
            HStack(alignment: .bottom, spacing: 4) {
                DeskThumbnail(tiles: displays.first ?? [], size: CGSize(width: 52, height: 32), colours: colours)
                if displays.count > 1 {
                    DeskThumbnail(tiles: displays[1], size: CGSize(width: 40, height: 25), colours: colours)
                } else {
                    Color.clear.frame(width: 40, height: 25)
                }
            }
        }
    }
}
