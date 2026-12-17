#if !APPSTORE
import Foundation
import CoreGraphics
import LunaMachine

/// Pure: where the Harness charts' hover looks. A chart's scales come from its data alone, so nothing a pointer does
/// can move them; a day is the UTC day everywhere; a pointer snaps to the nearest day, row, point or cell and lets go
/// only when it leaves the plot.
enum ChartHover {
    // MARK: One definition of a day

    static let dayLength: TimeInterval = 86_400

    /// The Harness's days are UTC days. A Chart's own `unit: .day` bins by the Mac's calendar, hours off from them.
    static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()

    static func start(of date: Date) -> Date { utc.startOfDay(for: date) }

    /// Where a day's column is drawn: the middle of its 24 hours.
    static func middle(of day: Date) -> Date { start(of: day).addingTimeInterval(dayLength / 2) }

    /// "Monday, Mar 2", read in UTC.
    static func title(_ day: Date) -> String { day.formatted(Date.FormatStyle(timeZone: .gmt).weekday(.wide).month().day()) }

    // MARK: The fixed scales

    /// From the first day's start to the last day's end, so the last band is inside it. Only the data decides it.
    static func xDomain(days: [Date]) -> ClosedRange<Date> {
        let starts = days.map(start(of:))
        guard let first = starts.min(), let last = starts.max() else {
            let now = start(of: Date(timeIntervalSince1970: 0))
            return now...now.addingTimeInterval(dayLength)
        }
        return first...last.addingTimeInterval(dayLength)
    }

    /// Above everything the chart draws, at a number the axis can name: 14 is 15, 7.2 is 8, 100 is 100.
    static func yTop(_ values: [Double]) -> Double {
        let top = values.filter(\.isFinite).max() ?? 0
        guard top > 0 else { return 1 }
        let magnitude = pow(10, floor(log10(top)))
        let n = top / magnitude
        let step = [1, 1.2, 1.5, 2, 2.5, 3, 4, 5, 6, 8, 10].first { $0 >= n - 1e-9 } ?? 10
        return step * magnitude
    }

    /// The least and the most of `values`, widened by a share of their span (a single value by one) so no mark sits on the edge.
    static func paddedRange(_ values: [Double], by share: Double) -> ClosedRange<Double> {
        let finite = values.filter(\.isFinite)
        guard let low = finite.min(), let high = finite.max() else { return 0...1 }
        let pad = max((high - low) * share, high == low ? 1 : 0)
        return (low - pad)...(high + pad)
    }

    /// The tallest day's total and each rule (a limit, an average) the chart draws.
    static func stackedTop(_ stacked: OpsCharts.Stacked, rules: [Double?]) -> Double {
        let totals = Dictionary(grouping: stacked.rows, by: \.date).values.map { $0.reduce(0) { $0 + $1.value } }
        return yTop(totals + rules.compactMap { $0 })
    }

    // MARK: Positions on the plot

    static func x(of date: Date, width: CGFloat, domain: ClosedRange<Date>) -> CGFloat {
        let span = domain.upperBound.timeIntervalSince(domain.lowerBound)
        return span > 0 ? width * date.timeIntervalSince(domain.lowerBound) / span : 0
    }

    /// A day's band, across its 24 hours.
    static func band(of day: Date, width: CGFloat, domain: ClosedRange<Date>) -> ClosedRange<CGFloat> {
        let from = start(of: day)
        return x(of: from, width: width, domain: domain)...x(of: from.addingTimeInterval(dayLength), width: width, domain: domain)
    }

    /// The day nearest to a pointer `x` points into the plot; none outside the plot. A gap between two columns still has a nearest day.
    static func day(atX x: CGFloat, width: CGFloat, domain: ClosedRange<Date>, days: [Date]) -> Date? {
        guard width > 0, x >= 0, x <= width, !days.isEmpty else { return nil }
        let at = domain.lowerBound.addingTimeInterval(domain.upperBound.timeIntervalSince(domain.lowerBound) * Double(x / width))
        return days.min { abs(at.timeIntervalSince(middle(of: $0))) < abs(at.timeIntervalSince(middle(of: $1))) }
    }

    // MARK: The card

    /// Beside the band, never over it: right if it fits, else left; level with the plot's top, inside `bounds`, and off the pointer.
    static func cardOrigin(beside band: CGRect, card: CGSize, in bounds: CGRect, pointer: CGPoint?, gap: CGFloat = 10) -> CGPoint {
        let y = max(bounds.minY, min(band.minY, bounds.maxY - card.height))
        func rect(_ x: CGFloat) -> CGRect { CGRect(x: x, y: y, width: card.width, height: card.height) }
        let right = band.maxX + gap, left = band.minX - gap - card.width
        for x in [right, left] {
            let r = rect(x)
            if r.minX >= bounds.minX, r.maxX <= bounds.maxX, !(pointer.map { r.insetBy(dx: -4, dy: -4).contains($0) } ?? false) { return r.origin }
        }
        return CGPoint(x: max(bounds.minX, min(right, bounds.maxX - card.width)), y: y)
    }

    /// A row's card: below the row inside its own list if it fits, else above it there, else above it anywhere in `bounds`,
    /// else below it there; clamped into `bounds`. It never covers the row while any side has room, and a pointer on the row is never under it.
    static func rowCardOrigin(row: CGRect, card: CGSize, list: CGRect, bounds: CGRect, pointerX: CGFloat, gap: CGFloat = 4) -> CGPoint {
        let x = max(bounds.minX, min(pointerX - 20, bounds.maxX - card.width))
        let below = row.maxY + gap, above = row.minY - gap - card.height
        let candidates: [(y: CGFloat, within: CGRect)] = [(below, list), (above, list), (above, bounds), (below, bounds)]
        for c in candidates where c.y >= c.within.minY && c.y + card.height <= c.within.maxY { return CGPoint(x: x, y: c.y) }
        return CGPoint(x: x, y: max(bounds.minY, min(below, bounds.maxY - card.height)))
    }

    // MARK: Lists, points and grids

    /// The row at `y`; between two rows, the nearer one; none above the first or below the last.
    static func row(atY y: CGFloat, in rows: [(id: String, minY: CGFloat, maxY: CGFloat)]) -> String? {
        guard let top = rows.map(\.minY).min(), let bottom = rows.map(\.maxY).max(), y >= top, y <= bottom else { return nil }
        return rows.min { distance(y, $0.minY, $0.maxY) < distance(y, $1.minY, $1.maxY) }?.id
    }

    private static func distance(_ y: CGFloat, _ minY: CGFloat, _ maxY: CGFloat) -> CGFloat { y < minY ? minY - y : y > maxY ? y - maxY : 0 }

    static func nearest(to point: CGPoint, in points: [(id: String, point: CGPoint)]) -> String? {
        points.min { hypot($0.point.x - point.x, $0.point.y - point.y) < hypot($1.point.x - point.x, $1.point.y - point.y) }?.id
    }

    /// The cell of a grid a point is in, a cell owning half the gap on each side; none outside the grid.
    static func cell(at point: CGPoint, origin: CGPoint, pitch: CGSize, rows: Int, columns: Int) -> (row: Int, column: Int)? {
        let dx = point.x - origin.x, dy = point.y - origin.y
        guard pitch.width > 0, pitch.height > 0, dx >= 0, dy >= 0 else { return nil }
        let column = Int(dx / pitch.width), row = Int(dy / pitch.height)
        return column < columns && row < rows ? (row, column) : nil
    }
}
#endif
