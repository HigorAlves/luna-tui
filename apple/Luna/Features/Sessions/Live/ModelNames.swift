import Foundation

/// A model's name as the picker and the chip say it, PandaCode's way
/// (`claude_model_name`): Claude's aliases by what they resolve to
/// ("Default · Claude Opus 5.5"), anything else by the CLI's own name.
enum ModelNames {
    /// `claude-opus-5-5` → "Claude Opus 5.5"; a date and `[1m]` handled; an
    /// unknown shape stays as it came.
    static func name(resolved: String) -> String {
        var id = resolved
        var suffix = ""
        if id.hasSuffix("[1m]") { id.removeLast(4); suffix = " (1M context)" }
        guard id.hasPrefix("claude-") else { return resolved }
        var parts = id.dropFirst("claude-".count).split(separator: "-").map(String.init)
        if let last = parts.last, last.count == 8, last.allSatisfy(\.isNumber) { parts.removeLast() }
        guard let family = parts.first, family.allSatisfy(\.isLetter), parts.count >= 2,
              parts.dropFirst().allSatisfy({ $0.allSatisfy(\.isNumber) }) else { return resolved }
        return "Claude \(family.capitalized) \(parts.dropFirst().joined(separator: "."))\(suffix)"
    }

    static func label(_ model: AgentModel) -> String {
        let resolved = model.resolvedModel.map(name(resolved:))
        if model.id == "default" { return resolved.map { "Default · \($0)" } ?? "Default" }
        return resolved ?? model.label
    }

    /// The chip: the chosen model (the default when none), then a chosen effort.
    static func chip(chosen: String?, effort: String?, kind: AgentKind, models: [AgentModel]) -> String {
        let id = chosen ?? "default"
        let model = models.first { $0.id == id }.map(label) ?? (chosen ?? "Default")
        guard let effort, effort != "default" else { return model }
        let word = AgentComposer.efforts(kind).first { $0.id == effort }?.label ?? effort.capitalized
        return "\(model) · \(word)"
    }
}
