import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// The button beside the traffic lights, and the room a band leaves for it.
@Suite struct SidebarToggleTests {
    private let lights = TrafficLightsMetrics(trailing: 68, centerY: 20)

    @Test func itSitsJustRightOfTheLightsLevelWithThem() {
        #expect(SidebarToggle.leading(lights: lights) == 76)
        #expect(SidebarToggle.top(lights: lights) == 7)
    }

    @Test func inFullScreenWithNoLightsItGoesNearTheEdge() {
        #expect(SidebarToggle.leading(lights: nil) == 16)
        #expect(SidebarToggle.top(lights: nil) == 1)
    }

    @Test func aBandMakesRoomOnlyWhileTheSidebarIsHidden() {
        #expect(SidebarToggle.bandInset(lights: lights, sidebarShown: true) == 0)
        // 76 + 28 wide + 12 clear, less the 16 a band already pads.
        #expect(SidebarToggle.bandInset(lights: lights, sidebarShown: false) == 100)
        #expect(SidebarToggle.bandInset(lights: nil, sidebarShown: false) == 40)
    }
}
