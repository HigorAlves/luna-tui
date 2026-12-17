import Testing
import Foundation
import CoreGraphics
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// After a snap, Fill the rest offers the space the window left, and which
/// windows could go there — named by app, never by title.
@Suite
struct FillPlanTests {

    private func g(_ col: Int, _ row: Int, _ cols: Int, _ rows: Int) -> GridFrame {
        GridFrame(col: col, row: row, cols: cols, rows: rows)
    }

    private func target(_ id: SnapCommand.ID) throws -> GridFrame {
        try #require(SnapCommand.defaults.first { $0.id == id }).target
    }

    // MARK: - The rest, for every size in the catalogue

    @Test func theHalvesLeaveTheOtherHalf() throws {
        #expect(FillPlan.gaps(after: try target(.left))   == [g(12, 0, 12, 12)])
        #expect(FillPlan.gaps(after: try target(.right))  == [g(0, 0, 12, 12)])
        #expect(FillPlan.gaps(after: try target(.top))    == [g(0, 6, 24, 6)])
        #expect(FillPlan.gaps(after: try target(.bottom)) == [g(0, 0, 24, 6)])
    }

    @Test func aQuarterLeavesTheOtherThreeInReadingOrder() throws {
        let tl = g(0, 0, 12, 6), tr = g(12, 0, 12, 6), bl = g(0, 6, 12, 6), br = g(12, 6, 12, 6)
        #expect(FillPlan.gaps(after: try target(.topLeft))     == [tr, bl, br])
        #expect(FillPlan.gaps(after: try target(.topRight))    == [tl, bl, br])
        #expect(FillPlan.gaps(after: try target(.bottomLeft))  == [tl, tr, br])
        #expect(FillPlan.gaps(after: try target(.bottomRight)) == [tl, tr, bl])
    }

    @Test func theThirdsLeaveTheColumnsBesideThem() throws {
        #expect(FillPlan.gaps(after: try target(.leftThird))   == [g(8, 0, 16, 12)])
        #expect(FillPlan.gaps(after: try target(.centerThird)) == [g(0, 0, 8, 12), g(16, 0, 8, 12)])
        #expect(FillPlan.gaps(after: try target(.rightThird))  == [g(0, 0, 16, 12)])
        #expect(FillPlan.gaps(after: try target(.leftTwoThirds))  == [g(16, 0, 8, 12)])
        #expect(FillPlan.gaps(after: try target(.rightTwoThirds)) == [g(0, 0, 8, 12)])
    }

    @Test func theSidebarsAndWideCenterLeaveTheirColumns() throws {
        #expect(FillPlan.gaps(after: try target(.leftSidebar))  == [g(5, 0, 19, 12)])
        #expect(FillPlan.gaps(after: try target(.rightSidebar)) == [g(0, 0, 19, 12)])
        #expect(FillPlan.gaps(after: try target(.wideCenter))   == [g(0, 0, 5, 12), g(19, 0, 5, 12)])
    }

    @Test func maximizeAndCenterLeaveNothingToFill() throws {
        #expect(FillPlan.gaps(after: try target(.maximize)).isEmpty)
        #expect(FillPlan.gaps(after: try target(.center)).isEmpty)
    }

    // MARK: - Custom frames

    @Test func aFullHeightFrameLeavesTheColumnsEitherSide() {
        #expect(FillPlan.gaps(after: g(6, 0, 10, 12)) == [g(0, 0, 6, 12), g(16, 0, 8, 12)])
    }

    @Test func aFullWidthFrameLeavesTheRowsAboveAndBelow() {
        #expect(FillPlan.gaps(after: g(0, 3, 24, 4)) == [g(0, 0, 24, 3), g(0, 7, 24, 5)])
    }

    @Test func anyOtherFrameLeavesNothing() {
        #expect(FillPlan.gaps(after: g(2, 2, 10, 5)).isEmpty)
        #expect(FillPlan.gaps(after: g(0, 0, 18, 6)).isEmpty, "not a quarter: the rest is not a rectangle")
    }

    // MARK: - Candidates

    private let screen = CGRect(x: 0, y: 25, width: 1512, height: 944)

    private func w(_ id: CGWindowID, pid: pid_t, _ app: String, at x: CGFloat = 200, layer: Int = 0,
                   regular: Bool = true) -> CandidateWindow {
        CandidateWindow(pid: pid, windowID: id, bundleId: "com.example.\(app.lowercased())", ownerName: app,
                        bounds: CGRect(x: x, y: 200, width: 400, height: 300), layer: layer, isRegularApp: regular)
    }

    @Test func candidatesAreTheOtherWindowsOnThatScreenFrontToBack() {
        let list = FillCandidates.list([w(1, pid: 10, "Xcode"), w(2, pid: 20, "Safari"), w(3, pid: 30, "Notes")],
                                       screen: screen, excluding: 1)
        #expect(list.map(\.window.windowID) == [2, 3])
        #expect(list.map(\.name) == ["Safari", "Notes"])
    }

    @Test func windowsOnAnotherScreenOrNotOrdinaryAreLeftOut() {
        let list = FillCandidates.list([
            w(2, pid: 20, "Safari", at: 1700),                     // centre on the next display
            w(3, pid: 30, "Dock", layer: 20),                      // not a normal window layer
            w(4, pid: 40, "Helper", regular: false),               // an agent app's panel
            w(5, pid: 50, "Notes"),
        ], screen: screen, excluding: 1)
        #expect(list.map(\.window.windowID) == [5])
    }

    @Test func aSecondWindowOfOneAppIsNumbered() {
        let list = FillCandidates.list([w(2, pid: 20, "Safari"), w(3, pid: 30, "Notes"), w(4, pid: 20, "Safari"),
                                        w(5, pid: 20, "Safari")],
                                       screen: screen, excluding: 1)
        #expect(list.map(\.name) == ["Safari", "Notes", "Safari 2", "Safari 3"])
    }

    @Test func atMostFourAreOffered() {
        let many = (2...9).map { w(CGWindowID($0), pid: pid_t($0), "App\($0)") }
        let list = FillCandidates.list(many, screen: screen, excluding: 1)
        #expect(list.map(\.window.windowID) == [2, 3, 4, 5])
    }

    /// The candidate is built from the window server's owner fields; there is
    /// nowhere for a title to come in.
    @Test func aCandidateHasNoTitle() {
        let labels = Mirror(reflecting: w(2, pid: 20, "Safari")).children.compactMap(\.label)
        #expect(!labels.contains { $0.lowercased().contains("title") })
        #expect(labels.contains("ownerName"))
    }
}
