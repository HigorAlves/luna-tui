import SwiftUI
import LunaDesign

/// What the Layouts editor does with the pointer, decided away from the view:
/// the 24 × 12 grid drawn at a fixed 13 pt a cell, so a point is a cell by
/// division — the drawing and the hit-test read the same constant, and
/// nothing is measured.
enum LayoutEditing {

    nonisolated static let cellSize: CGFloat = 13
    nonisolated static let canvas = CGSize(width: CGFloat(WindowGrid.columns) * cellSize,
                                           height: CGFloat(WindowGrid.rows) * cellSize)
    /// Shorter than this between press and release is a click, not a drag.
    nonisolated static let clickDistance: CGFloat = 3

    /// A press and where it was let go, in the canvas's points.
    struct Drag: Equatable, Sendable {
        var start: CGPoint
        var end: CGPoint
    }

    /// What letting go does.
    enum Release: Equatable, Sendable {
        /// A click: the zone under it, or none.
        case select(Int?)
        /// A drag over free cells: a new zone.
        case add(GridFrame)
        /// A drag over a zone already there: nothing, since zones never overlap.
        case refused(GridFrame)
    }

    /// The cell under a point; past an edge, the edge's cell, since a drag
    /// may leave the canvas.
    nonisolated static func cell(at point: CGPoint) -> GridCell {
        let col = Int((point.x / cellSize).rounded(.down)), row = Int((point.y / cellSize).rounded(.down))
        return GridCell(col: min(max(col, 0), WindowGrid.columns - 1), row: min(max(row, 0), WindowGrid.rows - 1))
    }

    /// The cells a drag sweeps, both ends' cells included, whichever way it went.
    nonisolated static func frame(of drag: Drag) -> GridFrame {
        let a = cell(at: drag.start), b = cell(at: drag.end)
        return GridFrame(col: min(a.col, b.col), row: min(a.row, b.row),
                         cols: abs(a.col - b.col) + 1, rows: abs(a.row - b.row) + 1)
    }

    /// Where a zone is drawn on the canvas.
    nonisolated static func rect(of frame: GridFrame) -> CGRect {
        CGRect(x: CGFloat(frame.col) * cellSize, y: CGFloat(frame.row) * cellSize,
               width: CGFloat(frame.cols) * cellSize, height: CGFloat(frame.rows) * cellSize)
    }

    /// Whether two zones share a cell; sharing an edge is not sharing a cell.
    nonisolated static func overlaps(_ a: GridFrame, _ b: GridFrame) -> Bool {
        a.col < b.col + b.cols && b.col < a.col + a.cols && a.row < b.row + b.rows && b.row < a.row + a.rows
    }

    /// The zone under a point, by its place in `zones`.
    nonisolated static func zone(at point: CGPoint, in zones: [GridFrame]) -> Int? {
        let c = cell(at: point)
        return zones.firstIndex { overlaps($0, GridFrame(col: c.col, row: c.row, cols: 1, rows: 1)) }
    }

    nonisolated static func release(_ drag: Drag, zones: [GridFrame]) -> Release {
        if hypot(drag.end.x - drag.start.x, drag.end.y - drag.start.y) < clickDistance {
            return .select(zone(at: drag.start, in: zones))
        }
        let swept = frame(of: drag)
        return zones.contains { overlaps($0, swept) } ? .refused(swept) : .add(swept)
    }

    /// The zones with the drag's added after them, or as they were when it
    /// would overlap one.
    nonisolated static func add(drag: Drag, to zones: [GridFrame]) -> [GridFrame] {
        guard case .add(let frame) = release(drag, zones: zones) else { return zones }
        return zones + [frame]
    }

    /// The zones without the one at `index`. The last is kept: a layout with
    /// no zones is an empty card, and is not kept (`SnapLayout.validated`).
    nonisolated static func remove(_ index: Int, from zones: [GridFrame]) -> [GridFrame] {
        guard zones.count > 1, zones.indices.contains(index) else { return zones }
        var rest = zones
        rest.remove(at: index)
        return rest
    }
}

/// The 24 × 12 grid a layout is drawn on: drag across free cells to add a
/// zone, click a zone to select it, ⌫ to remove it. Zones are lettered A, B,
/// C, the order the layout's shortcut cycles them in.
struct LayoutEditor: View {
    @Binding var zones: [GridFrame]
    @Binding var selection: Int?
    /// The drag under way, for its preview.
    @State private var drag: LayoutEditing.Drag?
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let size = LayoutEditing.canvas
        ZStack(alignment: .topLeading) {
            grid
            ForEach(zones.indices, id: \.self) { zone($0) }
            if let drag { preview(drag) }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .background(SettingsTheme.tile, in: .rect(cornerRadius: 6, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(SettingsTheme.cardStroke))
        .contentShape(.rect)
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { value in
                drag = LayoutEditing.Drag(start: value.startLocation, end: value.location)
            }
            .onEnded { value in
                let done = LayoutEditing.Drag(start: value.startLocation, end: value.location)
                drag = nil
                focused = true
                switch LayoutEditing.release(done, zones: zones) {
                case .select(let zone): selection = zone
                case .add(let frame):
                    zones.append(frame)
                    selection = zones.count - 1
                case .refused: break
                }
            })
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(keys: [.delete, .deleteForward]) { _ in
            guard let selection else { return .ignored }
            removeZone(selection)
            return .handled
        }
        .animation(Motion.press(reduceMotion), value: selection)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Layout grid, \(zones.count) zones")
    }

    /// Removes the zone at `index`, as ⌫ does; the last one stays.
    private func removeZone(_ index: Int) {
        let rest = LayoutEditing.remove(index, from: zones)
        guard rest != zones else { return }
        zones = rest
        selection = nil
    }

    /// The cells, a hairline between each, every fourth column a shade
    /// stronger so thirds and quarters can be counted off.
    private var grid: some View {
        Canvas { context, size in
            let cell = LayoutEditing.cellSize
            for col in 1..<WindowGrid.columns {
                let x = CGFloat(col) * cell
                let strong = col % 4 == 0
                context.stroke(Path { $0.move(to: CGPoint(x: x, y: 0)); $0.addLine(to: CGPoint(x: x, y: size.height)) },
                               with: .color(.primary.opacity(strong ? 0.12 : 0.06)), lineWidth: 0.5)
            }
            for row in 1..<WindowGrid.rows {
                let y = CGFloat(row) * cell
                let strong = row % 4 == 0
                context.stroke(Path { $0.move(to: CGPoint(x: 0, y: y)); $0.addLine(to: CGPoint(x: size.width, y: y)) },
                               with: .color(.primary.opacity(strong ? 0.12 : 0.06)), lineWidth: 0.5)
            }
        }
        .allowsHitTesting(false)
    }

    private func zone(_ index: Int) -> some View {
        let rect = LayoutEditing.rect(of: zones[index]).insetBy(dx: 1.5, dy: 1.5)
        let on = selection == index
        return RoundedRectangle(cornerRadius: 5, style: .continuous)
            .fill(on ? SettingsTheme.accent.opacity(0.32) : SettingsTheme.accentWash)
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous)
                .strokeBorder(SettingsTheme.accent, lineWidth: on ? 2 : 1.25))
            .overlay(Text(LayoutLetters.letter(index))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(SettingsTheme.accent))
            .frame(width: rect.width, height: rect.height)
            .offset(x: rect.minX, y: rect.minY)
            .allowsHitTesting(false)
            .accessibilityLabel("Zone \(LayoutLetters.letter(index))")
            .accessibilityAddTraits(on ? .isSelected : [])
    }

    /// The cells the drag would take: dashed in the accent where they are
    /// free, in grey over a zone already there, where letting go adds nothing.
    @ViewBuilder
    private func preview(_ drag: LayoutEditing.Drag) -> some View {
        switch LayoutEditing.release(drag, zones: zones) {
        case .select:
            EmptyView()
        case .add(let frame), .refused(let frame):
            let free = LayoutEditing.release(drag, zones: zones) != .refused(frame)
            let rect = LayoutEditing.rect(of: frame).insetBy(dx: 1.5, dy: 1.5)
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(free ? SettingsTheme.accentWash : Color.secondary.opacity(0.12))
                .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(free ? SettingsTheme.accent : Color.secondary,
                                  style: StrokeStyle(lineWidth: 1.25, dash: [4, 3])))
                .frame(width: rect.width, height: rect.height)
                .offset(x: rect.minX, y: rect.minY)
                .allowsHitTesting(false)
        }
    }
}
