import SwiftUI
import LunaDesign
import BuddyEngine

/// The island's snapping palette: eight cards of zones, or the ⇧ grid, a
/// header naming what is under the pointer and how big it lands, the other
/// displays, and — opened from the keyboard — the Sizes | Desks sides.
///
/// Everything is placed from `SnapPaletteGeometry`, the constants the
/// hit-test reads, never measured: hover does **not** come from SwiftUI.
/// While another app's window is being dragged that app owns the mouse and
/// Luna's panel is `ignoresMouseEvents`, so `onHover` and gestures never
/// fire. `SnapSession` follows the pointer through the global monitors and
/// the poll loop, `SnapKeys` the keys, and `SnapService` writes the result
/// into the palette model this view reads.
///
/// Nothing here runs on its own: the view changes when the model does, each
/// change on a `Motion` token, and holds still between them.
/// (The approved design: the stage in the Snapping 2 plan.)
struct SnapIslandView: View {
    let palette: SnapPaletteModel
    /// What lights: the buddy's island colour (`SnapAccent.of`), read by the
    /// island in its body so a new buddy relights the palette.
    let accent: SnapAccent
    /// The last snap that did not happen, said until something is hovered.
    let failure: String?
    /// The permission notice's button and its "Not now".
    var onGrant: () -> Void = {}
    var onClose: () -> Void = {}
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Where this view starts in the island. It fills the island under the
    /// tabs' row (`IslandViewStack.fills`), so a rect from the geometry is
    /// drawn at that rect less this.
    static let origin = CGPoint(x: IslandContentView.sideInset,
                                y: IslandContentView.topInset + IslandContentView.headerHeight)

    private static let ink = Color(hex: "#F3F7FC")
    private static let dim = Color(hex: "#F3F7FC").opacity(0.44)
    private static let faint = Color(hex: "#F3F7FC").opacity(0.26)
    private static let zoneFill = Color.white.opacity(0.10)
    private static let edge = Color.white.opacity(0.08)

    var body: some View {
        if palette.mode == .permission {
            permissionNotice
        } else {
            paletteBody
        }
    }

    private var paletteBody: some View {
        let keyboard = palette.mode == .keyboard
        let desks = keyboard && palette.keys.side == .desks
        return ZStack(alignment: .topLeading) {
            railGlow
            header(desks: desks, keyboard: keyboard)
            ZStack(alignment: .topLeading) {
                // One gives way to the other in place.
                if desks {
                    desksList.transition(.opacity)
                } else if palette.grid {
                    gridCells.transition(.opacity)
                } else {
                    cards(keyboard: keyboard).transition(.opacity)
                }
            }
            .animation(Motion.fade(reduceMotion), value: desks)
            .animation(Motion.fade(reduceMotion), value: palette.grid)
            if keyboard {
                sides(desks: desks)
                hints
            } else {
                displayChips
            }
            if !desks { gridPill(keyboard: keyboard) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - The header

    /// What the header's two lines say.
    struct Header: Equatable, Sendable {
        var title: String
        var detail: String
        /// The detail is a snap that failed, said in the error colour.
        var failed = false
    }

    /// The header for the Sizes side or a drag: the hovered zone's name and
    /// the size it lands at on the display it lands on ("Left Two Thirds",
    /// "1008 × 944 · Built-in Display"), the grid's selection, a display
    /// chip, the rail; with nothing hovered, what to do.
    nonisolated static func header(hovered: SnapTarget?, grid: Bool, gridSelection: GridFrame?, cards: [PaletteCard],
                                   size: CGSize?, displayNames: [String], landingDisplay: Int?, keyboard: Bool,
                                   failure: String?) -> Header {
        let display = landingDisplay.flatMap { displayNames.indices.contains($0) ? displayNames[$0] : nil }
        let points = size.map { "\(Int($0.width.rounded())) × \(Int($0.height.rounded()))" }
        func line(_ parts: String?...) -> String { parts.compactMap { $0 }.joined(separator: " · ") }

        switch hovered {
        case .zone(let card, let id, _)?:
            // A catalogue size by its name; a zone of the user's own layout by the layout's.
            let name = id.flatMap { id in SnapCommand.defaults.first { $0.id == id }?.label }
                ?? (cards.indices.contains(card) ? cards[card].name : "")
            return Header(title: name, detail: line(points, display))
        case .display(let index)?:
            let name = displayNames.indices.contains(index) ? displayNames[index] : "Display \(index + 1)"
            return Header(title: name, detail: "Rest here to snap on this display")
        case .park?:
            return Header(title: "Park in the notch", detail: "Minimized until you put it back")
        case .grid?, nil:
            if grid {
                guard let f = gridSelection else { return Header(title: "Your size", detail: "Sweep across the cells") }
                return Header(title: "Your size", detail: line("\(f.cols) of \(WindowGrid.columns) columns",
                                                                "\(f.rows) of \(WindowGrid.rows) rows", points))
            }
            let title = keyboard ? "Choose a size" : "Drop to tile"
            if let failure { return Header(title: title, detail: failure, failed: true) }
            return Header(title: title, detail: line(keyboard ? "For the window in front" : "Point at a zone", display))
        }
    }

    /// The Desks side's header: how many displays the desks are put back on.
    nonisolated static func desksHeader(displayNames: [String]) -> Header {
        let detail = switch displayNames.count {
        case 0: ""
        case 1: displayNames[0]
        default: "\(displayNames.count) displays · "
            + displayNames.dropLast().joined(separator: ", ") + " and " + displayNames[displayNames.count - 1]
        }
        return Header(title: "Desks", detail: detail)
    }

    private func header(desks: Bool, keyboard: Bool) -> some View {
        let h = desks ? Self.desksHeader(displayNames: palette.displayNames)
            : Self.header(hovered: palette.hovered, grid: palette.grid, gridSelection: palette.gridSelection,
                          cards: palette.cards, size: palette.landingSize, displayNames: palette.displayNames,
                          landingDisplay: palette.landingDisplay, keyboard: keyboard, failure: failure)
        // Up to the first control on the right, and a gap before it.
        let controls = desks ? SnapPaletteGeometry.keysSegment.minX
            : keyboard ? SnapPaletteGeometry.keysGridPill.minX
            : SnapPaletteGeometry.displayChip(0, of: palette.displayNames.count)?.minX ?? SnapPaletteGeometry.gridPill.minX
        return headerLines(h, until: controls)
    }

    /// A header's two lines, from the header's left to `until`, less a gap.
    private func headerLines(_ h: Header, until controls: CGFloat) -> some View {
        let g = SnapPaletteGeometry.header
        return VStack(alignment: .leading, spacing: 2) {
            Text(h.title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Self.ink)
            Text(h.detail)
                .font(.system(size: 11))
                .monospacedDigit()
                .foregroundStyle(h.failed ? Color(hex: BotState.error.hex) : Self.dim)
        }
        .lineLimit(1)
        .contentTransition(.opacity)
        .animation(Motion.press(reduceMotion), value: h)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .island(CGRect(x: g.minX, y: g.minY, width: controls - 12 - g.minX, height: g.height))
    }

    // MARK: - The cards

    /// Whether a card's zone lies inside one drawn before it — center on the
    /// screen card's maximize — and is drawn a shade lighter, on top.
    nonisolated static func isInner(_ zone: Int, of card: PaletteCard) -> Bool {
        guard card.zones.indices.contains(zone) else { return false }
        let inner = card.zones[zone].frame
        return card.zones[..<zone].contains { outer in
            let o = outer.frame
            return o != inner && o.col <= inner.col && o.row <= inner.row
                && o.col + o.cols >= inner.col + inner.cols && o.row + o.rows >= inner.row + inner.rows
        }
    }

    private func cards(keyboard: Bool) -> some View {
        let cards = Array(palette.cards.prefix(PaletteSlots.count).enumerated())
        let focused = keyboard ? palette.keys.focus?.card : nil
        return ZStack(alignment: .topLeading) {
            ForEach(cards, id: \.offset) { ci, card in
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.white.opacity(0.035))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(focused == ci ? accent.color.opacity(0.55) : Self.edge, lineWidth: 1))
                    .animation(Motion.press(reduceMotion), value: focused == ci)
                    .island(SnapPaletteGeometry.cardRect(ci))
                    .accessibilityLabel(card.name)
            }
            ForEach(cards.flatMap { ci, card in card.zones.indices.map { ZoneSpot(card: ci, zone: $0) } }, id: \.self) { spot in
                zone(card: spot.card, index: spot.zone)
            }
        }
    }

    /// A zone by its card's slot and its place on the card.
    private struct ZoneSpot: Hashable {
        var card: Int
        var zone: Int
    }

    private func zone(card ci: Int, index zi: Int) -> some View {
        let card = palette.cards[ci], zone = card.zones[zi]
        let hot = palette.hovered == .zone(card: ci, id: zone.id, frame: zone.frame)
        let inner = Self.isInner(zi, of: card)
        return RoundedRectangle(cornerRadius: 3, style: .continuous)
            .fill(hot ? accent.color.opacity(inner ? 0.95 : 0.9) : Color.white.opacity(inner ? 0.16 : 0.10))
            .overlay(RoundedRectangle(cornerRadius: 3, style: .continuous)
                .strokeBorder(hot ? Color.white.opacity(0.85) : Self.edge, lineWidth: hot ? 1.2 : 1))
            .shadow(color: hot ? accent.color.opacity(0.6) : .clear, radius: hot ? 5 : 0)
            .animation(Motion.press(reduceMotion), value: hot)
            .island(SnapPaletteGeometry.zoneRect(card: ci, frame: zone.frame))
            .zIndex(hot ? 3 : inner ? 1 : 0)
    }

    // MARK: - The grid

    /// Whether a cell of the 12 × 6 grid is in a selection on the 24 × 12 one.
    nonisolated static func isSelected(_ cell: GridCell, in frame: GridFrame?) -> Bool {
        guard let f = frame else { return false }
        let col = cell.col * WindowGrid.columns / SnapPaletteGeometry.gridColumns
        let row = cell.row * WindowGrid.rows / SnapPaletteGeometry.gridRows
        return col >= f.col && col < f.col + f.cols && row >= f.row && row < f.row + f.rows
    }

    private var gridCells: some View {
        let columns = SnapPaletteGeometry.gridColumns
        return ZStack(alignment: .topLeading) {
            ForEach(0..<(columns * SnapPaletteGeometry.gridRows), id: \.self) { i in
                let cell = GridCell(col: i % columns, row: i / columns)
                let on = Self.isSelected(cell, in: palette.gridSelection)
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(on ? accent.color.opacity(0.85) : Self.zoneFill)
                    .overlay(RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .strokeBorder(on ? Color.white.opacity(0.5) : Self.edge, lineWidth: 1))
                    .animation(Motion.press(reduceMotion), value: on)
                    .island(SnapPaletteGeometry.cellRect(cell))
            }
        }
    }

    // MARK: - The header's controls

    /// The name a display chip has room for: the built-in screen is "Built-in".
    nonisolated static func chipName(_ name: String) -> String {
        name.hasPrefix("Built-in") ? "Built-in" : name
    }

    /// The other displays, as one segmented row: the one the zones land on
    /// is lit, the one the pointer rests on washes in the buddy's colour
    /// until it is chosen.
    @ViewBuilder private var displayChips: some View {
        let names = palette.displayNames, count = names.count
        if let first = SnapPaletteGeometry.displayChip(0, of: count),
           let last = SnapPaletteGeometry.displayChip(count - 1, of: count) {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.white.opacity(0.07))
                .island(first.union(last))
            ForEach(0..<count, id: \.self) { i in
                let on = palette.landingDisplay == i
                let resting = !on && palette.hovered == .display(i)
                // One weight lit or not, so the name never grows out of its chip.
                Text(Self.chipName(names[i]))
                    .font(.system(size: 11.5))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(on ? Self.ink : Self.dim)
                    .padding(.horizontal, 8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(on ? Color.white.opacity(0.16) : resting ? accent.color.opacity(0.22) : .clear)
                        .padding(2))
                    .animation(Motion.press(reduceMotion), value: on)
                    .animation(Motion.press(reduceMotion), value: resting)
                    .island(SnapPaletteGeometry.displayChip(i, of: count) ?? .zero)
            }
        }
    }

    /// "⇧ Grid" while dragging, at the header's end; "G Grid" from the
    /// keyboard, beside the sides. Lit while the grid shows.
    private func gridPill(keyboard: Bool) -> some View {
        let on = palette.grid
        return HStack(spacing: 5) {
            KeycapLabel(keys: keyboard ? "G" : "⇧", size: 10.5).opacity(0.8)
            Text("Grid").font(.system(size: 11.5, weight: .medium))
        }
        .foregroundStyle(on ? accent.onColor : Self.ink)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Capsule().fill(on ? accent.color : Color.white.opacity(0.06)))
        .overlay(Capsule().strokeBorder(on ? accent.color : Color.white.opacity(0.14), lineWidth: 1))
        .animation(Motion.press(reduceMotion), value: on)
        .island(keyboard ? SnapPaletteGeometry.keysGridPill : SnapPaletteGeometry.gridPill)
    }

    /// Sizes | Desks, the keyboard palette's two sides; ⇥ goes between them.
    private func sides(desks: Bool) -> some View {
        HStack(spacing: 0) {
            side("Sizes", on: !desks)
            side("Desks", on: desks)
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.07)))
        .animation(Motion.select(reduceMotion), value: desks)
        .island(SnapPaletteGeometry.keysSegment)
    }

    private func side(_ name: String, on: Bool) -> some View {
        Text(name)
            .font(.system(size: 11.5))
            .foregroundStyle(on ? Self.ink : Self.dim)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.white.opacity(on ? 0.16 : 0)))
    }

    // MARK: - The keys

    /// One key and what it does, for the line under the cards.
    struct KeyHint: Equatable, Sendable {
        var keys: String
        var label: String
    }

    /// The keys the side in front answers, in the order a hand reaches for them.
    nonisolated static func keyHints(side: SnapKeys.Side, grid: Bool) -> [KeyHint] {
        let hints: [(String, String)] = switch side {
        case .desks: [("⏎", "put it back"), ("⌘S", "save the windows as they are"), ("⇥", "sizes"), ("esc", "")]
        case .sizes where grid: [("arrows", "move"), ("⇧ arrows", "sweep"), ("G", "cards"), ("⏎", "snap"), ("esc", "")]
        case .sizes: [("← →", "zones"), ("1–8", "card"), ("G", "grid"), ("⏎", "snap"), ("⇥", "desks"), ("esc", "")]
        }
        return hints.map { KeyHint(keys: $0.0, label: $0.1) }
    }

    private var hints: some View {
        hintLine(Self.keyHints(side: palette.keys.side, grid: palette.keys.grid))
    }

    private func hintLine(_ hints: [KeyHint]) -> some View {
        HStack(spacing: 14) {
            ForEach(hints, id: \.keys) { hint in
                HStack(spacing: 5) {
                    KeycapLabel(keys: hint.keys, size: 9.5)
                        .foregroundStyle(Self.dim)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
                    if !hint.label.isEmpty { Text(hint.label) }
                }
            }
        }
        .font(.system(size: 10.5))
        .foregroundStyle(Self.faint)
        .lineLimit(1)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .contentTransition(.opacity)
        .animation(Motion.fade(reduceMotion), value: palette.keys.side)
        .island(SnapPaletteGeometry.keyHints)
    }

    // MARK: - Desks

    /// The desks in view, a few at a time, keeping the focused one among them.
    nonisolated static func visibleDesks(count: Int, focus: Int, rows: Int = SnapPaletteGeometry.deskRows) -> Range<Int> {
        guard count > 0 else { return 0..<0 }
        let shown = min(rows, count)
        let first = min(max(focus - 1, 0), count - shown)
        return first..<(first + shown)
    }

    @ViewBuilder private var desksList: some View {
        let desks = palette.desks
        if desks.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                Text("No desks yet").font(.system(size: 13, weight: .semibold)).foregroundStyle(Self.ink)
                Text("Save the windows on every display as a desk, and put them all back with one key")
                    .font(.system(size: 11)).foregroundStyle(Self.dim)
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.04)))
            .island(SnapPaletteGeometry.deskRow(0))
        } else {
            let range = Self.visibleDesks(count: desks.count, focus: palette.keys.desk)
            ForEach(Array(range.enumerated()), id: \.element) { row, i in
                deskRow(desks[i], on: palette.keys.desk == i)
                    .island(SnapPaletteGeometry.deskRow(row))
            }
        }
    }

    /// The line under a desk's name: its apps, three at most.
    nonisolated static func deskApps(_ apps: [String]) -> String {
        guard !apps.isEmpty else { return "No windows" }
        let shown = apps.prefix(3).joined(separator: ", ")
        return apps.count > 3 ? "\(shown) and \(apps.count - 3) more" : shown
    }

    /// The key on a desk's row: the digit that puts it back, here and with
    /// ⌃⌥; none for a desk with no key.
    nonisolated static func deskKey(slot: Int) -> String? {
        (1...9).contains(slot) ? "\(slot)" : nil
    }

    /// Where each window sits in a thumbnail of `size` (`DeskThumbnail.place`).
    nonisolated static func thumbnail(_ windows: [CGRect], size: CGSize) -> [CGRect] {
        DeskThumbnail.place(windows, size: size)
    }

    private func deskRow(_ desk: DeskSummary, on: Bool) -> some View {
        HStack(spacing: 14) {
            // The first display and the second, as the plan draws them; a
            // desk on one display keeps the second's room, so the names line up.
            DeskThumbnail.Pair(displays: desk.displays)
            VStack(alignment: .leading, spacing: 3) {
                Text(desk.name)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Self.ink)
                Text(Self.deskApps(desk.apps))
                    .font(.system(size: 10.5))
                    .foregroundStyle(Self.dim)
            }
            .lineLimit(1)
            Spacer(minLength: 8)
            if let key = Self.deskKey(slot: desk.slot) {
                KeycapLabel(keys: key, size: 10.5).foregroundStyle(Self.dim)
            }
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(on ? accent.color.opacity(0.16) : Color.white.opacity(0.04)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(on ? accent.color.opacity(0.5) : .clear, lineWidth: 1))
        .animation(Motion.press(reduceMotion), value: on)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Before the permission

    nonisolated static let permissionHeader = Header(title: "Allow Luna to move windows",
                                                     detail: "Snapping needs the Accessibility permission")
    nonisolated static let permissionSteps =
        "Turn Luna on in System Settings → Privacy & Security → Accessibility, then snap again."
    nonisolated static let permissionReassurance =
        "Luna reads where windows are and which app owns them, never what they show."
    nonisolated static let permissionHints = [KeyHint(keys: "⏎", label: "open System Settings"), KeyHint(keys: "esc", label: "")]

    /// Asked for before Accessibility was granted: in place of the cards,
    /// what is missing and where to grant it, and the way there.
    private var permissionNotice: some View {
        let g = SnapPaletteGeometry.header
        return ZStack(alignment: .topLeading) {
            headerLines(Self.permissionHeader, until: g.maxX + 12)
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "accessibility")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(accent.color)
                        .frame(width: 34, height: 34)
                        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(accent.color.opacity(0.14)))
                    VStack(alignment: .leading, spacing: 4) {
                        Text(Self.permissionSteps)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(Self.ink)
                        Text(Self.permissionReassurance)
                            .font(.system(size: 11))
                            .foregroundStyle(Self.dim)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 8) {
                    PrimaryButton("Open System Settings", action: onGrant)
                    SecondaryButton("Not now", action: onClose)
                }
                .padding(.leading, 46)
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.04)))
            .island(CGRect(x: g.minX, y: 58, width: g.width, height: 132))
            hintLine(Self.permissionHints)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - The rail

    /// A ring around the buddy while a window is held over it: let go and
    /// the window is parked in the notch.
    private var railGlow: some View {
        let hot = palette.hovered == .park
        let r = SnapPaletteGeometry.parkRadius + 6, c = SnapPaletteGeometry.parkCentre
        return Circle()
            .fill(accent.color.opacity(0.14))
            .overlay(Circle().strokeBorder(accent.color.opacity(0.9), lineWidth: 2))
            .shadow(color: accent.color.opacity(0.7), radius: 8)
            .opacity(hot ? 1 : 0)
            .animation(Motion.fade(reduceMotion), value: hot)
            .island(CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
            .accessibilityHidden(!hot)
    }
}

// MARK: - Keycaps

/// A key's name as the hints and pills show it: SF Symbols for the keys
/// that have one (⇧ ⏎ ⇥ ⌘ and the arrows), letters and words as text.
struct KeycapLabel: View {
    let keys: String
    let size: CGFloat

    enum Part: Equatable, Sendable {
        case symbol(String)
        case text(String)
    }

    /// The parts of a key's name, in order.
    nonisolated static func parts(_ keys: String) -> [Part] {
        let symbols: [Character: String] = [
            "⇧": "shift", "⏎": "return", "⇥": "arrow.right.to.line", "⌘": "command",
            "←": "arrow.left", "→": "arrow.right", "↑": "arrow.up", "↓": "arrow.down",
        ]
        var parts: [Part] = [], word = ""
        func endWord() {
            if !word.isEmpty { parts.append(.text(word)) }
            word = ""
        }
        for character in keys {
            if let symbol = symbols[character] {
                endWord()
                parts.append(.symbol(symbol))
            } else if character == " " {
                endWord()
            } else {
                word.append(character)
            }
        }
        endWord()
        return parts
    }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(Self.parts(keys).enumerated()), id: \.offset) { _, part in
                switch part {
                case .symbol(let name): Image(systemName: name).font(.system(size: size - 1, weight: .medium))
                case .text(let text): Text(text).font(.system(size: size, weight: .medium, design: .monospaced))
                }
            }
        }
        .accessibilityLabel(keys)
    }
}

extension View {
    /// Placed at `rect`, island-local and y-down, in a view that starts at
    /// `SnapIslandView.origin` — the palette, Fill the rest: drawn exactly
    /// where the hit-test looks.
    func island(_ rect: CGRect) -> some View {
        frame(width: rect.width, height: rect.height)
            .position(x: rect.midX - SnapIslandView.origin.x, y: rect.midY - SnapIslandView.origin.y)
    }
}
