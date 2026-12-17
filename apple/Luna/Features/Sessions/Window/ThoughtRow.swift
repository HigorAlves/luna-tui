import SwiftUI
import LunaDesign

/// The agent's thinking in the thread (Labs: Session tools), as the thread study draws it:
/// "Thought for 12s" and its first line dimmed; a click opens the whole text.
struct ThoughtRow: View {
    let thought: AgentMessage
    let seconds: Int?
    /// Open by the thread's level (Detailed), or by find stepping into it; nil leaves it to the click.
    var forcedOpen: Bool? = nil
    var find: String? = nil
    var findCurrent: Int? = nil
    @State private var open = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// How long it thought: from the message before it (the prompt, or the last tool) to the thought.
    nonisolated static func seconds(of thought: AgentMessage, in messages: [AgentMessage]) -> Int? {
        guard let i = messages.firstIndex(where: { $0.id == thought.id }), i > 0,
              let start = messages[i - 1].sentAt, let end = thought.sentAt else { return nil }
        return max(0, Int(end.timeIntervalSince(start)))
    }

    nonisolated static func title(seconds: Int?) -> String {
        guard let seconds, seconds > 0 else { return "Thought" }
        return "Thought for \(seconds)s"
    }

    nonisolated static func firstLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).lazy.map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""
    }

    private var isOpen: Bool { open }

    var body: some View {
        let type = AgentTypography.current
        VStack(alignment: .leading, spacing: 6) {
            Button { open = !isOpen } label: {
                HStack(spacing: 6) {
                    Image(systemName: "lightbulb").font(.system(size: 12)).foregroundStyle(SettingsTheme.accent)
                    Text(Self.title(seconds: seconds)).font(.system(size: type.body - 1, weight: .medium)).foregroundStyle(.secondary)
                    if !isOpen {
                        Text(FindHighlight.apply(AttributedString(Self.firstLine(thought.text)), query: find).text)
                            .font(.system(size: type.body - 1)).italic().foregroundStyle(.tertiary)
                            .lineLimit(1).truncationMode(.tail)
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help(isOpen ? "Hide the thinking" : "Show the thinking")
            if isOpen {
                Text(FindHighlight.apply(AttributedString(thought.text), query: find, current: findCurrent).text)
                    .font(.system(size: type.small)).italic().foregroundStyle(.secondary)
                    .lineSpacing(type.lineSpacing).textSelection(.enabled)
                    .padding(.leading, 18)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .animation(Motion.fade(reduceMotion), value: isOpen)
        // Find stepped into it: it opens and stays open.
        .onChange(of: findCurrent != nil, initial: true) { _, on in if on { open = true } }
        // Detailed opens it, Normal closes it again; your click still toggles it.
        .onChange(of: forcedOpen, initial: true) { old, new in if new != nil || old != nil { open = new ?? false } }
    }
}
