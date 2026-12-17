import Testing
import LunaDesign
import SwiftUI
@testable import Luna
import LunaCore

/// The Agents window and the board had no motion at all: a card jumped to
/// its new column, the hover actions blinked in, the mode switch cut, the
/// thread's new turn appeared where it would land. They move on the
/// island's tokens now, and every site reads Reduce Motion.
@MainActor
struct AgentsMotionTests {

    private static let directories = ["Packages/LunaDesign/Sources/LunaDesign/Window", "Packages/LunaDesign/Sources/LunaDesign/Content"]

    @Test func noWindowSiteNamesACurveOfItsOwn() throws {
        let curve = try Regex(#"\.(spring|interpolatingSpring|easeInOut|easeOut|easeIn|timingCurve|snappy|bouncy|smooth)\("#)
        var found: [String] = []
        for (path, source) in try sources() {
            for (index, line) in source.split(separator: "\n", omittingEmptySubsequences: false).enumerated() where line.contains(curve) {
                found.append("\(path):\(index + 1)")
            }
        }
        #expect(found.isEmpty, "name the gesture in Motion instead: \(found.joined(separator: ", "))")
    }

    @Test func everyWindowSiteThatMovesReadsReduceMotion() throws {
        var movers = 0
        let sources = try sources()
        // A mode's views are extensions of AgentsView (Features/*/Window/*Mode.swift): they
        // read the setting the shell declares, so they count when the shell reads it.
        let shellReads = sources.contains { $0.0.hasSuffix("/AgentsView.swift") && $0.1.contains("@Environment(\\.accessibilityReduceMotion)") }
        for (path, source) in sources where source.contains("Motion.") {
            let extendsShell = source.contains("extension AgentsView") && !source.contains(": View") && shellReads
            #expect(source.contains("@Environment(\\.accessibilityReduceMotion)") || extendsShell, "\(path) moves without reading the setting")
            movers += 1
        }
        #expect(movers >= 7, "the board, its cards and columns, the window, its thread, composer, chrome and inspector")
    }

    @Test func noSwiftUILoopIsLeftInTheWindow() throws {
        for (path, source) in try sources() {
            let code = source.split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            #expect(!code.contains { $0.contains("repeatForever") }, "\(path): loops go through LoopLayer")
            #expect(!code.contains { $0.contains("TimelineView(.animation") }, "\(path): nothing draws at display rate")
        }
    }

    /// A card moved by a drop, a key, an automation or a merged PR flies to
    /// its column: the columns animate their layout and each card keeps its
    /// geometry across them.
    @Test func aCardFliesToItsColumn() throws {
        let board = try source(LunaSources.path("BoardView.swift"))
        #expect(board.contains(".animation(Motion.select(reduceMotion), value: Self.layoutKey(groups))"))
        #expect(board.contains("@Namespace private var cards"))
        #expect(board.contains(".matchedGeometryEffect(id: t.id, in: cards)"))
        #expect(board.contains(".animation(Motion.pop(reduceMotion), value: selection.isEmpty)"))
        let card = try source(LunaSources.path("BoardCardView.swift"))
        #expect(card.contains(".animation(Motion.press(reduceMotion), value: revealing)"), "the hover reveal moves on the press token")
        #expect(card.contains(".animation(Motion.press(reduceMotion), value: focused)"))
        #expect(card.contains(".animation(Motion.fade(reduceMotion), value: turning)"), "the band gives way to the stroke")
        let column = try source(LunaSources.path("BoardColumnView.swift"))
        #expect(column.contains(".animation(Motion.fade(reduceMotion), value: dragLine)"))
        #expect(column.contains(".animation(Motion.pop(reduceMotion), value: quickAdd)"))
    }

    @Test func theWindowCrossFadesItsModesAndFollowsItsThread() throws {
        let window = try source(LunaSources.path("AgentsView.swift"))
        #expect(window.contains(".animation(Motion.fade(reduceMotion), value: mode)"))
        let thread = try source(LunaSources.path("AgentThreadView.swift"))
        // Followed only from its end, and without a curve per streamed piece.
        #expect(thread.contains(".onChange(of: session.messages.last?.text) { _, _ in if pinned { scroller.scrollTo(\"end\", anchor: .bottom) } }"))
        #expect(!thread.contains("withAnimation(Motion.follow(reduceMotion)) { scroller.scrollTo"), "no animation per piece")
        #expect(thread.contains(".animation(Motion.follow(reduceMotion), value: session.messages.count)"))
        #expect(thread.contains(".rotationEffect(.degrees(isOpen ? 90 : 0))"), "the chevron turns instead of swapping")
        let composer = try source(LunaSources.path("AgentComposer.swift"))
        #expect(composer.contains(".animation(Motion.pop(reduceMotion), value: paletteQuery == nil)"))
        let chrome = try source("Packages/LunaDesign/Sources/LunaDesign/Window/AgentsChrome.swift")
        #expect(chrome.contains(".matchedGeometryEffect(id: \"fill\", in: fill)"), "the segment's fill slides")
        #expect(chrome.contains(".animation(Motion.select(reduceMotion), value: selection)"))
        let inspector = try source(LunaSources.path("TicketPage.swift"))
        #expect(inspector.contains("InspectorTabLabel(") && inspector.contains(".animation(Motion.select(reduceMotion), value: on)"),
                "the ticket's tabs are the session inspector's, whose underline slides")
        let tabLabel = try source(LunaSources.path("InspectorStyle.swift"))
        #expect(tabLabel.contains(".matchedGeometryEffect(id: \"underline\", in: underline)"))
    }

    private func source(_ path: String) throws -> String {
        try String(contentsOfFile: path.hasPrefix("/") ? path : "\(repoRoot)/\(path)", encoding: .utf8)
    }

    private func sources() throws -> [(String, String)] {
        var out: [(String, String)] = try LunaSources.windowViews.map { ($0.path, try String(contentsOf: $0, encoding: .utf8)) }
        for directory in Self.directories {
            let files = try #require(FileManager.default.enumerator(atPath: "\(repoRoot)/\(directory)"))
            for case let file as String in files where file.hasSuffix(".swift") {
                out.append(("\(directory)/\(file)", try source("\(directory)/\(file)")))
            }
        }
        #expect(out.count > 15)
        return out
    }

    private var repoRoot: String {
        LunaSources.appRoot.path
    }
}
