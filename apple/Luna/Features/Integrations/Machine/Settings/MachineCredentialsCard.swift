import SwiftUI
import LunaMachine
import BuddyEngine
import LunaDesign

/// The machine's credentials of one kind, as JiraSettings' site rows and
/// HarnessSettings' "way" rows draw theirs: each with who it is, its last four,
/// where it comes from, its pill, Test, Replace… and Remove…. Used by Slack's,
/// GitHub's and Jira's panes. Everything is sent from a click, after the sheet
/// that says what goes where; this Mac keeps no copy.
struct MachineCredentialsCard: View {
    let desk: CredentialDesk
    let title: String
    let symbol: String
    /// Where the machine is, in words (`MachineCredentialWords.place`).
    var place = "the Harness on this Mac"
    var flash: (String) -> Void

    private enum Asking: Identifiable {
        case add
        case replace(MachineCredential)
        case remove(MachineCredential)

        var id: String {
            switch self {
            case .add: "add"
            case .replace(let c): "replace:" + c.id
            case .remove(let c): "remove:" + c.id
            }
        }
    }
    @State private var asking: Asking?

    private var thing: String { MachineCredentialWords.thing(desk.kind) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SettingsSectionHeader(title: title, symbol: symbol)
            if let problem = desk.problem { problemStrip(problem) }
            SettingsCard {
                if desk.credentials.isEmpty { emptyRow }
                ForEach(desk.credentials) { row($0) }
                addRow
            }
            SettingsFootnote(text: "The Harness keeps what you give it and never shows it again. Luna asks \(MachineCredentialWords.service(desk.kind)) for nothing itself while the Harness does.")
        }
        .task { await desk.load() }
        .sheet(item: $asking) { sheet($0) }
    }

    // MARK: The machine's

    @ViewBuilder private var emptyRow: some View {
        HStack(spacing: 8) {
            if desk.isLoading { ProgressView().controlSize(.small) }
            Text(desk.isLoading ? "Asking the Harness…" : desk.isRead ? "No \(thing) yet." : "Not read yet.")
                .font(.system(size: 12)).foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    private func row(_ c: MachineCredential) -> some View {
        let work = desk.work[c.id]
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(MachineCredentialWords.title(c)).font(.system(size: 12.5, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                    Text(MachineCredentialWords.detail(c)).font(.system(size: 11)).foregroundStyle(.secondary)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                MachineCredentialPill(pill: MachineCredentialWords.pill(c, answer: desk.answers[c.id]))
            }
            if let why = why(c) {
                Text(why).font(.system(size: 11.5)).foregroundStyle(InspectorInk.removed)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            HStack(spacing: 6) {
                Button(work == .testing ? "Testing…" : "Test") {
                    Task {
                        await desk.test(c.id)
                        if desk.answers[c.id] == .worked { flash("\(MachineCredentialWords.service(desk.kind)) took it.") }
                    }
                }
                .buttonStyle(InspectorButtonStyle(tone: .grey, height: 22, size: 11))
                .help(work == nil ? "The Harness asks \(MachineCredentialWords.service(desk.kind)) who it is" : "Off: busy with it")
                Button("Replace…") { asking = .replace(c) }.buttonStyle(InspectorButtonStyle(tone: .grey, height: 22, size: 11))
                Button(work == .removing ? "Removing…" : "Remove…") { asking = .remove(c) }
                    .buttonStyle(InspectorButtonStyle(tone: .grey, height: 22, size: 11, ink: InspectorInk.removed))
                if work != nil { ProgressView().controlSize(.mini) }
                Spacer(minLength: 0)
            }
            .disabled(work != nil)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(MachineCredentialWords.title(c))
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
    }

    /// Why it doesn't work: what its last test said here, else what the machine holds against it.
    private func why(_ c: MachineCredential) -> String? {
        if case .failed(let why)? = desk.answers[c.id] { return why }
        guard desk.answers[c.id] == nil, let problem = c.problem, !problem.message.isEmpty else { return nil }
        return problem.message
    }

    private var addRow: some View {
        HStack(spacing: 8) {
            if desk.isAdding { ProgressView().controlSize(.small); Text("Sending…").font(.system(size: 12)).foregroundStyle(.secondary) }
            Spacer(minLength: 0)
            Button("Add \(thing == "account" ? "an" : "a") \(thing)…") { asking = .add }
                .buttonStyle(InspectorButtonStyle(tone: .grey)).disabled(desk.isAdding)
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
    }

    private func problemStrip(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11))
                .foregroundStyle(InspectorInk.approval).accessibilityHidden(true)
            Text(desk.isRead ? text + " The list shows what was read before." : text)
                .font(.system(size: 11.5)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            Spacer(minLength: 8)
            Button("Try again") { Task { await desk.load() } }
                .buttonStyle(InspectorButtonStyle(tone: .grey, height: 22, size: 11)).disabled(desk.isLoading)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(InspectorInk.state(.approval).opacity(0.13), in: .rect(cornerRadius: 10, style: .continuous))
    }

    // MARK: Sheets

    @ViewBuilder private func sheet(_ asking: Asking) -> some View {
        let close = { self.asking = nil }
        switch asking {
        case .add:
            MachineCredentialForm(kind: desk.kind, title: "Add \(thing == "account" ? "an" : "a") \(thing)", place: place, verb: "Add", close: close) { secret in
                close()
                Task { if let id = await desk.add(secret), desk.answers[id] == .worked { flash("The Harness has it, and it works.") } }
            }
        case .replace(let c):
            MachineCredentialForm(kind: desk.kind, title: "Replace \(MachineCredentialWords.title(c))", place: place, verb: "Replace",
                                  site: c.identity?.site ?? c.host, close: close) { secret in
                close()
                Task { await desk.replace(c.id, with: secret) }
            }
        case .remove(let c):
            GitSheetFrame(title: "Remove \(MachineCredentialWords.title(c)) from the Harness?") {
                Text(Self.removeLine(c)).foregroundStyle(GitInk.strong).fixedSize(horizontal: false, vertical: true)
                YesNoButtons(verb: "Remove", no: close) {
                    close()
                    Task { await desk.remove(c.id) }
                }
            }
        }
    }

    nonisolated static func removeLine(_ c: MachineCredential) -> String {
        let service = MachineCredentialWords.service(c.kind)
        let rest = c.source == .store ? "" : " The one in its environment isn't used again either."
        return "The Harness forgets it and stops using \(service) with it.\(rest) Nothing changes in \(service)."
    }
}

struct MachineCredentialPill: View {
    let pill: MachineCredentialWords.Pill

    var body: some View {
        let ink: Color = switch pill.tone {
        case .ok: InspectorInk.added
        case .warn: InspectorInk.approval
        case .failed: InspectorInk.removed
        case .quiet: .secondary
        }
        Text(pill.text).font(.system(size: 11)).lineLimit(1).foregroundStyle(ink)
            .padding(.horizontal, 8).frame(height: 18)
            .background(ink.opacity(0.14), in: Capsule())
            .fixedSize()
    }
}

/// A credential typed in, sent once and kept nowhere on this Mac.
struct MachineCredentialForm: View {
    let kind: MachineCredential.Kind
    let title: String
    let place: String
    let verb: String
    /// The Jira site of the one being replaced.
    var site: String? = nil
    let close: () -> Void
    let send: (MachineCredentialSecret) -> Void
    @State private var typed: [String: String] = [:]
    @FocusState private var focused: String?

    private var fields: [MachineCredentialWords.Field] { MachineCredentialWords.fields(kind) }
    private var secret: MachineCredentialSecret? { MachineCredentialSecret.typed(kind, typed) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 15, weight: .bold))
                Text("It goes to \(place), which keeps it and asks \(MachineCredentialWords.service(kind)) whether it works. This Mac keeps no copy.")
                    .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(fields) { field in
                HStack(spacing: 10) {
                    Text(field.label).font(.system(size: 12.5)).frame(width: 96, alignment: .leading)
                    Group {
                        if field.isSecret { SecureField(field.hint, text: text(field.id)) } else { TextField(field.hint, text: text(field.id)) }
                    }
                    .textFieldStyle(.roundedBorder).focused($focused, equals: field.id)
                    .accessibilityLabel(field.label)
                }
            }
            HStack(spacing: 6) {
                Text(secret == nil ? "Off: fill it in, with no spaces" : "").font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { leave(); close() }.buttonStyle(InspectorButtonStyle(tone: .grey)).keyboardShortcut(.cancelAction)
                Button(verb) {
                    guard let secret else { return }
                    leave()
                    send(secret)
                }
                .buttonStyle(InspectorButtonStyle(tone: .primary)).disabled(secret == nil)
            }
        }
        .padding(.horizontal, 22).padding(.vertical, 20)
        .frame(width: 460)
        .onAppear {
            if let site, kind == .jira { typed["site"] = site }
            focused = fields.first { typed[$0.id] == nil }?.id
        }
        .onDisappear(perform: leave)
    }

    private func text(_ id: String) -> Binding<String> { Binding(get: { typed[id] ?? "" }, set: { typed[id] = $0 }) }

    /// Nothing typed outlives the sheet.
    private func leave() { typed = [:] }
}
