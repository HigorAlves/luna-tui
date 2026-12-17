#if !APPSTORE
import AppKit
import LunaDesign
import LunaMachine
import SwiftUI

/// Machine mode's sheet: a text to change, a file to check, work to ask for, a log.
struct MachineSheetView: View {
    let window: MachineWindow
    let sheet: MachineWindow.Sheet

    var body: some View {
        switch sheet {
        case .editTicket(let ticket, let draft):
            MachineEditSheet(title: "Post your own text to \(ticket.keyLabel)", hint: "Posts to \(ticket.keyLabel) as the Harness's sign-in when you press it, in the draft's place.", verb: "Post to \(ticket.keyLabel)",
                             text: draft.text, unchanged: "It is still the draft's text: approve that instead", done: { window.sheet = nil }) { text in
                await window.ops.act(on: ticket.key, .tickets) { try await $0.editTicket(ticket.key, draft, text: text) }
            }
        case .editCompliance(let draft):
            MachineEditSheet(title: draft.title, hint: "Keeps your text; nothing is sent. Approve it after.", verb: "Save the text", text: draft.text, unchanged: "Nothing changed", done: { window.sheet = nil }) { text in
                await window.ops.act(on: draft.id, .compliance) { _ = try await $0.editCompliance(draft, text: text) }
            }
        case .check: ConfigCheckSheet(window: window)
        case .propose(let repo): ConfigProposeSheet(window: window, repo: repo)
        case .job(let form): MachineJobSheet(window: window, form: form)
        case .log(let task, let title): RunLogSheet(task: task, title: title, client: { window.ops.link.client }) { window.sheet = nil }
        }
    }
}

/// A sheet's frame: 15 bold title, a hint, its body, what went wrong, its buttons.
struct MachineSheetFrame<Content: View, Buttons: View>: View {
    let title: String
    let hint: String
    var width: CGFloat = 560
    var failure: String? = nil
    @ViewBuilder let content: () -> Content
    @ViewBuilder let buttons: () -> Buttons

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 15, weight: .bold)).lineLimit(2)
                Text(hint).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            content()
            GitSheetFailure(text: failure)
            HStack(spacing: 6) {
                Spacer()
                buttons()
            }
        }
        .font(.system(size: 12))
        .padding(.horizontal, 22).padding(.vertical, 20)
        .frame(width: width, alignment: .leading)
        .tint(SettingsTheme.accent)
    }
}

/// The multi-line box every text sheet has.
private struct MachineTextBox: View {
    @Binding var text: String
    var mono = false
    var height: CGFloat = 260
    var body: some View {
        TextEditor(text: $text).font(.system(size: 12, design: mono ? .monospaced : .default)).scrollContentBackground(.hidden)
            .padding(6).frame(height: height)
            .background(WindowChrome.raised, in: .rect(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.14)))
    }
}

/// Cancel (esc) and the sheet's verb (⌘↩), which waits for an answer and stays up on a refusal.
private struct SheetButtons: View {
    let verb: String
    let working: Bool
    var off: String? = nil
    let cancel: () -> Void
    let act: () -> Void

    var body: some View {
        if let off { Text(off).font(.system(size: 11)).foregroundStyle(.secondary) }
        Button(action: cancel) { HStack(spacing: 6) { Text("Cancel"); InspectorKeycap(keys: "esc") } }
            .buttonStyle(InspectorButtonStyle(tone: .grey, height: 28)).keyboardShortcut(.cancelAction)
        Button(action: act) { HStack(spacing: 6) { Text(working ? "Sending…" : verb).lineLimit(1); InspectorKeycap(keys: "⌘↩", onAccent: true) } }
            .buttonStyle(InspectorButtonStyle(tone: .primary, height: 28)).keyboardShortcut(.return, modifiers: .command).disabled(working || off != nil)
    }
}

/// A draft's text, changed by hand. It says where it goes; a refusal stays in it, in the machine's words.
struct MachineEditSheet: View {
    let title: String
    let hint: String
    let verb: String
    let original: String
    let unchanged: String
    let done: () -> Void
    let send: (String) async -> String?
    @State private var text: String
    @State private var working = false
    @State private var failure: String?

    init(title: String, hint: String, verb: String, text: String, unchanged: String, done: @escaping () -> Void, send: @escaping (String) async -> String?) {
        (self.title, self.hint, self.verb, self.unchanged, self.done, self.send) = (title, hint, verb, unchanged, done, send)
        original = text
        _text = State(initialValue: text)
    }

    /// Why it can't be sent; nil when it can.
    nonisolated static func off(_ text: String, original: String, unchanged: String) -> String? {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "There is no text" : text == original ? unchanged : nil
    }

    var body: some View {
        MachineSheetFrame(title: title, hint: hint, width: 640, failure: failure) {
            MachineTextBox(text: $text, height: 320)
        } buttons: {
            SheetButtons(verb: verb, working: working, off: Self.off(text, original: original, unchanged: unchanged), cancel: done) {
                working = true
                Task {
                    failure = await send(text)
                    working = false
                    if failure == nil { done() }
                }
            }
        }
        .interactiveDismissDisabled(working || text != original)
    }
}

/// A luna.yaml's text, checked as the machine reads it.
struct ConfigCheckSheet: View {
    let window: MachineWindow
    @State private var text = ""
    @State private var working = false
    @State private var answer: ConfigCheck?
    @State private var failure: String?

    var body: some View {
        MachineSheetFrame(title: "Check a luna.yaml", hint: "Paste its text. The Harness says how it reads it; nothing is written.", failure: failure) {
            MachineTextBox(text: $text, mono: true)
            if let answer {
                VStack(alignment: .leading, spacing: 4) {
                    Text(answer.ok ? "The Harness reads it" : "The Harness can't use it").font(.system(size: 12, weight: .semibold)).foregroundStyle(answer.ok ? InspectorInk.added : InspectorInk.removed)
                    ConfigLines(check: answer)
                }
            }
        } buttons: {
            SheetButtons(verb: "Check", working: working, off: text.isEmpty ? "There is no text" : text.utf8.count > 256 * 1024 ? "Over 256 KB" : nil, cancel: { window.sheet = nil }) {
                working = true
                Task {
                    do { answer = try await window.ops.ask { try await $0.checkConfig(text) }; failure = nil } catch { failure = MachineOpsDomain.words(error) }
                    working = false
                }
            }
        }
    }
}

/// A repository's scorecards, as the evals print them: what the machine would change of its engines.
struct ConfigProposeSheet: View {
    let window: MachineWindow
    let repo: OpsRepo
    @State private var text = ""
    @State private var working = false
    @State private var answer: ConfigProposal?
    @State private var failure: String?

    var body: some View {
        MachineSheetFrame(title: "Propose \(repo.label)'s engines", hint: "Paste the scorecards, JSON by pack. With a change worth making, a ticket waits with the new luna.yaml; nothing is written before you approve it.", failure: failure) {
            MachineTextBox(text: $text, mono: true, height: 200)
            if let answer {
                VStack(alignment: .leading, spacing: 4) {
                    Text(answer.lines.isEmpty ? "Nothing worth changing" : "\(OpsText.count(answer.lines.count, "change")) proposed" + (answer.taskId == nil ? "" : ", on a ticket that waits for you")).font(.system(size: 12, weight: .semibold))
                    ForEach(answer.lines, id: \.self) { Text($0).textSelection(.enabled) }
                    ForEach(answer.skipped, id: \.self) { Text("Left out: \($0)").foregroundStyle(.secondary) }
                }
                .font(.system(size: 11.5))
            }
        } buttons: {
            SheetButtons(verb: "Propose", working: working, off: Self.candidates(text) == nil ? "That isn't JSON by pack" : nil, cancel: { window.sheet = nil }) {
                guard let candidates = Self.candidates(text) else { return }
                working = true
                Task {
                    do { answer = try await window.ops.ask { try await $0.proposeConfig(repo, candidates: candidates) }; failure = nil } catch { failure = MachineOpsDomain.words(error) }
                    working = false
                }
            }
        }
    }

    /// The object the route takes, or nil.
    nonisolated static func candidates(_ text: String) -> WireValue? {
        guard let value = try? JSONDecoder().decode(WireValue.self, from: Data(text.utf8)), case .object = value else { return nil }
        return value
    }
}

/// Minutes of work to ask for: a design to read, a draft to write.
struct MachineJobSheet: View {
    let window: MachineWindow
    @State var form: MachineJobForm
    @State private var working = false
    @State private var failure: String?
    @State private var picking = false

    private var isDesign: Bool { [.designSpec, .designAudit].contains(form.kind) }

    var body: some View {
        MachineSheetFrame(title: isDesign ? "Read a design" : "Write: \(form.kind.title.lowercased())",
                          hint: isDesign ? "It takes minutes on the Harness. The report stays here until you put it away." : "The Harness writes a draft; nothing leaves it before you approve.", width: 480, failure: failure) {
            if isDesign {
                ThemedSegments(segments: [ThemedSegment(id: MachineJob.Kind.designSpec, label: "Spec from Figma"), ThemedSegment(id: .designAudit, label: "Accessibility audit")], selection: $form.kind)
            }
            if let field = form.field {
                row(field.label) {
                    TextField(field.hint, text: $form.text).textFieldStyle(.plain).padding(.horizontal, 9).frame(height: 28)
                        .background(WindowChrome.raised, in: .rect(cornerRadius: 7, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.primary.opacity(0.14)))
                }
            }
            if form.needsRepo {
                row("Repository") {
                    ComposerChip(open: picking, action: { picking.toggle() }) { Text(form.repo?.label ?? "Pick one") }
                        .popover(isPresented: $picking, arrowEdge: .bottom) {
                            PopoverList(title: "Repository", rows: window.repos.map { PopoverListRow(id: $0.raw, title: $0.label) }, chosen: form.repo?.raw, empty: "The Harness knows no repository.", width: 260,
                                        onPick: { form.repo = OpsRepo($0); picking = false }) { EmptyView() }
                        }
                    Spacer(minLength: 0)
                }
            }
        } buttons: {
            SheetButtons(verb: isDesign ? "Read it" : "Write it", working: working, off: window.ops.offline.map(\.sentence) ?? form.missing, cancel: { window.sheet = nil }) {
                working = true
                Task {
                    failure = await window.ops.start(form.kind, input: form.input, repo: form.needsRepo ? form.repo : nil, about: form.about)
                    working = false
                    if failure == nil {
                        if isDesign { window.view = .design }
                        window.sheet = nil
                    }
                }
            }
        }
    }

    private func row(_ label: String, @ViewBuilder _ content: () -> some View) -> some View {
        HStack(spacing: 10) {
            Text(label).foregroundStyle(.secondary).frame(width: 96, alignment: .leading)
            content()
        }
    }
}
#endif
