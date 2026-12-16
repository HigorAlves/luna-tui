import Testing
@testable import Luna
import LunaCore
import LunaDesign

/// A project's colour is the same on every launch. It used to come from
/// `String.hashValue`, which Swift seeds afresh each run, after a list of one
/// person's project names.
@Suite
struct ProjectColorTests {

    @Test(arguments: [("luna", "#E879F9"), ("korus", "#38BDF8"), ("sbe hub", "#60A5FA"), ("gatherapi", "#2EC4A0")])
    func aNameAlwaysGetsItsColour(_ name: String, _ hex: String) {
        #expect(IslandConst.colorForProject(name) == hex)
    }

    @Test func caseAndSpacesDoNotChangeIt() {
        #expect(IslandConst.colorForProject("  Luna ") == IslandConst.colorForProject("luna"))
    }

    @Test func everyColourComesFromThePalette() {
        for name in ["a", "b", "my-app", "api", "web", "infra", "docs", "x"] {
            #expect(IslandConst.projectPalette.contains(IslandConst.colorForProject(name)))
        }
    }
}
