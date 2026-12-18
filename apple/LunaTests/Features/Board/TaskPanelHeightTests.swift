import AppKit
import LunaMachine
import SwiftUI
import Testing
@testable import Luna
import LunaCore
import LunaDesign

/// The right-side panels at short windows: every row of the page's rail and of the inspector is inside a scroll view, never clipped
/// to the window's height. Hosted windows from 680 (the shortest the window gets) up.
@MainActor
@Suite(.tags(.ui))
struct TaskPanelHeightTests {
    private static let fixtures = LunaSources.appRoot
        .appending(path: "Packages/LunaMachine/Tests/LunaMachineTests/Fixtures/task-view")

    private func host<V: View>(_ view: V, width: CGFloat, height: CGFloat) async throws -> (NSWindow, NSView) {
        let host = NSHostingView(rootView: view.frame(width: width, height: height).lunaEnvironment())
        host.frame = CGRect(x: 0, y: 0, width: width, height: height)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -9000, y: -9000))
        window.orderFrontRegardless()
        host.layoutSubtreeIfNeeded()
        // Laid out when the scroll views are there and their frames hold still for three looks in a row.
        var last: [CGRect] = [], same = 0
        let end = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < end, same < 3 {
            try await Task.sleep(for: .milliseconds(20))
            host.layoutSubtreeIfNeeded()
            let now = scrolls(host).map(\.frame)
            same = !now.isEmpty && now == last ? same + 1 : 0
            last = now
        }
        #expect(same >= 3, "the hosted page was never laid out")
        return (window, host)
    }

    /// Every scroll view in the window, its frame from the top left, and how tall its content is.
    private func scrolls(_ root: NSView) -> [(frame: CGRect, content: CGFloat)] {
        var out: [(CGRect, CGFloat)] = []
        func walk(_ v: NSView) {
            if let s = v as? NSScrollView {
                let r = s.convert(s.bounds, to: root)
                let top = root.isFlipped ? r.minY : root.bounds.height - r.maxY
                out.append((CGRect(x: r.minX, y: top, width: r.width, height: r.height), s.documentView?.frame.height ?? 0))
            }
            v.subviews.forEach(walk)
        }
        walk(root)
        return out
    }

    private func page(_ key: String, compact: Bool, longTitle: Bool = false) async throws -> some View {
        let all = try JSONDecoder().decode([WireValue].self, from: Data(contentsOf: Self.fixtures.appending(path: "tasks.json")))
        let rig = MachineBoardRig(tickets: all)
        try await rig.live()
        let id = UUID(uuidString: rig.domain.tickets.values.first { $0.identifier == key }!.id)!
        if longTitle { rig.store.edit(id) { $0.title = String(repeating: "Keep the cart across every browser session and device ", count: 3) } }
        let detail = try JSONDecoder().decode(TicketDetail.self, from: Data(contentsOf: Self.fixtures.appending(path: "detail-\(key).json")))
        let store = rig.store
        let ws = TicketWorkspace(id: id, source: rig.domain, verbs: TicketVerbs(source: rig.domain, store: { store }), detail: detail, drawsJourney: !compact)
        return TicketPage(workspace: ws, task: store.task(id)!, order: [id], onOpenSession: { _ in }, onBack: {}, onOpen: { _ in }, compact: compact, onOpenPage: compact ? {} : nil).environment(store)
            .keyRoot(KeyRouter())
    }

    @Test(arguments: [680.0, 800, 1000])
    func theInspectorScrollsFromItsHeadAndOnlyTheCommentBoxStays(_ height: Double) async throws {
        let (window, root) = try await host(try await page("ATL-3", compact: true, longTitle: true), width: 360, height: height)
        defer { window.close() }
        let main = try #require(scrolls(root).max { $0.frame.height < $1.frame.height }, "the inspector has a scroll view")
        #expect(main.frame.minY <= 1, "the head, the chips and the tabs scroll with the rest: nothing above them is pinned (top at \(main.frame.minY))")
        #expect(main.frame.height >= height - 80, "only the comment box is pinned at the foot (scroll height \(main.frame.height) of \(height))")
        if height == 680 { #expect(main.content > main.frame.height, "at the shortest window the inspector's content is longer than the window: it scrolls") }
    }

    @Test(arguments: [680.0, 800, 1000])
    func thePagesRailScrollsOnItsOwnBelowTheBreakpointAndWithThePageAbove(_ height: Double) async throws {
        let (narrow, narrowRoot) = try await host(try await page("ATL-3", compact: false), width: 1200, height: height)
        let rail = scrolls(narrowRoot).filter { $0.frame.minX >= 1200 - BoardTaskPage.railWidth - 2 }
        #expect(rail.count == 1 && (rail.first?.frame.height ?? 0) >= height - 120, "the narrow page's rail is one scroll view, as tall as the page below its band")
        narrow.close()
        let (wide, wideRoot) = try await host(try await page("ATL-3", compact: false), width: 1800, height: height)
        let body = try #require(scrolls(wideRoot).max { $0.frame.width < $1.frame.width })
        #expect(body.frame.width >= 1800 - 2 && body.content > body.frame.height, "the wide page scrolls as one, its rail with it")
        wide.close()
    }
}
