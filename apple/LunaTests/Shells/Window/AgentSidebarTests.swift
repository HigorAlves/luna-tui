import Testing
import SwiftUI
import AppKit
@testable import Luna
import LunaCore
import LunaDesign

/// Sessions' sidebar with nothing in it: what it says gets the column.
@MainActor
@Suite(.serialized, .tags(.ui))
struct AgentSidebarTests {
    final class Measured { var width: CGFloat? }

    /// An empty list is only as wide as its padding (16 pt): the overlay used
    /// to get that sliver, and "No sessions" broke one word a line.
    @Test func emptyStateGetsTheColumnsWidth() throws {
        let measured = Measured()
        let column = AgentsView.sidebarWidth.ideal
        let list = SidebarList(isEmpty: true) {
            VStack(alignment: .leading, spacing: 2) {}
                .padding(.horizontal, 8).padding(.vertical, 6)
        } empty: {
            Color.clear.onGeometryChange(for: CGFloat.self) { $0.size.width } action: { measured.width = $0 }
        }
        let host = NSHostingView(rootView: list.frame(width: column, height: 500).lunaEnvironment())
        host.frame = CGRect(x: 0, y: 0, width: column, height: 500)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let limit = Date().addingTimeInterval(2)
        while measured.width == nil && Date() < limit {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        #expect(measured.width != nil, "the empty state was never measured")

        #expect(measured.width == 260)
    }
}
