import SwiftUI
import LunaDesign
import LunaMachine
import BuddyEngine

// The pieces the Machine group's forms share, from Settings' own (ChatSettingsRow's
// label at 128, SettingsCard, InspectorButtonStyle): a field kept on Return, a number
// with its unit, what applies when nothing is set, and the Save bar with the
// machine's issues by path.

/// A text field kept on Return, or when it loses focus with a change.
struct MachineField: View {
    /// What it is, for VoiceOver: the field's name, not its sample text.
    let label: String
    let placeholder: String
    let value: String
    var mono = false
    var width: CGFloat? = nil
    let commit: (String) -> Void
    @State private var text: String
    @FocusState private var focused: Bool

    init(label: String, placeholder: String, value: String, mono: Bool = false, width: CGFloat? = nil, commit: @escaping (String) -> Void) {
        self.label = label
        self.placeholder = placeholder
        self.value = value
        self.mono = mono
        self.width = width
        self.commit = commit
        _text = State(initialValue: value)
    }

    var body: some View {
        TextField(placeholder, text: $text)
            .textFieldStyle(.roundedBorder)
            .font(mono ? .system(size: 11.5, design: .monospaced) : .system(size: 12.5))
            .frame(width: width)
            .focused($focused)
            .onSubmit { if text != value { commit(text) } }
            .onChange(of: focused) { _, now in if !now, text != value { commit(text) } }
            .onChange(of: value) { _, v in if !focused { text = v } }
            .accessibilityLabel(label)
    }
}

/// A number and its unit; empty takes the value away (the default applies), and what isn't a number is
/// put back as it was.
struct MachineNumberField: View {
    let label: String
    let value: Double?
    var unit: String = ""
    /// What applies with nothing set: "Default 2".
    var fallback: String? = nil
    var width: CGFloat = 64
    let commit: (Double?) -> Void

    var body: some View {
        HStack(spacing: 6) {
            MachineField(label: label, placeholder: "—", value: value.map(Self.text) ?? "", width: width) { typed in
                let t = typed.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "$", with: "")
                if t.isEmpty { commit(nil) } else if let n = Double(t), n >= 0 { commit(n) }
            }
            .multilineTextAlignment(.trailing)
            .accessibilityLabel(label)
            if !unit.isEmpty { Text(unit).font(.system(size: 11.5)).foregroundStyle(.secondary) }
            if value == nil, let fallback { MachineDefaultTag(text: fallback) }
        }
    }

    nonisolated static func text(_ n: Double) -> String { n.rounded() == n ? String(Int(n)) : String(n) }
}

/// An area edited here changed on the machine meanwhile: Save would meet its newer version.
struct MachineChangedThere: View {
    var body: some View {
        SettingsFootnote(text: "This changed on the Harness while you edit. Saving adopts its version, and your change isn't saved.")
    }
}

/// "Default 30m": what applies while this project or the machine sets nothing.
struct MachineDefaultTag: View {
    let text: String
    var body: some View {
        Text(text).font(.system(size: 10.5)).foregroundStyle(.secondary)
            .padding(.horizontal, 6).padding(.vertical, 1)
            .background(SettingsTheme.tile, in: Capsule())
    }
}

/// A list of words as capsules with their ×, and a field that adds one.
struct MachineTokensField: View {
    let label: String
    let values: [String]
    var placeholder = "Add"
    var mono = false
    let commit: ([String]) -> Void
    @State private var adding = ""

    var body: some View {
        ChatTokens(tokens: values.map { ($0, $0) }, remove: { gone in commit(values.filter { $0 != gone }) }) {
            TextField(placeholder, text: $adding)
                .textFieldStyle(.plain).font(mono ? .system(size: 11, design: .monospaced) : .system(size: 11.5))
                .frame(width: 110)
                .onSubmit {
                    let word = adding.trimmingCharacters(in: .whitespaces)
                    adding = ""
                    guard !word.isEmpty, !values.contains(word) else { return }
                    commit(values + [word])
                }
                .accessibilityLabel("Add to \(label)")
        }
    }
}

/// The machine's refusal, each issue under the place it is about.
struct MachineIssues: View {
    let issues: [ProjectSettingsIssue]
    var body: some View {
        if !issues.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text(issues.count == 1 ? "The Harness refused 1 setting" : "The Harness refused \(issues.count) settings")
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(InspectorInk.removed)
                ForEach(issues, id: \.self) { issue in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(issue.place).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                        Text(issue.message).font(.system(size: 11.5)).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(InspectorInk.state(.error).opacity(0.10), in: .rect(cornerRadius: 10, style: .continuous))
            .textSelection(.enabled)
            .accessibilityElement(children: .combine)
        }
    }
}

/// What a form says under it: the machine's version taken, a refusal, or what Save does; then Discard and Save.
struct MachineSaveBar: View {
    let isDirty: Bool
    let isSaving: Bool
    var notice: String? = nil
    var problem: String? = nil
    /// Why Save can't be pressed beside having nothing to save.
    var off: String? = nil
    var saveTitle = "Save"
    let discard: () -> Void
    let save: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let notice { line(notice, ink: InspectorInk.approval, symbol: "arrow.triangle.2.circlepath") }
            if let problem { line(problem, ink: InspectorInk.removed, symbol: "exclamationmark.triangle.fill") }
            HStack(spacing: 6) {
                Text(off ?? (isDirty ? "Nothing is sent until you press Save." : "Saved on the Harness."))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
                if isDirty { Button("Discard", action: discard).buttonStyle(InspectorButtonStyle(tone: .grey)).disabled(isSaving) }
                Button(isSaving ? "Saving…" : saveTitle, action: save)
                    .buttonStyle(InspectorButtonStyle(tone: isDirty && off == nil ? .primary : .grey))
                    .disabled(!isDirty || isSaving || off != nil)
                    .keyboardShortcut(.return, modifiers: .command)
            }
        }
    }

    private func line(_ text: String, ink: Color, symbol: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: symbol).font(.system(size: 10.5)).foregroundStyle(ink).accessibilityHidden(true)
            Text(text).font(.system(size: 11.5)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
    }
}

/// A choice from a few, as the panes' value menus draw it.
struct MachineChoice<Value: Hashable>: View {
    let label: String
    let value: Value?
    let choices: [(String, Value?)]
    let pick: (Value?) -> Void

    var body: some View {
        ChatValueMenu(label: label, value: choices.first { $0.1 == value }?.0 ?? value.map { "\($0)" } ?? choices.first?.0 ?? "—", choices: choices.map { ($0.0, Box(value: $0.1)) }, boxed: true) { pick($0.value) }
            .font(.system(size: 12))
            .accessibilityLabel(label)
    }

    private struct Box: Hashable { let value: Value? }
}
