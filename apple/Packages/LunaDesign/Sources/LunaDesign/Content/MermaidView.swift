import SwiftUI
import LunaDesign

/// Flowcharts read and laid out once per fence text (`MermaidFlow`), so a
/// thread's diagrams cost nothing per redraw.
@MainActor
public final class MermaidCache {
    public static let shared = MermaidCache(limit: 64)

    public struct Drawn {
        public let flow: MermaidFlow.Flow
        public let layout: MermaidFlow.Layout

        public init(flow: MermaidFlow.Flow, layout: MermaidFlow.Layout) {
            self.flow = flow
            self.layout = layout
        }
    }

    private let limit: Int
    /// Each fence's diagram, or nil when it isn't one Luna draws.
    private var drawn: [String: Drawn?] = [:]
    private var order: [String] = []

    public init(limit: Int) { self.limit = max(1, limit) }

    public func diagram(_ code: String) -> Drawn? {
        if let hit = drawn[code] { return hit }
        let made = MermaidFlow.parse(code).map { Drawn(flow: $0, layout: MermaidFlow.layout($0)) }
        drawn[code] = made
        order.append(code)
        if order.count > limit { drawn[order.removeFirst()] = nil }
        return made
    }
}

/// A flowchart drawn natively (Labs: Session tools): nodes in their layers,
/// edges as lines with an arrowhead and their labels, sideways scroll when wide.
public struct MermaidView: View {
    public let diagram: MermaidCache.Drawn
    public let size: CGFloat
    /// Off for a snapshot: `ImageRenderer` draws nothing inside a scroll view.
    public var scrolls = true

    public init(diagram: MermaidCache.Drawn, size: CGFloat, scrolls: Bool = true) {
        self.diagram = diagram
        self.size = size
        self.scrolls = scrolls
    }

    private var nodeSize: CGSize { CGSize(width: 140, height: 34) }
    private var gap: CGSize { CGSize(width: 44, height: 26) }
    private var across: Bool { diagram.flow.direction == .leftRight || diagram.flow.direction == .rightLeft }

    /// A node's centre from its place: layers run along the flow, slots across it.
    private func centre(_ place: MermaidFlow.Place) -> CGPoint {
        let layers = diagram.layout.layers
        let layer = [.bottomUp, .rightLeft].contains(diagram.flow.direction) ? layers - 1 - place.layer : place.layer
        let step = CGSize(width: nodeSize.width + gap.width, height: nodeSize.height + gap.height)
        let (col, row) = across ? (layer, place.slot) : (place.slot, layer)
        return CGPoint(x: CGFloat(col) * step.width + nodeSize.width / 2, y: CGFloat(row) * step.height + nodeSize.height / 2)
    }

    private var canvasSize: CGSize {
        let along = diagram.layout.layers, wide = max(1, diagram.layout.widest)
        let (cols, rows) = across ? (along, wide) : (wide, along)
        return CGSize(width: CGFloat(cols) * (nodeSize.width + gap.width) - gap.width,
                      height: CGFloat(rows) * (nodeSize.height + gap.height) - gap.height)
    }

    public var body: some View {
        Group {
            if scrolls { ScrollView(.horizontal, showsIndicators: false) { drawing } } else { drawing }
        }
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(alignment: .bottomTrailing) {
            Text("mermaid").font(.system(size: 10)).foregroundStyle(.tertiary).padding(6)
        }
        .accessibilityElement(children: .combine)
    }

    private var drawing: some View {
        let places = diagram.layout.places
        return ZStack(alignment: .topLeading) {
                Canvas { context, _ in
                    for edge in diagram.flow.edges {
                        guard let a = places[edge.from], let b = places[edge.to] else { continue }
                        let (from, to) = ends(centre(a), centre(b))
                        var line = Path()
                        line.move(to: from); line.addLine(to: to)
                        let ink = GraphicsContext.Shading.color(.secondary)
                        context.stroke(line, with: ink, lineWidth: 1.2)
                        context.fill(arrowhead(from: from, to: to), with: ink)
                    }
                }
                .frame(width: canvasSize.width, height: canvasSize.height)
                ForEach(Array(diagram.flow.edges.enumerated()), id: \.offset) { _, edge in
                    if let label = edge.label, let a = places[edge.from], let b = places[edge.to] {
                        let p = centre(a), q = centre(b)
                        Text(label).font(.system(size: size - 2)).foregroundStyle(.secondary)
                            .padding(.horizontal, 4).background(.background, in: RoundedRectangle(cornerRadius: 3))
                            .position(x: (p.x + q.x) / 2, y: (p.y + q.y) / 2)
                    }
                }
                ForEach(diagram.flow.nodes, id: \.id) { node in
                    if let place = places[node.id] {
                        nodeView(node).position(centre(place))
                    }
                }
            }
            .frame(width: canvasSize.width, height: canvasSize.height, alignment: .topLeading)
            .padding(10)
    }

    @ViewBuilder private func nodeView(_ node: MermaidFlow.Node) -> some View {
        let label = Text(node.label).font(.system(size: size - 1)).lineLimit(2).multilineTextAlignment(.center)
            .padding(.horizontal, 8).frame(width: nodeSize.width, height: nodeSize.height)
        let stroke = SettingsTheme.accent.opacity(0.45)
        switch node.shape {
        case .box: label.background(.background, in: RoundedRectangle(cornerRadius: 6)).overlay(RoundedRectangle(cornerRadius: 6).stroke(stroke))
        case .round: label.background(.background, in: Capsule()).overlay(Capsule().stroke(stroke))
        case .circle: label.background(.background, in: Ellipse()).overlay(Ellipse().stroke(stroke))
        case .diamond: label.background(.background, in: Diamond()).overlay(Diamond().stroke(stroke))
        }
    }

    /// The line between two nodes, from edge to edge rather than centre to centre.
    private func ends(_ p: CGPoint, _ q: CGPoint) -> (CGPoint, CGPoint) {
        let dx = q.x - p.x, dy = q.y - p.y
        let len = max(1, hypot(dx, dy))
        let ux = dx / len, uy = dy / len
        let hw = nodeSize.width / 2, hh = nodeSize.height / 2
        let t = min(abs(ux) > 0.001 ? hw / abs(ux) : .infinity, abs(uy) > 0.001 ? hh / abs(uy) : .infinity)
        return (CGPoint(x: p.x + ux * t, y: p.y + uy * t), CGPoint(x: q.x - ux * t, y: q.y - uy * t))
    }

    private func arrowhead(from: CGPoint, to: CGPoint) -> Path {
        let angle = atan2(to.y - from.y, to.x - from.x)
        let len: CGFloat = 7, spread: CGFloat = .pi / 7
        var head = Path()
        head.move(to: to)
        head.addLine(to: CGPoint(x: to.x - len * cos(angle - spread), y: to.y - len * sin(angle - spread)))
        head.addLine(to: CGPoint(x: to.x - len * cos(angle + spread), y: to.y - len * sin(angle + spread)))
        head.closeSubpath()
        return head
    }
}

/// A decision's diamond.
public struct Diamond: Shape {

    public init() {
    }
    public func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.midX, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.midY))
        p.addLine(to: CGPoint(x: r.midX, y: r.maxY)); p.addLine(to: CGPoint(x: r.minX, y: r.midY))
        p.closeSubpath()
        return p
    }
}
