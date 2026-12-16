import SwiftUI
import LunaDesign
import AppKit

/// Fill the rest, in the glance island: what was just snapped, the gap it
/// left and its size, and the windows that could fill it as up to four chips
/// — each its app's icon and name, never a window's title. Keyed 1–4 after
/// the keyboard palette; after a shortcut or a drop the keys stay with the
/// app in front, so the chips are clicked and the header says so.
///
/// Drawn from constants on the palette's origin (`SnapIslandView.origin`)
/// like the palette, with its own header in the tabs' place. Unlike the
/// palette, nothing is being dragged while it shows: the pointer is the
/// user's, so a chip is an ordinary button and hover comes from SwiftUI.
/// Everything it shows comes from `FillController`, which the keys, the
/// clicks and the hover go back to.
/// (The approved design: "Fill the rest" in the Snapping 2 plan.)
struct SnapFillView: View {
    let fill: FillController
    /// The check and the chip in focus: the buddy's island colour (`SnapAccent.of`).
    let accent: SnapAccent
    /// A chip's icon: its app's, while the app runs.
    var icon: @MainActor (FillCandidate) -> NSImage? = { SnapFillView.runningIcon($0) }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The offer last shown, kept while the island folds after it closes so
    /// the chips go with the island instead of vanishing first.
    @State private var last: FillController.Offer?

    init(fill: FillController, accent: SnapAccent, icon: (@MainActor (FillCandidate) -> NSImage?)? = nil) {
        self.fill = fill
        self.accent = accent
        if let icon { self.icon = icon }
        _last = State(initialValue: fill.current)
    }

    private static let ink = Color(hex: "#F3F7FC")
    private static let dim = Color(hex: "#F3F7FC").opacity(0.44)
    private static let edge = Color.white.opacity(0.08)

    // MARK: - Where things go

    /// Island-local, y-down, on the glance island (`IslandConst.expandedWidth` × 160): the header on
    /// the palette's header row, the chips in one row under it.
    nonisolated static let headerRect = SnapPaletteGeometry.header
    /// "esc Done", at the header's right end.
    nonisolated static let doneRect = CGRect(x: headerRect.maxX - 76, y: headerRect.midY - 12, width: 76, height: 24)
    nonisolated static let chipRow = CGRect(x: IslandConst.contentLeading, y: 62, width: headerRect.width, height: 74)
    nonisolated static let chipGap: CGFloat = 10

    /// Chip `index` of `count`: they share the row equally.
    nonisolated static func chipRect(_ index: Int, of count: Int) -> CGRect {
        let n = CGFloat(max(count, 1))
        let width = (chipRow.width - chipGap * (n - 1)) / n
        return CGRect(x: chipRow.minX + CGFloat(index) * (width + chipGap), y: chipRow.minY,
                      width: width, height: chipRow.height)
    }

    // MARK: - The header

    struct Header: Equatable, Sendable {
        var title: String
        var detail: String
    }

    /// "Left Two Thirds", then "Fill the right third · 504 × 944" — or, with
    /// no keys to choose by, "Click a window to fill the right third · …".
    /// The title wears a check, drawn as a symbol, not written.
    nonisolated static func header(_ offer: FillController.Offer) -> Header {
        let size = offer.gap.rect.size
        let fill = offer.keyed ? "Fill" : "Click a window to fill"
        return Header(title: offer.placed,
                      detail: "\(fill) \(offer.gap.name) · \(Int(size.width.rounded())) × \(Int(size.height.rounded()))")
    }

    // MARK: - The view

    var body: some View {
        let offer = fill.current ?? last
        ZStack(alignment: .topLeading) {
            if let offer {
                header(offer)
                done
                let chips = Array(offer.candidates.enumerated())
                ForEach(chips, id: \.element.window.windowID) { i, candidate in
                    chip(candidate, index: i, on: fill.focused == i, keyed: offer.keyed)
                        .island(Self.chipRect(i, of: chips.count))
                        .transition(.opacity)
                }
            }
        }
        // The next gap brings new chips: they cross-fade and share the row again.
        .animation(Motion.select(reduceMotion), value: offer?.candidates)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: fill.current) { _, now in
            if let now { last = now }
        }
    }

    private func header(_ offer: FillController.Offer) -> some View {
        let h = Self.header(offer)
        let r = Self.headerRect
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                Image(systemName: "checkmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(accent.color)
                Text(h.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Self.ink)
            }
            Text(h.detail)
                .font(.system(size: 11))
                .monospacedDigit()
                .foregroundStyle(Self.dim)
        }
        .lineLimit(1)
        .contentTransition(.opacity)
        .animation(Motion.fade(reduceMotion), value: h)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .island(CGRect(x: r.minX, y: r.minY, width: Self.doneRect.minX - 12 - r.minX, height: r.height))
    }

    /// "esc Done": says how to leave, and leaves when clicked.
    private var done: some View {
        Button { fill.close() } label: {
            HStack(spacing: 6) {
                KeycapLabel(keys: "esc", size: 10.5).opacity(0.8)
                Text("Done").font(.system(size: 11.5, weight: .medium))
            }
            .foregroundStyle(Self.dim)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Capsule().fill(Color.white.opacity(0.06)))
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .island(Self.doneRect)
    }

    /// A window to fill the gap with; its digit only when the keys are Fill's.
    private func chip(_ candidate: FillCandidate, index: Int, on: Bool, keyed: Bool) -> some View {
        Button { fill.choose(index) } label: {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 8) {
                    appIcon(candidate)
                    Spacer(minLength: 4)
                    if keyed {
                        KeycapLabel(keys: "\(index + 1)", size: 10.5)
                            .foregroundStyle(Self.dim)
                    }
                }
                Text(candidate.name)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Self.ink)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(on ? accent.color.opacity(0.22) : Color.white.opacity(0.06)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Self.edge, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .animation(Motion.press(reduceMotion), value: on)
        }
        .buttonStyle(.plain)
        .onHover { inside in fill.hover(index, inside) }
        .accessibilityLabel(keyed ? "\(candidate.name), \(index + 1)" : candidate.name)
    }

    @ViewBuilder private func appIcon(_ candidate: FillCandidate) -> some View {
        if let image = icon(candidate) {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .frame(width: 24, height: 24)
        } else {
            // An app that has quit since the list was read: a window, plainly.
            Image(systemName: "macwindow")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Self.dim)
                .frame(width: 24, height: 24)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.white.opacity(0.08)))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.18), lineWidth: 1))
        }
    }

    /// The running app's icon, from its pid.
    static func runningIcon(_ candidate: FillCandidate) -> NSImage? {
        NSRunningApplication(processIdentifier: candidate.window.pid)?.icon
    }
}
