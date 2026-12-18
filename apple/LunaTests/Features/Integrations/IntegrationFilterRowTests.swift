import Testing
@testable import Luna
import LunaCore
import LunaDesign

/// Settings → Vercel → Projects: an empty filter follows every project.
struct IntegrationFilterRowTests {
    private let all = ["api", "docs", "web"]

    @Test func tickingAProjectChangesTheFilter() {
        let rows: [(String, current: Set<String>, name: String, on: Bool, expected: Set<String>)] = [
            ("unticking one while all are followed lists the others", [], "docs", false, ["api", "web"]),
            ("ticking the last one back is all again", ["api", "web"], "docs", true, []),
            ("unticking from a list keeps the rest", ["api", "web"], "web", false, ["api"]),
        ]
        for row in rows {
            #expect(IntegrationFilterRow.filter(row.current, setting: row.name, to: row.on, among: all) == row.expected, Comment(rawValue: row.0))
        }
    }
}
