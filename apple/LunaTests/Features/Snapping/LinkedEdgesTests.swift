import Testing
import Foundation
import CoreGraphics
@testable import Luna
import LunaCore
import LunaDesign

/// Two windows sharing an edge move it together: drag the border of one and
/// the other gives way. Moving a window any other way breaks the link.
@Suite
struct LinkedEdgesTests {

    private let left = CGRect(x: 0, y: 25, width: 756, height: 944)
    private let right = CGRect(x: 756, y: 25, width: 756, height: 944)
    private let top = CGRect(x: 0, y: 25, width: 1512, height: 472)
    private let bottom = CGRect(x: 0, y: 497, width: 1512, height: 472)

    // MARK: - Finding a shared edge

    @Test func sideBySideWindowsShareAVerticalEdge() {
        #expect(LinkedEdges.link(left, right) == .init(edge: .vertical, aFirst: true))
        #expect(LinkedEdges.link(right, left) == .init(edge: .vertical, aFirst: false))
    }

    @Test func stackedWindowsShareAHorizontalEdge() {
        #expect(LinkedEdges.link(top, bottom) == .init(edge: .horizontal, aFirst: true))
        #expect(LinkedEdges.link(bottom, top) == .init(edge: .horizontal, aFirst: false))
    }

    @Test func edgesWithinTwoPointsAreShared() {
        #expect(LinkedEdges.link(left, right.offsetBy(dx: 2, dy: 0)) != nil)
        #expect(LinkedEdges.link(left, right.offsetBy(dx: 3, dy: 0)) == nil, "a 3 pt gap is two edges")
    }

    @Test func theyMustOverlapByHalfTheShorterSide() {
        // 944 tall: half is 472.
        #expect(LinkedEdges.link(left, right.offsetBy(dx: 0, dy: 472)) != nil)
        #expect(LinkedEdges.link(left, right.offsetBy(dx: 0, dy: 473)) == nil)
    }

    @Test func windowsApartShareNothing() {
        #expect(LinkedEdges.link(left, CGRect(x: 900, y: 25, width: 400, height: 944)) == nil)
        #expect(LinkedEdges.link(left, left) == nil)
    }

    // MARK: - Following

    @Test func draggingTheSharedEdgeMovesThePartners() {
        #expect(LinkedEdges.follow(moved: left, to: CGRect(x: 0, y: 25, width: 900, height: 944), partner: right)
                == .move(CGRect(x: 900, y: 25, width: 612, height: 944)))
        #expect(LinkedEdges.follow(moved: right, to: CGRect(x: 600, y: 25, width: 912, height: 944), partner: left)
                == .move(CGRect(x: 0, y: 25, width: 600, height: 944)))
        #expect(LinkedEdges.follow(moved: top, to: CGRect(x: 0, y: 25, width: 1512, height: 600), partner: bottom)
                == .move(CGRect(x: 0, y: 625, width: 1512, height: 344)))
    }

    @Test func thePartnerKeepsAQuarterOfThePair() {
        // The pair is 1512 wide: a quarter is 378.
        #expect(LinkedEdges.follow(moved: left, to: CGRect(x: 0, y: 25, width: 1300, height: 944), partner: right)
                == .move(CGRect(x: 1134, y: 25, width: 378, height: 944)))
        #expect(LinkedEdges.follow(moved: right, to: CGRect(x: 100, y: 25, width: 1412, height: 944), partner: left)
                == .move(CGRect(x: 0, y: 25, width: 378, height: 944)))
    }

    @Test func draggingAWindowAwayUnlinksIt() {
        #expect(LinkedEdges.follow(moved: left, to: left.offsetBy(dx: 40, dy: 30), partner: right) == .unlink)
    }

    @Test func resizingFromTheOtherEdgeUnlinksIt() {
        #expect(LinkedEdges.follow(moved: left, to: CGRect(x: 100, y: 25, width: 656, height: 944), partner: right) == .unlink)
    }

    @Test func aChangeAlongTheEdgeLeavesTheLinkAlone() {
        #expect(LinkedEdges.follow(moved: left, to: CGRect(x: 0, y: 25, width: 756, height: 800), partner: right) == .none)
        #expect(LinkedEdges.follow(moved: left, to: left, partner: right) == .none)
    }

    // MARK: - With a gap between windows

    /// Snapping's gap at 8: two halves sit 8 apart, and that is their edge.
    private let gap: CGFloat = 8
    private var gappedLeft: CGRect { CGRect(x: 4, y: 29, width: 748, height: 936) }
    private var gappedRight: CGRect { CGRect(x: 760, y: 29, width: 748, height: 936) }
    private var gappedTop: CGRect { CGRect(x: 4, y: 29, width: 1504, height: 464) }
    private var gappedBottom: CGRect { CGRect(x: 4, y: 501, width: 1504, height: 464) }

    @Test func withAGapEdgesThatGapApartAreShared() {
        #expect(LinkedEdges.link(gappedLeft, gappedRight, gap: gap) == .init(edge: .vertical, aFirst: true))
        #expect(LinkedEdges.link(gappedRight, gappedLeft, gap: gap) == .init(edge: .vertical, aFirst: false))
        #expect(LinkedEdges.link(gappedTop, gappedBottom, gap: gap) == .init(edge: .horizontal, aFirst: true))
        #expect(LinkedEdges.link(gappedLeft, gappedRight.offsetBy(dx: 2, dy: 0), gap: gap) != nil, "apps round")
        #expect(LinkedEdges.link(gappedLeft, gappedRight.offsetBy(dx: 3, dy: 0), gap: gap) == nil)
        #expect(LinkedEdges.link(gappedLeft, gappedRight, gap: 0) == nil, "8 apart with no gap is two edges")
        #expect(LinkedEdges.link(left, right, gap: gap) == nil, "touching, with a gap set, is not how snapping left them")
    }

    @Test func withAGapThePartnerStaysOneGapAway() {
        #expect(LinkedEdges.follow(moved: gappedLeft, to: CGRect(x: 4, y: 29, width: 896, height: 936),
                                   partner: gappedRight, gap: gap)
                == .move(CGRect(x: 908, y: 29, width: 600, height: 936)))
        #expect(LinkedEdges.follow(moved: gappedRight, to: CGRect(x: 600, y: 29, width: 908, height: 936),
                                   partner: gappedLeft, gap: gap)
                == .move(CGRect(x: 4, y: 29, width: 588, height: 936)))
        #expect(LinkedEdges.follow(moved: gappedTop, to: CGRect(x: 4, y: 29, width: 1504, height: 600),
                                   partner: gappedBottom, gap: gap)
                == .move(CGRect(x: 4, y: 637, width: 1504, height: 328)))
    }

    @Test func windowsThatNoLongerShareAnEdgeUnlink() {
        #expect(LinkedEdges.follow(moved: left, to: CGRect(x: 0, y: 25, width: 900, height: 944),
                                   partner: CGRect(x: 1000, y: 25, width: 512, height: 944)) == .unlink)
    }
}
