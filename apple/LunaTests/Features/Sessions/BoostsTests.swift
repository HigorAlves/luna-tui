import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// Boosts (Labs: Session tools, GxLivePage pin 49): one click adds an ask to
/// the next message only; four built in and yours, per Mac; Second opinion
/// forks to the other CLI instead of adding a line.
@MainActor
struct BoostsTests {
    @Test func fourAreBuiltIn() {
        #expect(Boosts.builtIns.map(\.title) == ["Show me options", "Draw it as a diagram", "Second opinion from Codex", "Make a checklist"])
        #expect(Boosts.builtIns.filter(\.secondOpinion).map(\.id) == ["second"])
    }

    @Test func aPickAddsItsLineToTheNextMessageOnly() throws {
        let options = try #require(Boosts.builtIns.first)
        let out = Boosts.apply(options, to: "Which chart for the Usage pane?")
        #expect(out.hasPrefix("Which chart for the Usage pane?\n\n"))
        #expect(out.hasSuffix(options.line))
        #expect(Boosts.apply(nil, to: "plain") == "plain")
        let second = Boosts.builtIns[2]
        #expect(Boosts.apply(second, to: "x") == "x", "Second opinion adds no line: it forks")
    }

    @Test func secondOpinionIsTheOtherCLIs() {
        #expect(Boosts.secondOpinionEngine(for: .claudeCode) == .codex)
        #expect(Boosts.secondOpinionEngine(for: .codex) == .claudeCode)
        #expect(Boosts.secondOpinionEngine(for: .apple) == nil)
        #expect(Boosts.title(Boosts.builtIns[2], kind: .codex) == "Second opinion from Claude Code")
        #expect(Boosts.offered(user: [], kind: .apple).allSatisfy { !$0.secondOpinion })
    }

    @Test func yoursAreMadeFromAPromptAndKeptPerMac() throws {
        let defaults = try #require(UserDefaults(suiteName: "BoostsTests-\(UUID().uuidString)"))
        let store = BoostStore(defaults: defaults)
        let mine = Boosts.make(from: "  Answer in one short paragraph.  ")
        #expect(mine?.line == "Answer in one short paragraph.")
        #expect(mine?.title == "Answer in one short paragraph.")
        #expect(Boosts.make(from: "   ") == nil)
        store.save(try #require(mine))
        #expect(BoostStore(defaults: defaults).mine.map(\.line) == ["Answer in one short paragraph."])
        #expect(Boosts.offered(user: store.mine, kind: .claudeCode).count == 5)
        store.remove(store.mine[0].id)
        #expect(BoostStore(defaults: defaults).mine.isEmpty)
    }
}
