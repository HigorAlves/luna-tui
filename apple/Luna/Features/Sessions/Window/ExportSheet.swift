import SwiftUI
import LunaDesign
import AppKit
import UniformTypeIdentifiers

/// Save as Markdown (Labs: Session tools), as GxWorktree draws it: which
/// turns (All, the last five, from a message), tool calls one line each,
/// thinking, the diffs of files changed; the name from the title. Save… opens
/// the save panel: the file goes where it says, never anywhere else.
struct ExportSheet: View {
    let session: AgentSession
    /// The message "From here" starts at, when the sheet was asked from one.
    var from: UUID? = nil
    var onDone: () -> Void
    @State private var options = TranscriptMarkdown.Options()
    @State private var pick: Pick = .all
    @State private var name = ""

    enum Pick: Hashable { case all, last, from }

    nonisolated static let lastTurns = 5

    var body: some View {
        let count = TranscriptMarkdown.turnCount(session.messages)
        VStack(alignment: .leading, spacing: 14) {
            Text("Save as Markdown").font(.system(size: 15, weight: .semibold))
            HStack(spacing: 10) {
                Text("Turns").font(.system(size: 12)).foregroundStyle(.secondary)
                ThemedSegments(segments: [ThemedSegment(id: Pick.all, label: "All \(count)"),
                                          ThemedSegment(id: Pick.last, label: "Last \(Self.lastTurns)")]
                                         + (from != nil ? [ThemedSegment(id: Pick.from, label: "From here")] : []),
                               selection: $pick)
                    .fixedSize()
            }
            VStack(alignment: .leading, spacing: 8) {
                Toggle("Tool calls, one line each", isOn: $options.tools)
                Toggle("Thinking", isOn: $options.thinking)
                Toggle("Diffs of files changed", isOn: $options.diffs).disabled(!options.tools)
            }
            .toggleStyle(GreenCheckboxStyle()).font(.system(size: 12.5))
            HStack(spacing: 8) {
                TextField("File name", text: $name).textFieldStyle(.roundedBorder).font(.system(size: 12, design: .monospaced))
                Button("Save…") { save() }.buttonStyle(InspectorButtonStyle(tone: .primary))
                    .keyboardShortcut(.defaultAction)
            }
            Text("The file goes where you pick in the save panel, never into the project unless you choose it.")
                .font(.system(size: 11)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", action: onDone).buttonStyle(InspectorButtonStyle(tone: .grey)).keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 440)
        .onAppear {
            name = TranscriptMarkdown.filename(session.title)
            if from != nil { pick = .from }
        }
    }

    private var chosen: TranscriptMarkdown.Options {
        var o = options
        o.turns = switch pick {
        case .all: .all
        case .last: .last(Self.lastTurns)
        case .from: from.map { .from($0) } ?? .all
        }
        if !o.tools { o.diffs = false }
        return o
    }

    private func save() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.nameFieldStringValue = name.isEmpty ? TranscriptMarkdown.filename(session.title) : name
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? Data(TranscriptMarkdown.markdown(session, options: chosen).utf8).write(to: url, options: .atomic)
        onDone()
    }
}
