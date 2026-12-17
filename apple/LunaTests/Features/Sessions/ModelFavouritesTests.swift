import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// Starred models lead every model picker, in the order starred; the search reads names and what each is for.
struct ModelFavouritesTests {
    private let models = [AgentModel(id: "default", label: "Default"),
                          AgentModel(id: "opus", label: "Opus 5.5", description: "Most capable for hard work"),
                          AgentModel(id: "sonnet", label: "Sonnet 5.5", description: "Fast everyday coding"),
                          AgentModel(id: "sonnet[1m]", label: "Sonnet 5.5 (1M context)", description: "Long sessions")]

    @Test func starredLeadInTheirOrderTheRestAfter() {
        let starred = [ModelFavourites.key(.claudeCode, "sonnet"), ModelFavourites.key(.claudeCode, "opus")]
        let out = ModelFavourites.ordered(models, kind: .claudeCode, starred: starred)
        #expect(out.map(\.id) == ["sonnet", "opus", "default", "sonnet[1m]"])
    }

    @Test func aStarIsPerHarness() {
        let out = ModelFavourites.ordered(models, kind: .claudeCode, starred: [ModelFavourites.key(.codex, "sonnet")])
        #expect(out.map(\.id) == models.map(\.id), "a Codex star leaves Claude's list alone")
    }

    @Test func theSearchReadsNameAndDescription() {
        #expect(ModelFavourites.matches(models[2], query: "SON"))
        #expect(ModelFavourites.matches(models[3], query: "long"), "what it is for counts")
        #expect(!ModelFavourites.matches(models[1], query: "fast"))
        #expect(ModelFavourites.matches(models[1], query: "  "))
    }

    @Test func toggleAddsAtTheEndAndTakesOut() {
        let k = ModelFavourites.key(.claudeCode, "opus")
        #expect(ModelFavourites.toggled([], k) == [k])
        #expect(ModelFavourites.toggled([k], k).isEmpty)
        #expect(ModelFavourites.toggled(["a"], k) == ["a", k])
    }

    @Test func keptPerMacAndNotReadInTheTestHost() throws {
        let defaults = try #require(UserDefaults(suiteName: "ModelFavouritesTests-\(UUID())"))
        ModelFavourites.save(["claudeCode/opus"], in: defaults)
        #expect(ModelFavourites.starred(in: defaults) == ["claudeCode/opus"])
        #expect(defaults.stringArray(forKey: "agents.modelFavourites") == ["claudeCode/opus"])
        #expect(ModelFavourites.starred(in: nil).isEmpty, "the test host reads none")
        #expect(ModelFavourites.live == nil, "tests run in the test host")
    }

    @Test func thePickerLeadsWithFavouritesUnderTheirHeading() {
        let starred = [ModelFavourites.key(.claudeCode, "sonnet")]
        let rows = ModelPicker.rows([.claudeCode: models], harness: .claudeCode, query: "", starred: starred)
        #expect(rows.map(\.model.id) == ["sonnet", "default", "opus", "sonnet[1m]"])
        let list = ModelPicker.listRows(rows, kind: .claudeCode, sessionStarted: true, searching: false, starred: starred, stars: true)
        #expect(list.map(\.section) == ["Favourites", "All", "All", "All"])
        #expect(list.map(\.star) == [true, nil, false, false], "Default takes no star")
        let plain = ModelPicker.listRows(rows, kind: .claudeCode, sessionStarted: true, searching: false)
        #expect(plain.allSatisfy { $0.star == nil && $0.section == nil }, "no stars without favourites")
    }
}
