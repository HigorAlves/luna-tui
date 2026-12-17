import Testing
@testable import LunaMachine

struct TaskPageLayoutTests {
    /// Below the breakpoint, a live resize included, the layout is today's column and rail.
    @Test func belowTheBreakpointItIsTodaysColumnAndRail() {
        for width in [900.0, 1100, 1400, 1499, 1499.5] {
            let z = TaskPageLayout.zones(width: width)
            #expect(!z.isWide && z.brief == 0 && z.workspace == 0, "\(width)")
            #expect(z.rail == TaskPageLayout.narrowRail && z.main == width - TaskPageLayout.narrowRail - 1, "\(width)")
        }
        #expect(TaskPageLayout.zones(width: 1500).isWide)
    }

    @Test(arguments: [1500.0, 1800, 2000, 2400, 3000])
    func atOrAboveItIsTwoZonesAndNoneOverflows(_ width: Double) {
        let z = TaskPageLayout.zones(width: width)
        #expect(z.isWide && z.brief == 0 && z.rail == TaskPageLayout.wideRail && z.workspace > 0)
        #expect(z.total <= width && z.total <= TaskPageLayout.maxBody)
        #expect(2 * TaskPageLayout.gutter + z.rail + z.workspace + TaskPageLayout.gutter == z.total, "the zones and the gutters are the body, to the point")
    }

    @Test func theWorkspaceTakesAllTheLeftoverWidthUpToTheCapThenTheBodyIsCentred() {
        #expect(TaskPageLayout.zones(width: 1800).total == 1800, "below the cap the body takes the whole width")
        #expect(TaskPageLayout.zones(width: 1800).workspace < TaskPageLayout.zones(width: 2000).workspace)
        #expect(TaskPageLayout.zones(width: 2400).workspace == TaskPageLayout.zones(width: 3000).workspace)
        #expect(TaskPageLayout.zones(width: 3000).total == TaskPageLayout.maxBody)
    }
}
