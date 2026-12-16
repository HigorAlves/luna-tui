import Foundation
import Testing
@testable import Luna
import LunaCore
import LunaDesign

/// Jira's keys on the registry, while the machine has it.
struct JiraSurfaceTests {
    private func table(_ f: JiraSurface.Facts) -> KeyTable { KeyTable([JiraSurface.rows(f)]) }
    private func action(_ key: String, _ f: JiraSurface.Facts = .init()) -> JiraSurface.Action? {
        guard case .one(let stroke)? = KeySequence.parse(key)?.first, case .run(let row) = table(f).resolve(KeyInput(stroke)) else { return nil }
        return JiraSurface.action(of: row.id)
    }
    private func why(_ key: String, _ f: JiraSurface.Facts) -> String? {
        guard case .one(let stroke)? = KeySequence.parse(key)?.first, case .off(_, let why) = table(f).resolve(KeyInput(stroke)) else { return nil }
        return why
    }

    @Test func theSurfaceHolds() {
        #expect(KeyAudit.problems(JiraSurface.self, facts: JiraSurface.Facts.fixtures) == [])
    }

    @Test func thePlansKeys() {
        var f = JiraSurface.Facts()
        #expect(action("o", f) == .open && action("c", f) == .comment && action("n", f) == .newIssue && action("R", f) == .refresh)
        #expect(action("enter", f) == .importIssue && why("t", f) == "no ticket carries it")
        f.hasTicket = true
        #expect(action("enter", f) == .ticket && action("t", f) == .ticket)
        #expect(action("j", f) == .down && action("up", f) == .up && action("/", f) == .search)
    }

    /// The keys of before are not keys here, and esc stays the window's.
    @Test func whatIsNoKeyHere() {
        for key in ["i", "r", "esc"] { #expect(action(key) == nil, "\(key)") }
    }

    @Test func whatCantRunSaysWhy() {
        let offline = JiraSurface.Facts(offline: "The Luna machine can't be reached.")
        #expect(why("c", offline) == "The Luna machine can't be reached." && why("n", offline) == why("c", offline) && why("enter", offline) == why("c", offline))
        #expect(action("o", offline) == .open && action("R", offline) == .refresh, "reading and opening send nothing")
        #expect(why("c", JiraSurface.Facts(commentOff: "acme refused its token")) == "acme refused its token")
        #expect(why("o", JiraSurface.Facts(hasPick: false)) == "no issue selected" && why("n", JiraSurface.Facts(newOff: "none")) == "none")
    }
}
