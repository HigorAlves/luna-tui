import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// The models the installed CLI offers, for pickers with no session behind them.
@MainActor
struct AgentCatalogTests {
    @Test func withNothingReportedThePickersKeepTheBuiltInList() {
        let catalog = AgentCatalog()
        #expect(catalog.models(for: .claudeCode) == AgentKind.claudeCode.builtInModels)
        #expect(catalog.models(for: .codex).isEmpty)
    }

    @Test func aSessionsReportIsWhatThePickersOffer() {
        let catalog = AgentCatalog()
        let reported = [AgentModel(id: "default", label: "Default (recommended)", resolvedModel: "claude-opus-5-5", efforts: ["low", "max"]),
                        AgentModel(id: "sonnet", label: "Sonnet 5.5", efforts: ["low", "high"])]
        catalog.learn(reported, for: .claudeCode)
        #expect(catalog.models(for: .claudeCode) == reported)
        catalog.learn([], for: .claudeCode)
        #expect(catalog.models(for: .claudeCode) == reported, "an empty report teaches nothing")
    }

    @Test func theProbesAnswerIsRead() {
        let line = #"{"type":"control_response","response":{"subtype":"success","request_id":"luna-probe","response":{"models":[{"value":"opus","displayName":"Opus 5.5","resolvedModel":"claude-opus-5-5","supportedEffortLevels":["low","high"]}]}}}"#
        #expect(ClaudeCatalogProbe.models(fromLine: line) == [AgentModel(id: "opus", label: "Opus 5.5", resolvedModel: "claude-opus-5-5", efforts: ["low", "high"])])
        #expect(ClaudeCatalogProbe.models(fromLine: #"{"type":"system","subtype":"hook_started"}"#) == nil, "not the answer yet")
    }

    @Test func theProbeAsksForNothingButTheCatalog() {
        let args = ClaudeCatalogProbe.arguments
        #expect(args.contains("--no-session-persistence") && args.contains("--strict-mcp-config"))
        #expect(args.joined(separator: " ").contains(#"{"disableAllHooks":true}"#), "no hook runs for a probe")
    }
}

/// Efforts the chosen model takes, and the header's context line.
struct AgentChoicesTests {
    @Test func theEffortsAreTheModelsOwn() {
        let model = AgentModel(id: "haiku", label: "Haiku", efforts: ["low", "medium"])
        #expect(AgentComposer.efforts(.claudeCode, model: model).map(\.id) == ["default", "low", "medium"])
        #expect(AgentComposer.efforts(.claudeCode, model: nil).count == AgentComposer.efforts(.claudeCode).count, "unknown: every level")
        let silent = AgentModel(id: "x", label: "X")
        #expect(AgentComposer.efforts(.claudeCode, model: silent).count == AgentComposer.efforts(.claudeCode).count)
    }

    @Test func theContextLineSaysHowFull() {
        #expect(AgentsView.contextLine(used: 36_622, window: 1_000_000) == "4% of 1M context")
        #expect(AgentsView.contextLine(used: 150_000, window: 200_000) == "75% of 200K context")
        #expect(AgentsView.contextLine(used: 12_000, window: nil) == "12K tokens")
        #expect(AgentsView.contextLine(used: nil, window: 200_000) == nil)
    }
}
