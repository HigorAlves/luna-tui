import CoreGraphics

/// A grid frame in words, for the notch's plan lines: "Safari → left half".
/// A frame one of the snapping commands lands on reads as that command's
/// label; any other reads as where it sits ("top right").
enum PlanWords {

    static func describe(_ frame: GridFrame) -> String {
        if let command = SnapCommand.defaults.first(where: { $0.id.isGridMove && $0.target == frame }) {
            return command.label.lowercased()
        }
        let across = word(frame.col, frame.cols, WindowGrid.columns, ("left", "center", "right"))
        let down = word(frame.row, frame.rows, WindowGrid.rows, ("top", "middle", "bottom"))
        switch (down, across) {
        case (nil, nil):              return "full screen"
        case ("middle", "center"):    return "center"
        case let (d?, a?):            return "\(d) \(a)"
        case let (d, a):              return d ?? a ?? ""
        }
    }

    /// A frame on a display, as the grid frame it is closest to: a desk's
    /// windows and a move across displays are rects, not grid frames.
    static func describe(_ rect: CGRect, on usable: CGRect) -> String {
        describe(frame(of: rect, on: usable))
    }

    /// The grid frame nearest `rect`, its edges rounded to grid lines.
    static func frame(of rect: CGRect, on usable: CGRect) -> GridFrame {
        guard usable.width > 0, usable.height > 0 else { return GridFrame(col: 0, row: 0, cols: 24, rows: 12) }
        func line(_ v: CGFloat, _ origin: CGFloat, _ length: CGFloat, _ count: Int) -> Int {
            min(count, max(0, Int(((v - origin) / length * CGFloat(count)).rounded())))
        }
        let c0 = line(rect.minX, usable.minX, usable.width, WindowGrid.columns)
        let c1 = max(c0 + 1, line(rect.maxX, usable.minX, usable.width, WindowGrid.columns))
        let r0 = line(rect.minY, usable.minY, usable.height, WindowGrid.rows)
        let r1 = max(r0 + 1, line(rect.maxY, usable.minY, usable.height, WindowGrid.rows))
        return GridFrame(col: c0, row: r0, cols: c1 - c0, rows: r1 - r0)
    }

    /// Which third of an axis a span's middle is in, or nil when it spans the
    /// whole axis.
    private static func word(_ start: Int, _ length: Int, _ total: Int,
                             _ words: (String, String, String)) -> String? {
        guard length < total else { return nil }
        let middle = Double(start) + Double(length) / 2, third = Double(total) / 3
        return middle < third ? words.0 : middle > 2 * third ? words.2 : words.1
    }
}
