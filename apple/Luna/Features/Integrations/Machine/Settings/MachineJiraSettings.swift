#if !APPSTORE
import SwiftUI
import LunaDesign
import LunaMachine
import BuddyEngine

/// What a settings pane of Jira's reads and edits on the machine.
@MainActor
enum MachineJira {
    static let mapping = JiraMappingDesk {
        HookServer.isTestHost ? MachineClient(tokenPath: nil, tokens: { _ in nil }) : MachineConnection.shared.client
    }
}

/// Settings → Integrations → Jira: the machine's sites (the shared credentials
/// card), a token's last days, and what the machine asks and makes in Jira by
/// itself. Each project's Jira (site, project, intake, statuses, branch) is
/// set in Machine → Projects. An edit is sent as it is made; one that doesn't
/// go waits, shown, until it is sent or let go.
struct MachineJiraSettings: View {
    var desk: JiraMappingDesk = MachineJira.mapping
    var credentials: CredentialDesk = MachineCredentials.jira
    @Environment(MachineConnection.self) private var connection
    private let givenDomain: MachineJiraDomain?

    /// A test or snapshot hands in its own domain; Luna reads the connection's.
    init(domain: MachineJiraDomain? = nil, desk: JiraMappingDesk = MachineJira.mapping, credentials: CredentialDesk = MachineCredentials.jira) {
        self.givenDomain = domain
        self.desk = desk
        self.credentials = credentials
    }

    var domain: MachineJiraDomain { givenDomain ?? connection.domains.jira }
    @State private var said: String?

    private var sites: [String] { domain.reads.sites.map(\.site) }
    /// Why nothing can be changed now.
    private var off: String? { domain.offline.map(JiraMachineWords.off) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let offline = domain.offline { strip(offline + (desk.isRead ? " What is shown was read before." : ""), action: nil) }
            MachineCredentialsCard(desk: credentials, title: credentials.credentials.isEmpty ? "Sites" : "Sites · \(credentials.credentials.count)", symbol: "link",
                                   place: MachineCredentialWords.place(domain.link.client.endpoint),
                                   flash: { said = $0 })
            ForEach(domain.reads.sites) { site in
                if let warning = JiraWords.expiryWarning(site.tokenExpires, now: Date()) {
                    strip(warning.replacingOccurrences(of: "The API token", with: "\(site.site)'s token") + ". Replace it above.", action: nil)
                }
            }
            if let said { Text(said).font(.system(size: 11.5)).foregroundStyle(.secondary) }
            if let problem = desk.problem { strip(problem, action: ("Try again", { Task { await desk.load() } })) }
            waitingStrip
            if !sites.isEmpty { sends.disabled(off != nil || !desk.isRead) }
            SettingsFootnote(text: "Each project's Jira (its site, project, intake and statuses) is set in Harness → Projects.")
            note.padding(.top, 10)
        }
        .task { await desk.load() }
    }

    // MARK: Strips

    private func strip(_ text: String, action: (title: String, run: () -> Void)?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11)).foregroundStyle(InspectorInk.approval).accessibilityHidden(true)
            Text(text).font(.system(size: 11.5)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            Spacer(minLength: 8)
            if let action { Button(action.title, action: action.run).buttonStyle(InspectorButtonStyle(tone: .grey, height: 22, size: 11)) }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(InspectorInk.state(.approval).opacity(0.13), in: .rect(cornerRadius: 10, style: .continuous))
    }

    @ViewBuilder private var waitingStrip: some View {
        if let waiting = desk.waiting {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11)).foregroundStyle(InspectorInk.approval).accessibilityHidden(true)
                    Text(waiting.isConflict ? "This changed on the Harness too. What you see is yours, not sent yet: \(waiting.words)"
                                            : "Not sent: \(waiting.words). What you see is yours.")
                        .font(.system(size: 11.5)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
                HStack(spacing: 6) {
                    Button(waiting.isConflict ? "Send mine" : "Send again") { Task { await desk.sendWaiting() } }
                        .buttonStyle(InspectorButtonStyle(tone: .grey, height: 22, size: 11)).disabled(off != nil)
                    Button("Take the Harness's") { desk.takeTheirs() }.buttonStyle(InspectorButtonStyle(tone: .plain, height: 22, size: 11))
                    if let off { Text(off).font(.system(size: 11)).foregroundStyle(.secondary) }
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(InspectorInk.state(.approval).opacity(0.13), in: .rect(cornerRadius: 10, style: .continuous))
        }
    }

    // MARK: What the machine sends by itself

    @ViewBuilder private var sends: some View {
        SettingsSectionHeader(title: "What the Harness asks and makes by itself", symbol: "paperplane").padding(.top, 10)
        SettingsCard {
            JiraRow("Incident search", hint: "Which site it looks in") { target(.incidents) }
            JiraRow("Action items", hint: "A postmortem's, with their project") {
                target(.actionItems)
                let now = desk.mapping.target(.actionItems)
                JiraField(placeholder: "OPS", value: now.project ?? "", mono: true, width: 90) { text in
                    let k = text.trimmingCharacters(in: .whitespaces).uppercased()
                    guard k.isEmpty || JiraKey.isProjectKey(k) else { said = "\(text) isn't a Jira project key (OPS)."; return }
                    Task { await desk.edit { $0.setting(.actionItems, site: $0.target(.actionItems).site, project: k) } }
                }
            }
        }
        SettingsFootnote(text: "With several sites each names its own; until it does, the Harness sends none of them.")
    }

    private func target(_ use: JiraMapping.Use) -> some View {
        let now = desk.mapping.target(use)
        return Picker("Site", selection: Binding(get: { now.site ?? "" }, set: { v in
            Task { await desk.edit { $0.setting(use, site: v.isEmpty ? nil : v, project: now.project) } }
        })) {
            Text("None").tag("")
            if let site = now.site, !sites.contains(site) { Text("\(site) (not on the Harness)").tag(site) }
            ForEach(sites, id: \.self) { Text($0).tag($0) }
        }
        .labelsHidden().fixedSize()
        .accessibilityLabel(use == .incidents ? "Incident search's site" : "Action items' site")
    }

    // MARK: Privacy

    nonisolated static let privacy = "The Harness holds each site's token, in a file only it reads, and never shows it again; Luna asks Jira for nothing itself. Issue text is read through the Harness when shown and not kept on this Mac. Summaries of comments stay where you pick: Apple Intelligence runs on this Mac."

    private var note: some View {
        Label { Text(Self.privacy) } icon: { Image(systemName: "lock.fill") }
            .font(.system(size: 11.5)).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 12).padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(SettingsTheme.tile, in: .rect(cornerRadius: 10, style: .continuous))
    }
}

/// A row of the Jira pane: the label (and a hint under it) at the study's
/// width, then whatever it sets.
struct JiraRow<Content: View>: View {
    static var labelWidth: CGFloat { 128 }
    let title: String
    var hint: String? = nil
    var top = false
    @ViewBuilder var content: Content

    init(_ title: String, hint: String? = nil, top: Bool = false, @ViewBuilder content: () -> Content) {
        self.title = title
        self.hint = hint
        self.top = top
        self.content = content()
    }

    var body: some View {
        HStack(alignment: top ? .top : .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 12.5))
                if let hint {
                    Text(hint).font(.system(size: 11)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(width: Self.labelWidth, alignment: .leading)
            .padding(.top, top ? 3 : 0)
            content
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A text field kept on Return, or when it loses focus with a change.
struct JiraField: View {
    let placeholder: String
    let value: String
    var mono = false
    var width: CGFloat? = nil
    let commit: (String) -> Void
    @State private var text: String
    @FocusState private var focused: Bool

    init(placeholder: String, value: String, mono: Bool = false, width: CGFloat? = nil, commit: @escaping (String) -> Void) {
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
            // Changed elsewhere: shown unless being typed over.
            .onChange(of: value) { _, v in if !focused { text = v } }
            .accessibilityLabel(placeholder)
    }
}

#endif
