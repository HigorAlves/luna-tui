import Foundation

/// A ```mermaid fence drawn on the Mac (Labs: Session tools, the Ghostex
/// study's pin 22): `graph`/`flowchart` only, read into nodes and edges and
/// laid out in layers by the longest path. Pure; anything else is shown as
/// the code it is, with "Diagram type not supported". No web view, no JS.
public enum MermaidFlow {
    public enum Direction: Equatable, Sendable { case topDown, leftRight, bottomUp, rightLeft }
    public enum Shape: Equatable, Sendable { case box, round, diamond, circle }

    public struct Node: Equatable, Sendable {
        public let id: String
        public var label: String
        public var shape: Shape

        public init(id: String, label: String, shape: Shape) {
            self.id = id
            self.label = label
            self.shape = shape
        }
    }

    public struct Edge: Equatable, Sendable {
        public let from: String
        public let to: String
        public let label: String?

        public init(from: String, to: String, label: String?) {
            self.from = from
            self.to = to
            self.label = label
        }
    }

    public struct Flow: Equatable, Sendable {
        public let direction: Direction
        public let nodes: [Node]
        public let edges: [Edge]

        public init(direction: Direction, nodes: [Node], edges: [Edge]) {
            self.direction = direction
            self.nodes = nodes
            self.edges = edges
        }
    }

    /// A node's layer (along the flow) and slot (across it).
    public struct Place: Equatable, Sendable {
        public let layer: Int
        public let slot: Int

        public init(layer: Int, slot: Int) {
            self.layer = layer
            self.slot = slot
        }
    }

    public struct Layout: Equatable, Sendable {
        public let places: [String: Place]
        public let layers: Int
        /// The most nodes in one layer.
        public let widest: Int

        public init(places: [String: Place], layers: Int, widest: Int) {
            self.places = places
            self.layers = layers
            self.widest = widest
        }
    }

    public nonisolated static let unsupported = "Diagram type not supported"

    // MARK: - Reading

    public nonisolated static func parse(_ text: String) -> Flow? {
        var lines = text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !$0.hasPrefix("%%") }
        guard let head = lines.first else { return nil }
        let words = head.split(separator: " ")
        guard let kind = words.first, kind == "graph" || kind == "flowchart" else { return nil }
        let direction: Direction = switch words.dropFirst().first.map(String.init) ?? "TD" {
        case "LR": .leftRight
        case "RL": .rightLeft
        case "BT": .bottomUp
        default: .topDown
        }
        lines.removeFirst()
        var nodes: [Node] = []
        var edges: [Edge] = []
        func note(_ node: Node) {
            if let i = nodes.firstIndex(where: { $0.id == node.id }) {
                // A later mention with a label names it; a bare one leaves it be.
                if node.label != node.id { nodes[i].label = node.label; nodes[i].shape = node.shape }
            } else {
                nodes.append(node)
            }
        }
        let skipped = ["classDef", "class ", "style ", "linkStyle", "click ", "subgraph", "end", "direction "]
        for raw in lines {
            let line = raw.hasSuffix(";") ? String(raw.dropLast()) : raw
            if skipped.contains(where: { line == $0 || line.hasPrefix($0) }) { continue }
            let (parts, labels) = split(line)
            let found = parts.compactMap(node)
            guard found.count == parts.count, !found.isEmpty else { continue }
            found.forEach(note)
            for i in 0..<(found.count - 1) { edges.append(Edge(from: found[i].id, to: found[i + 1].id, label: labels[i])) }
        }
        guard !nodes.isEmpty else { return nil }
        return Flow(direction: direction, nodes: nodes, edges: edges)
    }

    /// A line cut at its arrows: the node texts, and each arrow's label.
    private nonisolated static func split(_ line: String) -> (parts: [String], labels: [String?]) {
        // `A -- text --> B` and `A -->|text| B`, `-.->`, `==>`, `---`.
        let arrow = #/\s*(?:--\s+([^-][^>]*?)\s+-->|-->\|([^|]*)\||==>\|([^|]*)\||-\.->\|([^|]*)\||-->|==>|-\.->|---|--o|--x)\s*/#
        var parts: [String] = [], labels: [String?] = []
        var rest = line[...]
        while let m = rest.firstMatch(of: arrow) {
            parts.append(String(rest[..<m.range.lowerBound]))
            let label = [m.output.1, m.output.2, m.output.3, m.output.4].compactMap { $0 }.first.map { $0.trimmingCharacters(in: .whitespaces) }
            labels.append(label.flatMap { $0.isEmpty ? nil : $0 })
            rest = rest[m.range.upperBound...]
        }
        parts.append(String(rest))
        return (parts.map { $0.trimmingCharacters(in: .whitespaces) }, labels)
    }

    /// `A`, `A[box]`, `A(round)`, `A{diamond}`, `A((circle))`, quotes taken off.
    private nonisolated static func node(_ text: String) -> Node? {
        guard let m = text.wholeMatch(of: #/([A-Za-z0-9_]+)\s*(?:(\(\()(.*)\)\)|(\[)(.*)\]|(\()(.*)\)|(\{)(.*)\}|(>)(.*)\])?/#) else { return nil }
        let id = String(m.output.1)
        func clean(_ s: Substring?) -> String? {
            s.map { $0.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\"")) }
        }
        if let l = clean(m.output.3) { return Node(id: id, label: l, shape: .circle) }
        if let l = clean(m.output.5) { return Node(id: id, label: l, shape: .box) }
        if let l = clean(m.output.7) { return Node(id: id, label: l, shape: .round) }
        if let l = clean(m.output.9) { return Node(id: id, label: l, shape: .diamond) }
        if let l = clean(m.output.11) { return Node(id: id, label: l, shape: .box) }
        return Node(id: id, label: id, shape: .box)
    }

    // MARK: - Laying out

    /// Each node's layer is the longest path to it from a node nothing points
    /// at (an edge closing a cycle is left out); its slot, its order of
    /// appearance within the layer.
    public nonisolated static func layout(_ flow: Flow) -> Layout {
        let ids = flow.nodes.map(\.id)
        let order = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, $0) })
        // Back edges by a depth-first walk in the order nodes were written.
        var state: [String: Int] = [:]   // 1 on the path, 2 done
        var forward: [Edge] = []
        let out = Dictionary(grouping: flow.edges, by: \.from)
        func visit(_ id: String) {
            state[id] = 1
            for e in out[id] ?? [] {
                if state[e.to] == 1 { continue }   // closes a cycle
                forward.append(e)
                if state[e.to] == nil { visit(e.to) }
            }
            state[id] = 2
        }
        for id in ids where state[id] == nil { visit(id) }
        var layer = Dictionary(uniqueKeysWithValues: ids.map { ($0, 0) })
        // Longest path: relax until nothing moves (the graph is acyclic now).
        for _ in 0..<ids.count {
            var moved = false
            for e in forward where layer[e.to, default: 0] < layer[e.from, default: 0] + 1 {
                layer[e.to] = layer[e.from, default: 0] + 1
                moved = true
            }
            if !moved { break }
        }
        var places: [String: Place] = [:]
        var filled: [Int: Int] = [:]
        for id in ids.sorted(by: { order[$0]! < order[$1]! }) {
            let l = layer[id] ?? 0
            places[id] = Place(layer: l, slot: filled[l, default: 0])
            filled[l, default: 0] += 1
        }
        return Layout(places: places, layers: (layer.values.max() ?? 0) + 1, widest: filled.values.max() ?? 0)
    }
}
