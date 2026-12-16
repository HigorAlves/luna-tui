import Testing
@testable import LunaMachine

struct TaskPageLayoutTests {
    @Test func belowTheBreakpointItIsTodaysColumnAndRail() {
        for width in [900.0, 1100, 1400, 1499] {
            let z = TaskPageLayout.zones(width: width)
            #expect(!z.isWide && z.brief == 0 && z.rail == 320 && z.workspace == 0 && z.main == width - 321)
        }
    }

    @Test(arguments: [1500.0, 1800, 2000, 2400, 3000])
    func atOrAboveItIsTwoZonesAndNoneOverflows(_ width: Double) {
        let z = TaskPageLayout.zones(width: width)
        #expect(z.isWide && z.brief == 0 && z.rail == 300 && z.workspace > 0)
        #expect(z.total <= width && z.total <= TaskPageLayout.maxBody)
        #expect(2 * TaskPageLayout.gutter + z.rail + z.workspace + TaskPageLayout.gutter == z.total, "the zones and the gutters are the body, to the point")
    }

    @Test func theWorkspaceTakesAllTheLeftoverWidthUpToTheCapThenTheBodyIsCentred() {
        #expect(TaskPageLayout.zones(width: 1800).workspace == 1428)
        #expect(TaskPageLayout.zones(width: 1800).workspace < TaskPageLayout.zones(width: 2000).workspace)
        #expect(TaskPageLayout.zones(width: 2400).workspace == TaskPageLayout.zones(width: 3000).workspace)
        #expect(TaskPageLayout.zones(width: 3000).total == 2200)
    }

    @Test func aLiveResizeAcrossTheBreakpointOnlySwitchesTheLayout() {
        #expect(!TaskPageLayout.zones(width: 1499.5).isWide && TaskPageLayout.zones(width: 1500).isWide)
    }
}
