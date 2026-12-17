import Foundation

/// What the polish card shows: the text, its fixes, which one has focus, and
/// what the model has said so far.
struct PolishSession: Equatable {
    enum Status: Equatable {
        /// The checker's fixes are in; the model is still reading.
        case checking
        case ready
        /// The model can't help: the checker's fixes stand, with this line.
        case modelUnavailable(String)
    }

    enum Mode: Equatable {
        case fixes
        case rewrite(Tone)
    }

    var source: SourcedText
    var fixes: [Fix] = []
    var focus = 0
    var tone: [String] = []
    var engine: AssistantEngine?
    var status: Status = .checking
    /// The fixes are in; their reasons are on their way.
    var explaining = false
    var mode: Mode = .fixes
    /// Rewrite's versions, oldest first, at most three.
    var rewrites: [String] = []
    var rewriteIndex = 0
    /// Why the last rewrite was not kept, or failed.
    var rewriteNote: String?
    /// The tone Rewrite opens on for this app.
    var defaultTone: Tone = .clearer

    var fixedText: String { FixApplier.apply(fixes, to: source.text) }

    /// What Replace and Copy use: the chosen rewrite, else the text with its fixes.
    var resultText: String {
        if case .rewrite = mode, rewrites.indices.contains(rewriteIndex) { return rewrites[rewriteIndex] }
        return fixedText
    }

    var onCount: Int { fixes.filter(\.isOn).count }

    mutating func move(_ delta: Int) {
        guard !fixes.isEmpty else { return }
        focus = min(max(focus + delta, 0), fixes.count - 1)
    }

    mutating func toggleFocused() {
        guard fixes.indices.contains(focus) else { return }
        fixes[focus].isOn.toggle()
    }

    mutating func toggle(_ id: Fix.ID) {
        guard let index = fixes.firstIndex(where: { $0.id == id }) else { return }
        focus = index
        fixes[index].isOn.toggle()
    }
}
