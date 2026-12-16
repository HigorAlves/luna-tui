import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Mermaid drawn on the Mac (Labs: Session tools, pin 22): a flowchart's
/// nodes and edges, laid out in layers by the longest path.
struct MermaidFlowTests {
    @Test func aFlowchartsNodesLabelsAndEdgesAreRead() throws {
        let flow = try #require(MermaidFlow.parse("""
        graph LR
          A[Terminal answers] --> B(PostToolUse)
          B -->|same tool id| C{cancelHeld}
          C -- fades --> D((Card fades));
          %% a comment
          classDef hot fill:#f00
        """))
        #expect(flow.direction == .leftRight)
        #expect(flow.nodes.map(\.id) == ["A", "B", "C", "D"])
        #expect(flow.nodes.map(\.label) == ["Terminal answers", "PostToolUse", "cancelHeld", "Card fades"])
        #expect(flow.nodes.map(\.shape) == [.box, .round, .diamond, .circle])
        #expect(flow.edges == [MermaidFlow.Edge(from: "A", to: "B", label: nil),
                               MermaidFlow.Edge(from: "B", to: "C", label: "same tool id"),
                               MermaidFlow.Edge(from: "C", to: "D", label: "fades")])
    }

    @Test func chainsTopDownAndBareNodes() throws {
        let flow = try #require(MermaidFlow.parse("flowchart TD\n  start --> mid --> finish\n  start --> finish"))
        #expect(flow.direction == .topDown)
        #expect(flow.nodes.map(\.id) == ["start", "mid", "finish"])
        #expect(flow.nodes.first?.label == "start", "a bare node is its own label")
        #expect(flow.edges.count == 3)
    }

    @Test func theLongestPathGivesEachNodeItsLayer() throws {
        let flow = try #require(MermaidFlow.parse("graph TD\nA-->B\nB-->C\nA-->C\nA-->D"))
        let layout = MermaidFlow.layout(flow)
        func place(_ id: String) -> MermaidFlow.Place? { layout.places[id] }
        #expect(place("A") == .init(layer: 0, slot: 0))
        #expect(place("B") == .init(layer: 1, slot: 0))
        #expect(place("D") == .init(layer: 1, slot: 1))
        #expect(place("C") == .init(layer: 2, slot: 0), "below B, not beside it: the longest path")
        #expect(layout.layers == 3 && layout.widest == 2)
    }

    @Test func aCycleStillLaysOut() throws {
        let flow = try #require(MermaidFlow.parse("graph LR\nA-->B\nB-->A"))
        let layout = MermaidFlow.layout(flow)
        #expect(layout.places["A"]?.layer == 0 && layout.places["B"]?.layer == 1)
    }

    @Test func anythingElseIsNotSupported() {
        #expect(MermaidFlow.parse("sequenceDiagram\n  A->>B: hi") == nil)
        #expect(MermaidFlow.parse("pie title Pets\n\"Dogs\" : 3") == nil)
        #expect(MermaidFlow.parse("graph TD") == nil, "nothing to draw")
        #expect(MermaidFlow.unsupported == "Diagram type not supported")
    }
}

/// Laid out once per fence text.
@MainActor
struct MermaidCacheTests {
    @Test func aFenceIsReadOnce() {
        let cache = MermaidCache(limit: 2)
        let a = cache.diagram("graph LR\nA-->B")
        #expect(a?.layout.layers == 2)
        #expect(cache.diagram("graph LR\nA-->B")?.flow == a?.flow)
        #expect(cache.diagram("sequenceDiagram\nA->>B: x") == nil)
    }
}
