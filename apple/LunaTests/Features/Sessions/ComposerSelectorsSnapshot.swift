import Testing
import LunaDesign
import SwiftUI
import AppKit
@testable import Luna
import LunaCore

/// Renders the composer's chips and the lists they open to PNGs for a person
/// to compare with docs/design/agents/agents-page.html#composer, light and dark.
/// Opt-in: `TEST_RUNNER_LUNA_SNAPSHOT_DIR=/some/dir xcodebuild test …`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"] != nil), .tags(.snapshot))
struct ComposerSelectorsSnapshot {
    private let models: [AgentKind: [AgentModel]] = [
        .claudeCode: [AgentModel(id: "default", label: "Default", resolvedModel: "claude-opus-5-5", efforts: ["low", "medium", "high", "xhigh", "max"],
                                 description: "Opus 5.5 · Best for everyday, complex tasks"),
                      AgentModel(id: "opus", label: "Opus 5.5", resolvedModel: "claude-opus-5-5", description: "For complex work and everyday tasks"),
                      AgentModel(id: "sonnet", label: "Sonnet 5.5", resolvedModel: "claude-sonnet-5-5", description: "Most efficient for simpler tasks"),
                      AgentModel(id: "haiku", label: "Haiku 5.5", resolvedModel: "claude-haiku-5-5", description: "Fastest for quick answers")],
        .codex: [AgentModel(id: "gpt-6-luna", label: "GPT-6-Luna")]]

    @Test func renderTheChipsAndTheirLists() throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"]!)
        let chips = HStack(spacing: 2) {
            ComposerChip(open: false, chevron: false, padding: 7, action: {}) { Image(systemName: "paperclip") }
            Rectangle().fill(.quaternary).frame(width: 1, height: 16).padding(.horizontal, 4)
            ComposerChip(open: true, action: {}) { HarnessLogo(kind: .claudeCode, size: 14); Text("Opus 5.5") }
            ComposerChip(open: false, action: {}) { Image(systemName: "cellularbars", variableValue: 0.6); Text("High") }
            ComposerChip(open: false, action: {}) { Image(systemName: "checkmark.shield").foregroundStyle(.secondary); Text("Standard") }
            ComposerChip(open: false, action: {}) { Image(systemName: "leaf"); Text("Saver") }
            ComposerChip(open: false, chevron: false, action: {}) { Text("Stop").foregroundStyle(.secondary); ListKeycap("esc") }
        }
        let views: [(String, AnyView)] = [
            ("chips", AnyView(chips)),
            ("model-session", AnyView(ModelPicker(models: models, sessionStarted: true, kind: .claudeCode, chosen: "opus",
                                                  effortLink: PopoverLink(label: "Effort", value: "High") {},
                                                  onNewSession: { _ in }) { _, _ in })),
            ("model-new", AnyView(ModelPicker(models: models, sessionStarted: false, kind: .claudeCode, chosen: "sonnet") { _, _ in })),
            ("effort", AnyView(PopoverList(title: "Effort", titleDetail: "Opus 5.5",
                                           rows: AgentComposer.effortRows(.claudeCode, levels: AgentComposer.efforts(.claudeCode)),
                                           chosen: "high", width: 330,
                                           footer: AnyView(Text(AgentComposer.effortNote(.claudeCode, model: "Opus 5.5")))) { _ in })),
            ("mode", AnyView(PopoverList(title: "Permissions", rows: AgentComposer.modeRows(.claudeCode), chosen: "default", width: 360,
                                         footer: AnyView(AgentComposer.modeCycleNote)) { _ in })),
            ("mode-codex", AnyView(PopoverList(title: "Permissions", rows: AgentComposer.modeRows(.codex), chosen: "read-only", width: 360) { _ in })),
        ]
        for (name, view) in views {
            for (look, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                NSAppearance.current = NSAppearance(named: appearance)
                let framed = view.padding(16).background(SettingsTheme.page)
                    .environment(\.colorScheme, look == "dark" ? .dark : .light)
                let renderer = ImageRenderer(content: framed.lunaEnvironment())
                renderer.scale = 2
                let image = try #require(renderer.nsImage)
                let tiff = try #require(image.tiffRepresentation)
                let png = try #require(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
                try png.write(to: dir.appendingPathComponent("composer-\(name)-\(look).png"))
            }
        }
    }
}
