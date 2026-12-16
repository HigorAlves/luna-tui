import SwiftUI
import LunaDesign
import AppKit

/// The windows parked in the notch, in the glance island: how many, and a
/// chip each — its app's icon and name, when it was parked, its key 1–9 —
/// never a window's title. A click or a digit puts one back where it was,
/// ⏎ the first, esc closes.
///
/// Drawn from constants on the palette's origin (`SnapIslandView.origin`),
/// its chips in Fill the rest's row and look (`SnapFillView`), four to the
/// row; more scroll. Everything it shows comes from `ParkedShelf`, which the
/// keys and the clicks go back to.
/// (The approved design: "Park in the notch" in the Snapping 2 plan.)
struct ParkedView: View {
    let shelf: ParkedShelf
    /// A chip's icon: its app's, while the app runs.
    var icon: @MainActor (ParkedShelf.Parked) -> NSImage? = { ParkedView.runningIcon($0) }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The windows last shown, kept while the island folds after the last is
    /// put back, so the chips go with the island instead of vanishing first.
    @State private var last: [ParkedShelf.Parked]

    init(shelf: ParkedShelf, icon: (@MainActor (ParkedShelf.Parked) -> NSImage?)? = nil) {
        self.shelf = shelf
        if let icon { self.icon = icon }
        _last = State(initialValue: shelf.parked)
    }

    private static let ink = Color(hex: "#F3F7FC")
    private static let dim = Color(hex: "#F3F7FC").opacity(0.44)
    private static let edge = Color.white.opacity(0.08)

    // MARK: - Where things go

    /// "⏎ Put back", at the header's right end.
    nonisolated static let putBackRect = CGRect(x: SnapFillView.headerRect.maxX - 96,
                                                y: SnapFillView.headerRect.midY - 12, width: 96, height: 24)

    /// Chip `index`, a quarter of Fill the rest's row however many there are.
    nonisolated static func chipRect(_ index: Int) -> CGRect {
        SnapFillView.chipRect(index, of: FillCandidates.limit)
    }

    /// Whether `count` chips sit in the row as they are, or it scrolls.
    nonisolated static func chipsFitTheRow(_ count: Int) -> Bool {
        count <= FillCandidates.limit
    }

    // MARK: - What it says

    struct Header: Equatable, Sendable {
        var title: String
        var detail: String
    }

    /// "Parked", "2 windows · back where they were".
    nonisolated static func header(count: Int) -> Header {
        Header(title: "Parked",
               detail: count == 1 ? "1 window · back where it was" : "\(count) windows · back where they were")
    }

    /// "parked 10:12", in the clock the user reads (12 or 24 hours).
    nonisolated static func parkedLabel(_ date: Date, locale: Locale = .autoupdatingCurrent,
                                        timeZone: TimeZone = .autoupdatingCurrent) -> String {
        "parked " + date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, timeZone: timeZone))
    }

    // MARK: - The view

    var body: some View {
        let parked = shelf.parked.isEmpty ? last : shelf.parked
        ZStack(alignment: .topLeading) {
            header(count: parked.count)
            putBack
            if Self.chipsFitTheRow(parked.count) {
                ForEach(Array(parked.enumerated()), id: \.element.id) { i, window in
                    chip(window, index: i)
                        .island(Self.chipRect(i))
                        .transition(.opacity)
                }
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: SnapFillView.chipGap) {
                        ForEach(Array(parked.enumerated()), id: \.element.id) { i, window in
                            chip(window, index: i).frame(width: Self.chipRect(0).width, height: Self.chipRect(0).height)
                        }
                    }
                }
                .island(SnapFillView.chipRow)
            }
        }
        // A window put back takes its chip with it, and the rest close up.
        .animation(Motion.select(reduceMotion), value: parked.map(\.id))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: shelf.parked.map(\.id)) { _, ids in
            if !ids.isEmpty { last = shelf.parked }
        }
    }

    private func header(count: Int) -> some View {
        let h = Self.header(count: count)
        let r = SnapFillView.headerRect
        return VStack(alignment: .leading, spacing: 2) {
            Text(h.title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Self.ink)
            Text(h.detail)
                .font(.system(size: 11))
                .monospacedDigit()
                .foregroundStyle(Self.dim)
        }
        .lineLimit(1)
        .contentTransition(.opacity)
        .animation(Motion.fade(reduceMotion), value: h)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .island(CGRect(x: r.minX, y: r.minY, width: Self.putBackRect.minX - 12 - r.minX, height: r.height))
    }

    /// "⏎ Put back": says what ⏎ does, and does it when clicked.
    private var putBack: some View {
        Button { shelf.putBack(0) } label: {
            HStack(spacing: 6) {
                KeycapLabel(keys: "⏎", size: 10.5).opacity(0.8)
                Text("Put back").font(.system(size: 11.5, weight: .medium))
            }
            .foregroundStyle(Self.dim)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Capsule().fill(Color.white.opacity(0.06)))
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .island(Self.putBackRect)
    }

    private func chip(_ window: ParkedShelf.Parked, index: Int) -> some View {
        Button { shelf.putBack(index) } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    appIcon(window)
                    Spacer(minLength: 4)
                    if index < 9 {
                        KeycapLabel(keys: "\(index + 1)", size: 10.5)
                            .foregroundStyle(Self.dim)
                    }
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(window.appName)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Self.ink)
                    Text(Self.parkedLabel(window.parkedAt))
                        .font(.system(size: 10.5))
                        .monospacedDigit()
                        .foregroundStyle(Self.dim)
                }
                .lineLimit(1)
                .truncationMode(.tail)
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.06)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Self.edge, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(window.appName), \(Self.parkedLabel(window.parkedAt)), \(index + 1)")
    }

    @ViewBuilder private func appIcon(_ window: ParkedShelf.Parked) -> some View {
        if let image = icon(window) {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .frame(width: 24, height: 24)
        } else {
            // An app that has quit since: a window, plainly.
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
    static func runningIcon(_ window: ParkedShelf.Parked) -> NSImage? {
        NSRunningApplication(processIdentifier: window.pid)?.icon
    }
}
