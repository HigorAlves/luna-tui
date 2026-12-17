import SwiftUI
import LunaDesign
import AppKit
import LunaMachine

// MARK: - Jira's views while the machine has it
// What the window draws beyond its own: the site's tag and segment, what can't
// be read and why, Move. Each acts from its own button, names the site and the
// account it goes out as, and says off with the machine's reason.

/// A site, only where two meet: 10 pt on the study's grey capsule.
struct JiraSiteTag: View {
    let name: String

    var body: some View {
        Text(name).font(.system(size: 10, weight: .bold)).lineLimit(1)
            .foregroundStyle(GitInk.strong)
            .padding(.horizontal, 6).frame(height: 16)
            .background(Color.primary.opacity(0.06), in: Capsule())
            .fixedSize()
            .accessibilityLabel("On \(name)")
    }
}

/// "Jira can't be read": the machine is down, or every site refused. What was read stays under it.
struct JiraMachineOfflineCard: View {
    @Environment(IslandState.self) private var island
    let reason: String
    let readAgo: String?
    /// The way out is the credential.
    var opensSettings = false

    nonisolated static func line(reason: String, readAgo: String?) -> String {
        let r = reason.hasSuffix(".") ? reason : reason + "."
        return r + (readAgo.map { " The list shows what was \($0)." } ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle").font(.system(size: 12.5)).foregroundStyle(InspectorInk.approval)
                Text("Jira can't be read").font(.system(size: 12.5, weight: .semibold))
            }
            Text(Self.line(reason: reason, readAgo: readAgo)).font(.system(size: 12)).foregroundStyle(GitInk.strong)
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            Text(opensSettings ? "Nothing is sent meanwhile." : "Luna tries again by itself. Nothing is sent meanwhile, and nothing waits to be.")
                .font(.system(size: 12)).foregroundStyle(GitInk.faint).fixedSize(horizontal: false, vertical: true)
            if opensSettings {
                Button("Open Settings → Integrations → Jira") { island.openSettings(at: .machineJira) }
                    .buttonStyle(InspectorButtonStyle(tone: .grey, height: 24))
            }
        }
        .inspectorCard(padding: EdgeInsets(top: 14, leading: 14, bottom: 14, trailing: 14))
        .frame(maxWidth: 420, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One site that can't be read; the others go on.
struct JiraSiteProblemRow: View {
    @Environment(IslandState.self) private var island
    let site: JiraSiteFacts
    let readAgo: String?
    let alone: Bool

    nonisolated static func line(_ site: JiraSiteFacts, readAgo: String?, alone: Bool) -> String {
        let why = (site.problem ?? "").hasSuffix(".") ? site.problem ?? "" : (site.problem ?? "It can't be read") + "."
        return why + " Its issues show as last read" + (alone ? "." : "; the other sites carry on.")
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle").font(.system(size: 11)).foregroundStyle(InspectorInk.approval)
            Text("\(Text(site.site).fontWeight(.semibold)): \(Self.line(site, readAgo: readAgo, alone: alone))")
                .font(.system(size: 11.5)).foregroundStyle(JiraInk.amberText)
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            Spacer(minLength: 8)
            if site.isRefused {
                Button("Renew") { island.openSettings(at: .machineJira) }
                    .buttonStyle(.plain).font(.system(size: 11.5, weight: .medium)).foregroundStyle(SettingsTheme.accent)
                    .help("Settings → Integrations → Jira: replace the site's token")
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(JiraInk.amberWash, in: .rect(cornerRadius: 9, style: .continuous))
    }
}

/// "Where" lines of a sheet that sends: the site and who it goes out as.
struct JiraSendFacts: View {
    let site: String
    let account: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            row("Site", site)
            row("As", account ?? "the site's account")
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack(spacing: 8) {
            Text(label).foregroundStyle(.secondary).frame(width: 64, alignment: .leading)
            Text(value).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
        }
    }
}

/// What went wrong with a send, and, when it may have gone, the person's own decision to send it again.
struct JiraSendFailure: View {
    let words: String
    let mayHaveGone: Bool
    /// Where the person looks before it is sent again.
    var look = "Look in Jira first: it may already be there."
    let again: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(words).font(.system(size: 11.5)).foregroundStyle(InspectorInk.removed)
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            if mayHaveGone {
                HStack(spacing: 8) {
                    Text(look).font(.system(size: 11.5)).foregroundStyle(GitInk.strong)
                    Spacer(minLength: 4)
                    Button("Send it again", action: again).buttonStyle(InspectorButtonStyle(tone: .grey, height: 24))
                }
            }
        }
    }
}

/// Move in Jira: the transitions the issue takes now, read as the sheet
/// opens, the fields one asks for, and Move. A transition that asks for what
/// Luna can't give is shown, with why.
struct JiraMoveSheet: View {
    @Environment(JiraWindow.self) private var window
    let issue: JiraIssue
    let account: String?
    let machine: (any JiraMachine)?
    let onDone: () -> Void
    @State private var transitions: [MachineJiraTransition]?
    @State private var picked: String?
    @State private var values: [String: String] = [:]
    @State private var listing = false
    @State private var working = false
    @State private var failure: (words: String, mayHaveGone: Bool)?
    @State private var sendKey = JiraSendKey()

    init(issue: JiraIssue, account: String?, machine: (any JiraMachine)?, transitions: [MachineJiraTransition]? = nil, picked: String? = nil, onDone: @escaping () -> Void) {
        self.issue = issue
        self.account = account
        self.machine = machine
        self.onDone = onDone
        _transitions = State(initialValue: transitions)
        _picked = State(initialValue: picked)
    }

    private var chosen: MachineJiraTransition? { transitions?.first { $0.id == picked } }

    /// Why Move is off; nil when it can be pressed.
    nonisolated static func off(_ transition: MachineJiraTransition?, values: [String: String], offline: String?) -> String? {
        if let offline { return JiraMachineWords.off(offline) }
        guard let transition else { return "Off: pick where it goes" }
        if let field = transition.unfillable { return "Off: it asks for \(field.name), which only Jira's own screen takes" }
        if let missing = transition.asked.first(where: { (values[$0.id] ?? "").trimmingCharacters(in: .whitespaces).isEmpty }) { return "Off: \(missing.name) is needed" }
        return nil
    }

    var body: some View {
        let off = Self.off(chosen, values: values, offline: machine.map(\.offline) ?? JiraMachineWords.unreachable)
        JiraSheetFrame(title: "Move \(issue.key) in Jira?", width: 400) {
            Text(issue.summary).foregroundStyle(GitInk.strong).lineLimit(2)
            HStack(spacing: 8) {
                Text("From").foregroundStyle(.secondary).frame(width: 64, alignment: .leading)
                JiraLozengeView(status: issue.status, category: issue.statusCategory)
                Spacer()
            }
            HStack(spacing: 8) {
                Text("To").foregroundStyle(.secondary).frame(width: 64, alignment: .leading)
                ComposerChip(open: listing, help: "The moves Jira offers from here", action: { listing.toggle() }) {
                    Text(chosen.map { $0.to.name } ?? (transitions == nil ? "Reading…" : "Pick a status"))
                }
                .disabled(transitions?.isEmpty != false)
                .popover(isPresented: $listing, arrowEdge: .bottom) {
                    PopoverList(title: "Move to", rows: (transitions ?? []).map { t in
                        PopoverListRow(id: t.id, title: t.to.name,
                                       detail: t.unfillable.map { "Off: asks for \($0.name)" } ?? (t.name == t.to.name ? (t.asked.isEmpty ? "" : "Asks for " + t.asked.map(\.name).joined(separator: ", ")) : t.name),
                                       disabled: t.unfillable != nil)
                    }, chosen: picked, width: 260, onPick: { picked = $0; values = [:]; listing = false }) { EmptyView() }
                }
                Spacer()
            }
            if transitions?.isEmpty == true {
                Text("Jira offers no move from here.").font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
            ForEach(chosen?.asked ?? []) { field in
                HStack(spacing: 8) {
                    Text(field.name).foregroundStyle(.secondary).lineLimit(1).frame(width: 64, alignment: .leading)
                    if let allowed = field.allowed {
                        ThemedMenuField(options: allowed.map { ($0.name, $0.name) }, value: Binding(get: { values[field.id] ?? "" }, set: { values[field.id] = $0 }), prompt: "Pick one")
                    } else {
                        TextField(field.name, text: Binding(get: { values[field.id] ?? "" }, set: { values[field.id] = $0 })).textFieldStyle(.roundedBorder)
                    }
                }
            }
            JiraSendFacts(site: issue.site ?? "", account: account)
            if let failure {
                JiraSendFailure(words: failure.words, mayHaveGone: failure.mayHaveGone) { sendKey.again(); move() }
            }
            HStack(spacing: 6) {
                if let off, transitions != nil { Text(off).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2) }
                Spacer()
                Button("Cancel", action: onDone).buttonStyle(InspectorButtonStyle(tone: .grey)).keyboardShortcut(.cancelAction)
                Button(working ? "Moving…" : "Move", action: move)
                    .buttonStyle(InspectorButtonStyle(tone: .primary))
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(off != nil || working)
            }
            .padding(.top, 4)
        }
        .task { await load() }
    }

    private func load() async {
        guard transitions == nil, let machine, let ref = issue.ref else { return }
        do {
            let list = try await machine.transitions(ref)
            transitions = list
            if list.count == 1, list[0].unfillable == nil { picked = list[0].id }
        } catch { failure = (JiraMachineWords.words(error), false) }
    }

    private func move() {
        guard let machine, let ref = issue.ref, let chosen, !working, Self.off(chosen, values: values, offline: machine.offline) == nil else { return }
        let fields = chosen.asked.reduce(into: [String: String]()) { $0[$1.id] = values[$1.id] }
        let key = sendKey.of("\(ref.id) \(chosen.id) \(fields.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" })")
        working = true; failure = nil
        Task {
            do {
                window.took(try await machine.move(ref, transition: chosen.id, fields: fields, key: key))
                onDone()
            } catch { failure = (JiraMachineWords.words(error), JiraMachineWords.mayHaveGone(error)) }
            working = false
        }
    }
}

/// A value from a short list, opened as the window's own popover.
struct ThemedMenuField: View {
    let options: [(id: String, title: String)]
    @Binding var value: String
    let prompt: String
    @State private var open = false

    var body: some View {
        ComposerChip(open: open, help: prompt, action: { open.toggle() }) {
            Text(options.first { $0.id == value }?.title ?? (value.isEmpty ? prompt : value)).lineLimit(1)
        }
        .popover(isPresented: $open, arrowEdge: .bottom) {
            PopoverList(title: prompt, rows: options.map { PopoverListRow(id: $0.id, title: $0.title) }, chosen: value, width: 260,
                        onPick: { value = $0; open = false }) { EmptyView() }
        }
        Spacer(minLength: 0)
    }
}

extension JiraIssue {
    /// The machine's name for it; nil for one Luna read itself.
    var ref: JiraRef? { site.map { JiraRef(site: $0, key: key) } }
}
