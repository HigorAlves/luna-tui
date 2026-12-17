#if !APPSTORE
import Charts
import LunaDesign
import SwiftUI

// One hover for every chart of the Harness window. A chart's scales are fixed from its data (`ChartHover`), so a hover
// can't move them; the band sits behind the plot and the card over it, both drawn from the plot's frame and never as
// marks or annotations in the chart; the pointer snaps to the nearest day, row, point or cell and lets go only when it
// leaves the plot or the list. `start` is only for the snapshot suite: what is hovered when the chart first shows.

// MARK: - Day charts

private struct DayHover<Card: View>: ViewModifier {
    let days: [Date]
    let domain: ClosedRange<Date>
    @Binding var hovered: Date?
    let start: Date?
    @ViewBuilder let card: (Date) -> Card
    @State private var pointer: CGPoint?
    @State private var cardSize: CGSize = .zero
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .chartBackground { proxy in
                GeometryReader { geo in
                    if let frame = proxy.plotFrame, let day = hovered {
                        let plot = geo[frame], band = ChartHover.band(of: day, width: plot.width, domain: domain)
                        Rectangle().fill(Color.primary.opacity(0.07))
                            .frame(width: band.upperBound - band.lowerBound, height: plot.height)
                            .offset(x: plot.minX + band.lowerBound, y: plot.minY)
                    }
                }
            }
            .chartOverlay { proxy in
                GeometryReader { geo in
                    if let frame = proxy.plotFrame {
                        let plot = geo[frame]
                        ZStack(alignment: .topLeading) {
                            Color.clear.contentShape(Rectangle()).frame(width: plot.width, height: plot.height)
                                .onContinuousHover { phase in
                                    switch phase {
                                    case .active(let at):
                                        let day = ChartHover.day(atX: at.x, width: plot.width, domain: domain, days: days)
                                        if hovered != day { hovered = day }
                                        pointer = CGPoint(x: plot.minX + at.x, y: plot.minY + at.y)
                                    case .ended:
                                        if hovered != nil { hovered = nil }
                                    }
                                }
                                .offset(x: plot.minX, y: plot.minY)
                            if let day = hovered {
                                let band = ChartHover.band(of: day, width: plot.width, domain: domain)
                                let beside = CGRect(x: plot.minX + band.lowerBound, y: plot.minY, width: band.upperBound - band.lowerBound, height: plot.height)
                                let origin = ChartHover.cardOrigin(beside: beside, card: cardSize, in: geo.frame(in: .local), pointer: pointer)
                                card(day).fixedSize()
                                    .onGeometryChange(for: CGSize.self, of: \.size) { cardSize = $0 }
                                    .opacity(cardSize == .zero ? 0 : 1)
                                    .offset(x: origin.x, y: origin.y)
                                    .allowsHitTesting(false)
                            }
                        }
                        .animation(reduceMotion ? nil : Motion.press(false), value: hovered)
                    }
                }
            }
            .onAppear { if hovered == nil { hovered = start } }
    }
}

extension View {
    /// Hover for a chart of UTC days whose x scale is `ChartHover.xDomain(days:)`. The card, when there is one, sits beside the day's band.
    func dayHover<Card: View>(days: [Date], hovered: Binding<Date?>, start: Date? = nil, @ViewBuilder card: @escaping (Date) -> Card) -> some View {
        modifier(DayHover(days: days, domain: ChartHover.xDomain(days: days), hovered: hovered, start: start, card: card))
    }

    func dayHover(days: [Date], hovered: Binding<Date?>, start: Date? = nil) -> some View {
        dayHover(days: days, hovered: hovered, start: start) { _ in EmptyView() }
    }
}

/// An x axis of UTC days: a label under the column's middle, a weekday or, over ten days, every seventh day's date.
func utcDayAxis(_ days: [Date]) -> some AxisContent {
    let many = days.count > 10
    let marked = many ? days.enumerated().filter { $0.offset % 7 == 0 }.map(\.element) : days
    return AxisMarks(values: marked.map(ChartHover.middle(of:))) { value in
        AxisValueLabel {
            if let date = value.as(Date.self) {
                let style = Date.FormatStyle(timeZone: .gmt)
                Text(date.formatted(many ? style.month(.abbreviated).day() : style.weekday(.abbreviated)))
            }
        }
    }
}

// MARK: - Rows and points

private struct HoverRowFrames: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) { value.merge(nextValue()) { $1 } }
}

private let hoverSpace = "chartRows"

extension View {
    /// Marks a row (or a point) of a list that has `rowHover`: it reports where it is.
    func hoverRow(_ id: String) -> some View {
        background(GeometryReader { g in Color.clear.preference(key: HoverRowFrames.self, value: [id: g.frame(in: .named(hoverSpace))]) })
    }

    /// One hover region for the whole list: the row nearest the pointer (`points`: the nearest mark, in two dimensions) is
    /// hovered, so moving from one to the next passes through no "none"; it clears when the pointer leaves the list.
    func rowHover(_ hovered: Binding<String?>, start: String? = nil, points: Bool = false) -> some View {
        modifier(RowHover(hovered: hovered, start: start, points: points, card: nil))
    }

    /// The same, and a card for the hovered row, drawn by the screen's `hoverCardHost` above every card of it, where it has room.
    func rowHover<Card: View>(_ hovered: Binding<String?>, start: String? = nil, points: Bool = false, @ViewBuilder card: @escaping (String) -> Card) -> some View {
        modifier(RowHover(hovered: hovered, start: start, points: points, card: { AnyView(card($0)) }))
    }

    /// The screen's layer for hover cards: it draws over everything in it, so a card that leaves its own card is never under the next one.
    func hoverCardHost() -> some View {
        coordinateSpace(.named(hostSpace))
            .overlayPreferenceValue(HoverCardKey.self) { specs in
                GeometryReader { g in HoverCardLayer(spec: specs.last, size: g.size) }.allowsHitTesting(false)
            }
    }
}

private let hostSpace = "hoverHost"

private struct HoverCardSpec {
    /// In the host's space.
    let row, list: CGRect
    let pointerX: CGFloat
    let view: AnyView
}

private struct HoverCardKey: PreferenceKey {
    static var defaultValue: [HoverCardSpec] { [] }
    static func reduce(value: inout [HoverCardSpec], nextValue: () -> [HoverCardSpec]) { value += nextValue() }
}

private struct HoverCardLayer: View {
    let spec: HoverCardSpec?
    let size: CGSize
    @State private var cardSize: CGSize = .zero

    var body: some View {
        if let spec {
            let origin = ChartHover.rowCardOrigin(row: spec.row, card: cardSize, list: spec.list, bounds: CGRect(origin: .zero, size: size), pointerX: spec.pointerX)
            spec.view.fixedSize()
                .onGeometryChange(for: CGSize.self, of: \.size) { cardSize = $0 }
                .opacity(cardSize == .zero ? 0 : 1)
                .offset(x: origin.x, y: origin.y)
        }
    }
}

private struct RowHover: ViewModifier {
    @Binding var hovered: String?
    let start: String?
    let points: Bool
    let card: ((String) -> AnyView)?
    @State private var frames: [String: CGRect] = [:]
    @State private var pointerX: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .coordinateSpace(.named(hoverSpace))
            .onPreferenceChange(HoverRowFrames.self) { frames = $0 }
            .contentShape(.rect)
            .onContinuousHover(coordinateSpace: .named(hoverSpace)) { phase in
                switch phase {
                case .active(let at):
                    let id = points
                        ? ChartHover.nearest(to: at, in: frames.map { (id: $0.key, point: CGPoint(x: $0.value.midX, y: $0.value.midY)) })
                        : ChartHover.row(atY: at.y, in: frames.map { (id: $0.key, minY: $0.value.minY, maxY: $0.value.maxY) })
                    if hovered != id { hovered = id }
                    pointerX = at.x
                case .ended:
                    if hovered != nil { hovered = nil }
                }
            }
            .background {
                if let card {
                    GeometryReader { g in
                        let list = g.frame(in: .named(hostSpace))
                        Color.clear.preference(key: HoverCardKey.self, value: hovered.flatMap { id in
                            frames[id].map { [HoverCardSpec(row: $0.offsetBy(dx: list.minX, dy: list.minY), list: list, pointerX: list.minX + pointerX, view: card(id))] }
                        } ?? [])
                    }
                }
            }
            .onAppear { if hovered == nil { hovered = start } }
    }
}

extension Animation {
    /// What a hover moves with: nothing under Reduce Motion.
    static func hover(_ reduceMotion: Bool) -> Animation? { reduceMotion ? nil : Motion.press(false) }
}
#endif
