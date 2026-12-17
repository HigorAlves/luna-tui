import Testing
import Foundation
import SwiftUI
@testable import Luna
import LunaCore
import LunaDesign

/// The composer's selectors as one family (docs/design/agents/agents-page.html#composer):
/// one list for model, effort and mode, its keys, and what each chip says.
struct ComposerSelectorsTests {
    private let rows = [PopoverListRow(id: "a", title: "A"), PopoverListRow(id: "b", title: "B", disabled: true),
                        PopoverListRow(id: "c", title: "C")]

    @Test func theHighlightStartsOnThePickAndSkipsWhatCannotBePicked() {
        #expect(PopoverList<EmptyView>.start(rows, chosen: "c") == 2)
        #expect(PopoverList<EmptyView>.start(rows, chosen: "b") == 0, "a disabled pick is not where the keys start")
        #expect(PopoverList<EmptyView>.start(rows, chosen: nil) == 0)
        #expect(PopoverList<EmptyView>.move(0, by: 1, in: rows) == 2)
        #expect(PopoverList<EmptyView>.move(0, by: -1, in: rows) == 2, "round the top")
        #expect(PopoverList<EmptyView>.move(2, by: 1, in: rows) == 0, "round the bottom")
        #expect(PopoverList<EmptyView>.move(0, by: 1, in: [PopoverListRow(id: "x", title: "X", disabled: true)]) == 0)
    }

    /// Full access is last, set apart in the approval colour, for both CLIs;
    /// Apple's runner has no shell, so it has none.
    @Test func fullAccessGoesLastAndApart() {
        #expect(!AgentComposer.modeRows(.apple).contains { AgentComposer.isFullAccess($0.id) || $0.caution })
        for kind in AgentKind.clis {
            let modes = AgentComposer.modeRows(kind)
            #expect(modes.last.map { AgentComposer.isFullAccess($0.id) } == true, "\(kind)")
            #expect(modes.filter(\.caution).count == 1)
            #expect(modes.allSatisfy { $0.detail?.isEmpty == false }, "every mode says what it allows")
        }
        #expect(AgentComposer.modeRows(.claudeCode).map(\.title) == ["Standard", "Accept edits", "Auto", "Plan mode", "Full access"])
        #expect(AgentComposer.modeRows(.claudeCode).map(\.detail) == [
            "Asks you when approval is needed", "Edits files on its own; other actions may ask",
            "Decides on its own, asks only when unsure", "Explores and plans before changing anything",
            "Runs tools without asking, outside this project too"])
        #expect(AgentComposer.modeSymbol("auto") == "sparkle")
    }

    /// ⇧⇥ steps through the first four, as Claude Code's terminal does, and never into Full access.
    @Test func shiftTabCyclesTheFirstFourModes() {
        #expect(AgentComposer.nextMode(.claudeCode, after: "default") == "acceptEdits")
        #expect(AgentComposer.nextMode(.claudeCode, after: "plan") == "default", "round the end, past Full access")
        #expect(AgentComposer.nextMode(.claudeCode, after: "bypassPermissions") == "default")
        #expect(AgentComposer.cyclesModes(.claudeCode))
        #expect(!AgentComposer.cyclesModes(.codex))
    }

    /// The effort list: bars rising with the level, Default empty, and a foot naming whose levels they are.
    @Test func theEffortListDrawsItsBarsAndSaysWhoseLevels() {
        let rows = AgentComposer.effortRows(.claudeCode, levels: AgentComposer.efforts(.claudeCode))
        #expect(rows.first?.title == "Default")
        #expect(rows.first?.bars == 0)
        #expect(rows.last?.bars == 1)
        #expect(rows.compactMap(\.bars) == rows.compactMap(\.bars).sorted())
        #expect(AgentComposer.effortNote(.claudeCode, model: "Opus 5.5") == "Only the levels Opus 5.5 takes. Codex lists Low, Medium and High.")
        #expect(AgentComposer.effortNote(.codex, model: "GPT-6-Luna") == "Only the levels GPT-6-Luna takes.")
        #expect(AgentComposer.effortLinkValue(.claudeCode, effort: nil) == "Default")
        #expect(AgentComposer.effortLinkValue(.claudeCode, effort: "high") == "High")
    }

    @Test func anOpenChipPointsUp() {
        #expect(ComposerChip<EmptyView>.chevron(open: true) == "chevron.up")
        #expect(ComposerChip<EmptyView>.chevron(open: false) == "chevron.down")
    }

    @Test func theEffortChipSaysTheLevelAndFillsItsBars() {
        #expect(AgentComposer.effortWord(.claudeCode, effort: nil) == "Effort")
        #expect(AgentComposer.effortWord(.claudeCode, effort: "xhigh") == "Extra high")
        #expect(AgentComposer.effortFill(.claudeCode, effort: nil) == 0)
        #expect(AgentComposer.effortFill(.claudeCode, effort: "max") == 1)
        #expect(AgentComposer.effortFill(.codex, effort: "medium") == 2.0 / 3.0)
    }

    /// The model list: ⌘0 on the default, the CLI's description under each
    /// name, and another harness's models greyed once the session started.
    @Test func theModelListKeysDescribesAndLocksTheHarness() {
        let models: [AgentKind: [AgentModel]] = [
            .claudeCode: [AgentModel(id: "default", label: "Default", resolvedModel: "claude-opus-5-5", description: "Opus 5.5 · Best for everyday, complex tasks"),
                          AgentModel(id: "sonnet", label: "Sonnet 5.5", resolvedModel: "claude-sonnet-5-5", description: "Most efficient for simpler tasks")],
            .codex: [AgentModel(id: "gpt-6-luna", label: "GPT-6-Luna")]]
        let own = ModelPicker.listRows(ModelPicker.rows(models, harness: .claudeCode, query: ""), kind: .claudeCode,
                                       sessionStarted: true, searching: false)
        #expect(own.map(\.key) == [0, 1])
        #expect(own.map(\.detail) == ["Opus 5.5 · Best for everyday, complex tasks", "Most efficient for simpler tasks"])
        let found = ModelPicker.listRows(ModelPicker.rows(models, harness: .claudeCode, query: "gpt"), kind: .claudeCode,
                                         sessionStarted: true, searching: true)
        #expect(found.map(\.disabled) == [true], "the harness is fixed once the session has started")
        #expect(found.first?.detail == "Codex", "a search across harnesses names whose model it is")
        #expect(found.first?.key == nil)
        let before = ModelPicker.listRows(ModelPicker.rows(models, harness: .claudeCode, query: "gpt"), kind: .claudeCode,
                                          sessionStarted: false, searching: true)
        #expect(before.map(\.disabled) == [false])
    }
}
