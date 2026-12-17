import Testing
@testable import Luna
import LunaCore
import LunaDesign

/// Settings → Vercel → Projects: an empty filter follows every project.
struct IntegrationFilterRowTests {
    private let all = ["api", "docs", "web"]

    @Test func untickingOneWhileAllAreFollowedListsTheOthers() {
        #expect(IntegrationFilterRow.filter([], setting: "docs", to: false, among: all) == ["api", "web"])
    }

    @Test func tickingTheLastOneBackIsAllAgain() {
        #expect(IntegrationFilterRow.filter(["api", "web"], setting: "docs", to: true, among: all) == [])
    }

    @Test func untickingFromAListKeepsTheRest() {
        #expect(IntegrationFilterRow.filter(["api", "web"], setting: "web", to: false, among: all) == ["api"])
    }
}
