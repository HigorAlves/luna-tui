import SwiftUI
import LunaDesign

/// What a turn's prompt offers (docs/notch/SESSION-ROADMAP.md §3): fork from here
/// onto any engine, edit and resend, rewind to here. The window's: picking a
/// session and filling the composer.
struct TurnActions {
    let select: (UUID) -> Void
    let draft: (String) -> Void
    /// Words picked in a reply, into the composer as a quote (`QuoteDraft`); Reply names its prompt.
    var quote: (_ words: String, _ reply: Int?) -> Void = { _, _ in }
}

/// The prompt's menu, on its hover button and its right-click: the same items.
struct TurnMenu: View {
    @Environment(AgentSessionStore.self) private var sessionStore
    @Environment(SnippetStore.self) private var snippetStore
    let session: AgentSession
    let prompt: AgentMessage
    let actions: TurnActions
    @Binding var editing: Bool
    @Binding var rewinding: Bool
    /// Save as snippet…: the snippet sheet, opened with the prompt's words.
    @State private var snippet: PromptSnippet?

    var body: some View {
        Menu {
            Button { Pasteboard.copy(prompt.text) } label: { Label("Copy", systemImage: "doc.on.doc") }
            if let n = MessageNumbers.numbers(session.messages)[prompt.id] {
                // `#M3` in the composer points back at this prompt.
                Button { Pasteboard.copy(MessageNumbers.label(n)) } label: { Label("Copy reference", systemImage: "number") }
            }
            Button { snippet = PromptSnippet(name: "", text: prompt.text) } label: { Label("Save as snippet…", systemImage: "bookmark") }
            Divider()
            Menu("Fork from here") {
                ForEach(AgentKind.allCases) { kind in
                    Button(kind == session.kind ? "\(kind.displayName) (this engine)" : kind.displayName) {
                        if let id = sessionStore.fork(session.id, through: prompt.id, on: kind) { actions.select(id) }
                    }
                }
            }
            Button("Edit and resend…") { editing = true }
                .disabled(session.isBusy)
            Button("Rewind to here…") { rewinding = true }
                .disabled(session.isBusy)
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                .frame(width: 22, height: 22).contentShape(.rect)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .help("Copy, keep as a snippet, fork, edit or rewind from this turn")
        .sheet(item: $snippet) { s in
            SnippetSheet(snippet: s, onSave: { snippetStore.save($0); snippet = nil }, onCancel: { snippet = nil })
        }
    }
}

/// A prompt edited in place: ↩ or Resend runs it from there, the earlier answer kept as a branch.
struct PromptEditor: View {
    @Environment(AgentSessionStore.self) private var sessionStore
    let session: AgentSession
    let prompt: AgentMessage
    let actions: TurnActions
    @Binding var editing: Bool
    @State private var text = ""
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            TextField("Prompt", text: $text, axis: .vertical)
                .textFieldStyle(.plain).font(.system(size: AgentTypography.current.body)).lineLimit(1...10)
                .padding(.vertical, 10).padding(.horizontal, 13)
                .background(SettingsTheme.card, in: .rect(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(SettingsTheme.accent, lineWidth: 1.5))
                .frame(maxWidth: 460)
            HStack(spacing: 8) {
                if let failure { Text(failure).font(.system(size: 11)).foregroundStyle(InspectorInk.removed) }
                Text("The earlier answer stays as a branch; the files stay as they are.").font(.system(size: 11)).foregroundStyle(.secondary)
                Button("Cancel") { editing = false }.controlSize(.small)
                Button("Resend", action: resend).buttonStyle(.borderedProminent).controlSize(.small)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .onAppear { text = prompt.text }
    }

    private func resend() {
        let (id, p, words) = (session.id, prompt.id, text)
        Task {
            do { try await sessionStore.editAndResend(id, prompt: p, text: words); editing = false }
            catch { failure = error.localizedDescription }
        }
    }
}

/// Rewind to here: what goes back, read first (`SessionCheckpoints.preview`),
/// the files only when ticked, then the user's confirm.
struct RewindSheet: View {
    @Environment(AgentSessionStore.self) private var sessionStore
    let session: AgentSession
    let prompt: AgentMessage
    let actions: TurnActions
    @Binding var shown: Bool
    @State private var changes: [SessionCheckpoints.Change]?
    @State private var files = true
    @State private var working = false
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Rewind to before this prompt?").font(.system(size: 15, weight: .semibold))
            Text("“\(prompt.text)”").font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(3)
            Text("The conversation from here on is dropped, and the prompt comes back to the composer.")
                .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
            if prompt.checkpoint == nil {
                Label("Luna has no checkpoint of the files for this turn (not a git repository, or before checkpoints): only the conversation goes back.",
                      systemImage: "info.circle").font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Toggle("Put the files back too", isOn: $files).toggleStyle(.checkbox)
                if files {
                    if let changes {
                        Text(SessionCheckpoints.summary(changes)).font(.system(size: 12, weight: .semibold))
                        ScrollView {
                            VStack(alignment: .leading, spacing: 3) {
                                ForEach(Array(changes.enumerated()), id: \.offset) { _, c in
                                    HStack(spacing: 8) {
                                        Text(c.action == .delete ? "Delete" : c.action == .restore ? "Restore" : "Revert")
                                            .font(.system(size: 10.5, weight: .semibold))
                                            .foregroundStyle(c.action == .delete ? InspectorInk.removed : InspectorInk.approval)
                                            .frame(width: 52, alignment: .leading)
                                        Text(c.path).font(.system(size: 11.5, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                                        Spacer(minLength: 6)
                                        Text("+\(c.added)").font(.system(size: 11, design: .monospaced)).foregroundStyle(InspectorInk.added)
                                        Text("−\(c.removed)").font(.system(size: 11, design: .monospaced)).foregroundStyle(InspectorInk.removed)
                                    }
                                }
                            }
                        }
                        .frame(maxHeight: 180)
                    } else {
                        Text("Reading what goes back…").font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                }
            }
            if let failure { Text(failure).font(.system(size: 11.5)).foregroundStyle(InspectorInk.removed) }
            HStack {
                Spacer()
                Button("Cancel") { shown = false }.keyboardShortcut(.cancelAction)
                Button(working ? "Rewinding…" : "Rewind", role: .destructive, action: rewind)
                    .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                    .disabled(working || (files && prompt.checkpoint != nil && changes == nil))
            }
        }
        .padding(20)
        .frame(width: 520)
        .task {
            guard let tree = prompt.checkpoint else { return }
            changes = await SessionCheckpoints.preview(tree, folder: session.cwd) ?? []
        }
    }

    private func rewind() {
        working = true
        let (id, p, putBack) = (session.id, prompt.id, files && prompt.checkpoint != nil)
        Task {
            do {
                let words = try await sessionStore.rewind(id, to: p, files: putBack)
                if let words { actions.draft(words) }
                shown = false
            } catch {
                failure = error.localizedDescription
                working = false
            }
        }
    }
}
