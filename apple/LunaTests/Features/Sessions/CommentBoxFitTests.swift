import Testing
import SwiftUI
import AppKit
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The comment box fits the inspector however narrow it is dragged (360 pt,
/// less the reader's gutter and the box's padding): nothing pushes the
/// column wider, so no button or label is cut off at its edge.
@MainActor
@Suite(.tags(.ui))
struct CommentBoxFitTests {
    /// The room a box's rows have in a 360 pt inspector.
    static let room: CGFloat = 280

    /// The narrowest the row can be drawn: what it takes when offered almost nothing.
    private func width<V: View>(_ view: V) -> CGFloat {
        NSHostingController(rootView: view.lunaEnvironment()).sizeThatFits(in: CGSize(width: 1, height: 400)).width
    }

    @Test func theKindsFitANarrowColumn() {
        #expect(width(CommentKindRow(kind: .constant(.question), place: "4. Tests")) <= Self.room)
        #expect(width(CommentKindRow(kind: .constant(.fix), place: "HookServer.swift:456–458", monospacedPlace: true)) <= Self.room)
    }

    @Test func theButtonsFitANarrowColumn() {
        #expect(width(CommentActions(canSend: true, sendHelp: "", onCancel: {}, onAdd: {}, onSend: {})) <= Self.room)
        let withSuggest = CommentActions(canSend: true, sendHelp: "", onCancel: {}, onAdd: {}, onSend: {}) { compact in
            if compact { Image(systemName: "chevron.left.forwardslash.chevron.right") }
            else { Label("Suggest code", systemImage: "chevron.left.forwardslash.chevron.right") }
        }
        #expect(width(withSuggest) <= Self.room)
    }
}
