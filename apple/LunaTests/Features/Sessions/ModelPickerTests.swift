import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The model picker: PandaCode's names, its search across harnesses, its keys.
struct ModelPickerTests {
    @Test func namesAreBuiltFromWhatTheModelResolvesTo() {
        #expect(ModelNames.name(resolved: "claude-opus-5-5") == "Claude Opus 5.5")
        #expect(ModelNames.name(resolved: "claude-haiku-4-5-20251001") == "Claude Haiku 4.5")
        #expect(ModelNames.name(resolved: "claude-sonnet-5[1m]") == "Claude Sonnet 5 (1M context)")
        #expect(ModelNames.name(resolved: "gpt-6-luna") == "gpt-6-luna", "an unknown shape stays as it came")
        let def = AgentModel(id: "default", label: "Default (recommended)", resolvedModel: "claude-opus-5-5")
        #expect(ModelNames.label(def) == "Default · Claude Opus 5.5")
        #expect(ModelNames.label(AgentModel(id: "opus", label: "Opus 5.5", resolvedModel: "claude-opus-5-5")) == "Claude Opus 5.5")
        #expect(ModelNames.label(AgentModel(id: "gpt-6-luna", label: "GPT-6-Luna")) == "GPT-6-Luna")
        #expect(ModelNames.label(AgentModel(id: "default", label: "Default")) == "Default")
    }

    @Test func theChipSaysTheModelAndAChosenEffort() {
        let models = [AgentModel(id: "default", label: "Default", resolvedModel: "claude-opus-5-5")]
        #expect(ModelNames.chip(chosen: nil, effort: nil, kind: .claudeCode, models: models) == "Default · Claude Opus 5.5")
        #expect(ModelNames.chip(chosen: nil, effort: "xhigh", kind: .claudeCode, models: models) == "Default · Claude Opus 5.5 · Extra high")
        #expect(ModelNames.chip(chosen: "sonnet", effort: nil, kind: .claudeCode, models: []) == "sonnet")
    }

    private let rows: [AgentKind: [AgentModel]] = [
        .claudeCode: [AgentModel(id: "default", label: "Default", resolvedModel: "claude-opus-5-5"),
                      AgentModel(id: "sonnet", label: "Sonnet 5.5", resolvedModel: "claude-sonnet-5-5")],
        .codex: [AgentModel(id: "gpt-6-luna", label: "GPT-6-Luna")]]

    @Test func searchMatchesAHarnessOrItsModels() {
        #expect(ModelPicker.rows(rows, harness: .claudeCode, query: "").map(\.model.id) == ["default", "sonnet"])
        #expect(ModelPicker.rows(rows, harness: .claudeCode, query: "codex").map(\.model.id) == ["gpt-6-luna"],
                "a harness's name lists all its models, whichever column is open")
        #expect(ModelPicker.rows(rows, harness: .codex, query: "sonnet").map(\.model.id) == ["sonnet"])
        #expect(ModelPicker.rows(rows, harness: .claudeCode, query: "nothing").isEmpty)
    }

    @Test func keysMoveThroughTheRowsAndWrap() {
        #expect(ModelPicker.move(0, by: -1, count: 3) == 2)
        #expect(ModelPicker.move(2, by: 1, count: 3) == 0)
        #expect(ModelPicker.move(1, by: 1, count: 0) == 0)
    }

    @Test func theSearchSaysModelsAndTheHeaderOffersTheOtherHarness() {
        #expect(ModelPicker.prompt == "Search models")
        #expect(ModelPicker.other(.claudeCode) == .codex)
        #expect(ModelPicker.other(.codex) == .claudeCode)
        #expect(ModelPicker.newSessionLink(.claudeCode) == "New Codex session…")
        #expect(ModelPicker.newSessionLink(.codex) == "New Claude Code session…")
    }

    @Test func anotherHarnessWaitsForANewSession() {
        #expect(ModelPicker.canSwitchHarness(sessionStarted: false))
        #expect(!ModelPicker.canSwitchHarness(sessionStarted: true))
    }
}
