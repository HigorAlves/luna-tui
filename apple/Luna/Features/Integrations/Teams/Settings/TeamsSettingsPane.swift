import SwiftUI
import LunaDesign
import LunaCore
import AppKit

/// Settings → Chat → Microsoft Teams, as `TeamsSettings.dc.html` draws it,
/// its two columns stacked in the window's one: the header line and On; the
/// status card (Last read, Open in the Inbox, your status in Teams,
/// Channels, Read now); Account (signed in as, Sign out; Microsoft's sign-in
/// with its code); What Luna may do and the admin's note; Reading; Watch;
/// Priority.
/// The Client ID and "How to register Luna in Azure" sit with Account until
/// Luna has its own registration with Microsoft.
struct TeamsSettingsPane: View {
    var inbox: TeamsInbox = .shared
    var flash: (String) -> Void

    @State private var confirmsSignOut = false
    @State private var showsHowTo: Bool
    @State private var newWord = ""
    @State private var clientId: String
    @State private var tenant: String
    @State private var reading = false

    init(inbox: TeamsInbox = .shared, flash: @escaping (String) -> Void, showsHowTo: Bool? = nil) {
        self.inbox = inbox
        self.flash = flash
        _showsHowTo = State(initialValue: showsHowTo ?? (!inbox.isSetUp && inbox.settings.clientId.isEmpty))
        _clientId = State(initialValue: inbox.settings.clientId)
        _tenant = State(initialValue: inbox.settings.tenant)
    }

    private var s: TeamsSettings { inbox.settings }
    private func edit(_ change: (inout TeamsSettings) -> Void) { inbox.editSettings(change) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header.padding(.top, -14)
            if inbox.isSetUp { statusCard }
            section("Account") { accountCard }
            if inbox.isSetUp {
                VStack(alignment: .leading, spacing: 8) {
                    section("What Luna may do") { permissionsCard }
                    if s.grant(.channelRead) == .waiting { adminNote }
                }
            }
            section("Reading") { readingCard }
            VStack(alignment: .leading, spacing: 8) {
                section("Watch") { watchCard }
                Text(TeamsWords.watchNote(s, channelCount: inbox.channelChoices.count))
                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 4)
            }
            section("Priority") { priorityCard }
            privacyNote
        }
        .task(id: inbox.isSetUp) { await load() }
        .alert("Sign out of Teams?", isPresented: $confirmsSignOut) {
            Button("Sign out", role: .destructive) {
                inbox.signOut()
                flash("✓ Signed out of Teams. Both tokens are out of the Keychain.")
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(Self.signOutMessage)
        }
    }

    nonisolated static let subtitle = "Chats, meeting chats, @mentions and the channels you follow, in the Inbox, sorted by the rules below."
    nonisolated static let signOutMessage = "Luna forgets your sign-in, which leaves the Keychain, and what it read. Your rules stay here, unused until you sign in again. Nothing changes in Teams."
    nonisolated static let adminWords = "needs an admin to approve channel reading. Until then, chats, meeting chats and @mentions work, and channels show as waiting. Send your admin the request: it names Luna and this one permission."
    nonisolated static let privacy = "Luna talks to Microsoft only after you sign in, with the client ID above. It reads your chats, meeting chats, @mentions and the channels you follow; message text is held while shown, never kept on this Mac. It sends only your replies, from your click, and marks a chat read on Done only with Mark as read on. Meeting recordings and notes aren't read: Luna doesn't record meetings yet."

    nonisolated static let azureSteps = [
        "At entra.microsoft.com → App registrations → New registration: name it Luna, accounts in this organizational directory (or any), no redirect URI.",
        "Authentication → Advanced settings → Allow public client flows: Yes. The device code needs no secret and no redirect.",
        "API permissions → Microsoft Graph → Delegated: the ones below. Ask your admin to grant consent for ChannelMessage.Read.All.",
        "Copy the Application (client) ID into Client ID, and your Directory (tenant) ID into Tenant if Luna should only sign in there.",
    ]

    /// What the pane's failure band says, and its one button.
    enum FailureAction: Equatable, Sendable { case signInAgain, readNow }

    /// A failed read or sign-in, whether or not the account is still
    /// known: Microsoft's words, and Sign in again when the tokens are gone
    /// or refused, else Read now. nil while reading works.
    nonisolated static func failure(_ state: TeamsInbox.State, problem: String?, signedIn: Bool,
                                    refused: Bool) -> (words: String, action: FailureAction)? {
        guard case .failed(let why) = state else { return nil }
        let words = problem.flatMap { $0.isEmpty ? nil : $0 } ?? why
        return (words, !signedIn || refused ? .signInAgain : .readNow)
    }

    private func load() async {
        guard inbox.isSetUp else { return }
        await inbox.loadPeople()
        await inbox.loadChannels()
    }

    // MARK: - Header and status

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            Text(Self.subtitle).font(.system(size: 12)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Text(s.enabled ? "On" : "Off").font(.system(size: 12)).foregroundStyle(.secondary)
            Toggle(isOn: Binding(get: { s.enabled }, set: { v in edit { $0.enabled = v } })) { EmptyView() }
                .toggleStyle(AccentSwitchStyle()).fixedSize()
                .accessibilityLabel("Microsoft Teams")
        }
    }

    /// The study's four cells, two rows of two so "Busy · P1 and up" and
    /// "Waiting on admin" with Read now fit the pane's one column.
    private var statusCard: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                statusCell("Last read", TeamsWords.lastRead(inbox.lastRead, new: inbox.lastReadNew, now: inbox.now))
                Divider()
                statusCell("Open in the Inbox", TeamsWords.openLine(inbox.sections))
            }
            Divider()
            HStack(spacing: 0) {
                statusCell("Your status in Teams", TeamsWords.status(inbox.presence, settings: s),
                           dot: inbox.presence.map { $0.isBusy ? Color.red : $0.availability == "Available" ? .green : .orange })
                Divider()
                HStack(alignment: .center, spacing: 8) {
                    statusText("Channels", TeamsWords.channels(s))
                    Spacer(minLength: 6)
                    Button(reading ? "Reading…" : "Read now") {
                        reading = true
                        Task { await inbox.refresh(); reading = false }
                    }
                    .controlSize(.small).disabled(reading)
                }
                .padding(.horizontal, 12).padding(.vertical, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(SettingsTheme.card, in: .rect(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(SettingsTheme.cardStroke))
    }

    private func statusCell(_ title: String, _ value: String, dot: Color? = nil) -> some View {
        statusText(title, value, dot: dot)
            .padding(.horizontal, 12).padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private func statusText(_ title: String, _ value: String, dot: Color? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                if let dot { Circle().fill(dot).frame(width: 7, height: 7).accessibilityHidden(true) }
                Text(value).font(.system(size: 12, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.85)
            }
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 4)
            content()
        }
    }

    // MARK: - Account

    @ViewBuilder
    private var accountCard: some View {
        SettingsCard {
            if inbox.isSetUp, let a = s.account {
                HStack(spacing: 10) {
                    Circle().fill(Color.green).frame(width: 8, height: 8).accessibilityHidden(true)
                    Text("Signed in as \(Text(a.email).bold())\(a.tenantName.isEmpty ? "" : " · \(a.tenantName)")")
                        .font(.system(size: 12.5)).lineLimit(1)
                    Spacer(minLength: 6)
                    Button("Sign out") { confirmsSignOut = true }
                        .buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(.red)
                }
                .padding(.horizontal, 14).padding(.vertical, 9)
                .background(Color.green.opacity(0.07))
            }
            if let f = Self.failure(inbox.state, problem: inbox.problem, signedIn: inbox.isSetUp, refused: inbox.refused) {
                failureBand(f.words, action: f.action)
            }
            ChatSettingsRow("Sign-in", hint: "Microsoft's page, in your browser") {
                signInContent
            }
            // Full width: a GUID in the monospaced face needs it.
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("Client ID").font(.system(size: 12.5))
                    Text("Your Azure app's Application (client) ID, for now").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                HStack(spacing: 8) {
                    TextField("00000000-0000-0000-0000-000000000000", text: $clientId)
                        .textFieldStyle(.roundedBorder).font(.system(size: 12, design: .monospaced))
                        .frame(maxWidth: .infinity)
                        .onSubmit(saveClientId)
                        .accessibilityLabel("Client ID")
                    Button("Save", action: saveClientId).controlSize(.small)
                        .disabled(clientId.trimmingCharacters(in: .whitespaces) == s.clientId)
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            ChatSettingsRow("Tenant", hint: "Empty: any organization") {
                TextField("organizations", text: $tenant)
                    .textFieldStyle(.roundedBorder).font(.system(size: 12, design: .monospaced))
                    .onSubmit(saveClientId)
                    .accessibilityLabel("Tenant")
            }
            howTo
        }
    }

    /// A red dot, Microsoft's words, the one thing to do.
    private func failureBand(_ words: String, action: FailureAction) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Circle().fill(Color.red).frame(width: 8, height: 8).accessibilityHidden(true)
            Text(words).font(.system(size: 12.5)).foregroundStyle(.red)
                .lineLimit(3).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 6)
            switch action {
            case .signInAgain:
                Button("Sign in again") { inbox.startSignIn() }.controlSize(.small)
                    .disabled(s.effectiveClientId.isEmpty || inbox.signIn != nil)
            case .readNow:
                Button(reading ? "Reading…" : "Read now") {
                    reading = true
                    Task { await inbox.refresh(); reading = false }
                }
                .controlSize(.small).disabled(reading)
            }
            if inbox.isSetUp, s.account == nil {
                Button("Sign out") { confirmsSignOut = true }.buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(.red)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.red.opacity(0.07))
        .accessibilityElement(children: .contain)
    }

    private func saveClientId() {
        let id = clientId.trimmingCharacters(in: .whitespacesAndNewlines)
        let t = tenant.trimmingCharacters(in: .whitespacesAndNewlines)
        guard id != s.clientId || t != s.tenant else { return }
        edit { $0.clientId = id; $0.tenant = t }
        flash(id.isEmpty ? "✓ Client ID cleared." : "✓ Client ID saved. Sign in uses it.")
    }

    @ViewBuilder
    private var signInContent: some View {
        switch inbox.signIn {
        case .code(let code):
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(code.userCode)
                        .font(.system(size: 17, weight: .semibold, design: .monospaced))
                        .textSelection(.enabled)
                        .accessibilityLabel("Your code: \(code.userCode)")
                    Spacer(minLength: 0)
                    Button("Cancel") { inbox.cancelSignIn() }.buttonStyle(.plain).font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
                HStack(spacing: 8) {
                    Button("Copy the code") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(code.userCode, forType: .string)
                        flash("✓ The code is on the clipboard.")
                    }
                    .controlSize(.small)
                    Button("Open Microsoft's page") { inbox.openVerification() }.controlSize(.small)
                }
                Text("Type it at \(code.verificationURL.host ?? code.verificationURL.absoluteString) and sign in. Luna waits here; no secret, nothing to paste back.")
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        case .asking:
            Text("Asking Microsoft for a code…").font(.system(size: 11.5)).foregroundStyle(.secondary)
            Spacer(minLength: 0)
        case .failed(let why):
            Text(why).font(.system(size: 11.5)).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 6)
            Button(inbox.isSetUp ? "Try again" : "Sign in") { inbox.startSignIn() }.controlSize(.small)
        case nil:
            if inbox.isSetUp {
                Text("A code on the Mac, no secret. Renews itself; kept in the Keychain.")
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            } else {
                Text("A code on the Mac, no secret. Renews itself; kept in the Keychain.")
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 6)
                // The failure band above already offers Sign in again.
                if Self.failure(inbox.state, problem: inbox.problem, signedIn: false, refused: inbox.refused) == nil {
                    Button("Sign in with Microsoft") { inbox.startSignIn() }
                        .controlSize(.small).disabled(s.effectiveClientId.isEmpty)
                }
            }
        }
    }

    private var howTo: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { showsHowTo.toggle() } label: {
                HStack(spacing: 8) {
                    Image(systemName: "key.horizontal").font(.system(size: 12)).foregroundStyle(.secondary)
                    Text("How to register Luna in Azure").font(.system(size: 12.5))
                    Spacer()
                    Image(systemName: showsHowTo ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(showsHowTo ? "Hide how to register Luna in Azure" : "Show how to register Luna in Azure")
            if showsHowTo {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(Self.azureSteps.enumerated()), id: \.offset) { i, step in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("\(i + 1).").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.secondary)
                            Text(step).font(.system(size: 11.5)).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Delegated permissions").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                        WrapLayout(spacing: 4) {
                            ForEach(TeamsSettings.baseScopes + ["ChannelMessage.Read.All", "Chat.ReadWrite"], id: \.self) { scope in
                                Text(scope).font(.system(size: 10.5, design: .monospaced))
                                    .padding(.horizontal, 6).padding(.vertical, 1)
                                    .background(SettingsTheme.tile, in: .capsule)
                            }
                        }
                    }
                    Button("Open entra.microsoft.com") {
                        if let url = URL(string: "https://entra.microsoft.com/#view/Microsoft_AAD_RegisteredApps/ApplicationsListBlade") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .controlSize(.small)
                }
                .padding(.horizontal, 14).padding(.bottom, 12)
            }
        }
    }

    // MARK: - What Luna may do

    private var permissionsCard: some View {
        SettingsCard {
            ForEach(TeamsPermission.allCases, id: \.self) { p in permissionRow(p) }
        }
    }

    private func permissionRow(_ p: TeamsPermission) -> some View {
        let grant = s.grant(p)
        return HStack(alignment: .top, spacing: 10) {
            Text(grant == .granted ? "✓" : grant == .waiting ? "…" : "–")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(grant == .granted ? Color.green : grant == .waiting ? Color.orange : Color.secondary)
                .frame(width: 14)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(p.title).font(.system(size: 12)).foregroundStyle(grant == .off ? .secondary : .primary)
                Text(p.caption + (p == .people && grant == .off ? " · asked at your next sign-in" : ""))
                    .font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 6)
            if p == .markRead {
                Toggle(isOn: Binding(get: { s.markRead }, set: { inbox.setMarkRead($0) })) { EmptyView() }
                    .toggleStyle(AccentSwitchStyle()).fixedSize()
                    .accessibilityLabel("Mark as read in Teams")
            } else {
                GrantPill(grant: grant)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }

    private var adminNote: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                Text("\(s.account?.tenantName.isEmpty == false ? s.account!.tenantName : "Your organization") \(Self.adminWords)")
                    .font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button("Ask again, once your admin said yes") { inbox.startSignIn(channels: true) }
                    .buttonStyle(.plain).font(.system(size: 11.5)).foregroundStyle(SettingsTheme.accent)
            }
            Spacer(minLength: 6)
            Button("Copy the request") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(TeamsWords.adminRequest(s), forType: .string)
                flash("✓ The request is on the clipboard: send it to your admin.")
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(SettingsTheme.card, in: .rect(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(SettingsTheme.cardStroke))
        .padding(.horizontal, 4)
    }

    // MARK: - Reading

    private var readingCard: some View {
        SettingsCard {
            ChatSettingsRow("Read every") {
                Picker("Read every", selection: Binding(get: { s.readEveryMinutes }, set: { m in edit { $0.readEveryMinutes = m } })) {
                    ForEach(TeamsSettings.readIntervals, id: \.self) { Text("\($0) min").tag($0) }
                }
                .labelsHidden().fixedSize()
                .accessibilityLabel("Read every")
                Text("One request reads every chat's newest message; channels only when they changed.")
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            ChatSettingsRow("When Teams says slow down") {
                Text("Waits as long as Teams asks, then 5 min until it's quiet again")
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            ChatSettingsRow("While you're away") {
                Text("Nothing is read while the Mac sleeps; one catch-up read on wake")
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
        }
    }

    // MARK: - Watch

    private var watchCard: some View {
        SettingsCard {
            switchRow("Chats", "1:1 and group chats", \.chats)
            switchRow("Meeting chats", "Only for meetings you were in", \.meetingChats)
            switchRow("@mentions", "You, and tags you're in (@Mobile team)", \.mentions)
            switchRow("@channel and @team", "Only in channels you watch", \.broadcasts)
            ChatSettingsRow("Channels", hint: "The ones you follow", top: true) {
                channelTokens(\.channels, add: "Add a channel")
            }
            ChatSettingsRow("Muted", top: true) {
                ChatTokens(tokens: s.muted.map { ($0.id, $0.label) } + (s.muteApps ? [("apps", "bots and connectors")] : []),
                           remove: { id in edit { if id == "apps" { $0.muteApps = false } else { $0.muted.removeAll { $0.id == id } } } }) {
                    ChatPickButton(title: "Mute a channel",
                                   choices: (s.muteApps ? [] : [("apps", "bots and connectors")])
                                        + inbox.channelChoices.filter { c in !s.muted.contains(c) }.map { ($0.id, $0.label) },
                                    empty: inbox.isSetUp ? "No channel found" : "Sign in to pick channels") { id, _ in
                        if id == "apps" { edit { $0.muteApps = true } } else if let c = inbox.channelChoices.first(where: { $0.id == id }) {
                            edit { $0.muted.append(c) }
                        }
                    }
                }
            }
        }
    }

    private func switchRow(_ title: String, _ hint: String, _ key: WritableKeyPath<TeamsSettings, Bool>) -> some View {
        ChatSettingsRow(title) {
            Text(hint).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Toggle(isOn: Binding(get: { s[keyPath: key] }, set: { v in edit { $0[keyPath: key] = v } })) { EmptyView() }
                .toggleStyle(AccentSwitchStyle()).fixedSize()
                .accessibilityLabel(title)
        }
    }

    private func channelTokens(_ key: WritableKeyPath<TeamsSettings, [TeamsChannelRef]>, add: String) -> some View {
        ChatTokens(tokens: s[keyPath: key].map { ($0.id, $0.label) }, remove: { id in edit { $0[keyPath: key].removeAll { $0.id == id } } }) {
            ChatPickButton(title: add, choices: inbox.channelChoices.filter { c in !s[keyPath: key].contains(c) }.map { ($0.id, $0.label) },
                           empty: inbox.isSetUp ? "No channel found" : "Sign in to pick channels") { id, _ in
                if let c = inbox.channelChoices.first(where: { $0.id == id }) { edit { $0[keyPath: key].append(c) } }
            }
        }
    }

    // MARK: - Priority

    private var priorityCard: some View {
        SettingsCard {
            ChatSettingsRow("Teams' own flags") {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 4) {
                        TeamsFlagChip(flag: .urgent)
                        Text("is P0 ·").foregroundStyle(.secondary)
                        TeamsFlagChip(flag: .important)
                        Text("at least P1,").foregroundStyle(.secondary)
                    }
                    .fixedSize()
                    Text("before any rule").foregroundStyle(.secondary)
                }
                .font(.system(size: 11))
                Spacer(minLength: 8)
                Toggle(isOn: Binding(get: { s.useFlags }, set: { v in edit { $0.useFlags = v } })) { EmptyView() }
                    .toggleStyle(AccentSwitchStyle()).fixedSize()
                    .accessibilityLabel("Teams' own flags")
            }
            ChatSettingsRow("VIPs", hint: "Never below P1", top: true) {
                ChatTokens(tokens: s.rules.vips.map { ($0.id, $0.name) },
                           remove: { id in edit { $0.rules.vips.removeAll { $0.id == id } } }) {
                    ChatPickButton(title: "Add a VIP",
                                   choices: inbox.people.filter { p in !s.rules.vips.contains { $0.matches(teamsId: p.userId, email: p.email) } }
                                        .map { ($0.userId, $0.name) },
                                    empty: inbox.isSetUp ? "No one found" : "Sign in to pick people") { id, name in
                        let email = inbox.people.first { $0.userId == id }?.email
                        edit { $0.rules.vips.append(ChatPerson(name: name, email: email, teamsId: id)) }
                    }
                }
            }
            ChatSettingsRow("Always P0", top: true) {
                ChatTokens(tokens: s.rules.alwaysP0.map { ($0, $0) }, remove: { w in edit { $0.rules.alwaysP0.removeAll { $0 == w } } }) {
                    TextField("Add a word", text: $newWord)
                        .textFieldStyle(.plain).font(.system(size: 11.5)).frame(width: 90)
                        .onSubmit(addWord)
                        .accessibilityLabel("Add an always-P0 word")
                }
            }
            ChatSettingsRow("Reply within") {
                HStack(spacing: 5) {
                    ForEach(ChatPriority.allCases, id: \.self) { p in
                        if p != .p0 { Text("·").foregroundStyle(.secondary) }
                        Text(p.label).foregroundStyle(.secondary)
                        ChatValueMenu(label: "\(p.label) reply within", value: ChatWords.minutes(s.rules.replyWithin[p]),
                                      choices: ChatRules.replyChoices.map { (ChatWords.minutes($0), $0) }) { m in
                            edit { $0.rules.replyWithin[p] = m }
                        }
                    }
                }
                .font(.system(size: 11.5))
                .fixedSize()
            }
            ChatSettingsRow("Quiet") { quiet }
            ChatSettingsRow("Sort the rest") {
                Text("Apple's on-device model").font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Toggle(isOn: Binding(get: { s.sortTheRest }, set: { v in edit { $0.sortTheRest = v } })) { EmptyView() }
                    .toggleStyle(AccentSwitchStyle()).fixedSize()
                    .accessibilityLabel("Sort the rest")
            }
        }
    }

    private func addWord() {
        let w = newWord.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        newWord = ""
        guard !w.isEmpty, !s.rules.alwaysP0.contains(w) else { return }
        edit { $0.rules.alwaysP0.append(w) }
    }

    @ViewBuilder
    private var quiet: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                if let q = s.quietHours {
                    ChatValueMenu(label: "Quiet from", value: ChatQuietHours.clock(q.start),
                                  choices: ChatQuietHours.halfHours.map { (ChatQuietHours.clock($0), $0) }) { v in edit { $0.quietHours?.start = v } }
                    Text("–").foregroundStyle(.secondary)
                    ChatValueMenu(label: "Quiet until", value: ChatQuietHours.clock(q.end),
                                  choices: ChatQuietHours.halfHours.map { (ChatQuietHours.clock($0), $0) }) { v in edit { $0.quietHours?.end = v } }
                    Text("P0 only").foregroundStyle(.secondary)
                } else {
                    Text("No quiet hours").foregroundStyle(.secondary)
                }
            }
            .fixedSize()
            Toggle(isOn: Binding(get: { s.quietWithPresence }, set: { v in edit { $0.quietWithPresence = v } })) {
                Text("and P1 and up while Teams says Busy or Do not disturb").foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .toggleStyle(.checkbox)
            .accessibilityLabel("Quiet while Busy or Do not disturb in Teams")
        }
        .font(.system(size: 11.5))
        Spacer(minLength: 8)
        Toggle(isOn: Binding(get: { s.quietHours != nil }, set: { on in edit { $0.quietHours = on ? .standard : nil } })) { EmptyView() }
            .toggleStyle(AccentSwitchStyle()).fixedSize()
            .accessibilityLabel("Quiet hours")
    }

    private var privacyNote: some View {
        Label { Text(Self.privacy) } icon: { Image(systemName: "lock.fill") }
            .font(.system(size: 11.5))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 12).padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(SettingsTheme.tile, in: .rect(cornerRadius: 10, style: .continuous))
    }
}

/// The study's Granted and Waiting pills.
private struct GrantPill: View {
    let grant: TeamsSettings.Grant
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let waiting = grant == .waiting
        Text(waiting ? "Waiting" : grant == .granted ? "Granted" : "Off")
            .font(.system(size: 11))
            .padding(.horizontal, 8).padding(.vertical, 1)
            .foregroundStyle(waiting ? Color(hex: scheme == .dark ? "#F3C969" : "#6B4A00") : Color(hex: scheme == .dark ? "#6EE7B0" : "#0E6B45"))
            .background(waiting ? Color(hex: scheme == .dark ? "#3A2E12" : "#FBF0D9") : Color(hex: "#14C37C").opacity(scheme == .dark ? 0.2 : 0.12),
                        in: .capsule)
    }
}

/// Teams' flag as the study chips it: "! URGENT" red, "IMPORTANT" amber.
struct TeamsFlagChip: View {
    let flag: TeamsFlag
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let urgent = flag == .urgent
        Text(flag.label)
            .font(.system(size: 10, weight: .bold))
            .padding(.horizontal, 6)
            .frame(height: 16)
            .foregroundStyle(Color(hex: urgent ? (scheme == .dark ? "#FF9C94" : "#B42318") : (scheme == .dark ? "#F3C969" : "#7A5200")))
            .background(Color(hex: urgent ? (scheme == .dark ? "#4A1D1B" : "#FDE7E7") : (scheme == .dark ? "#3A2E12" : "#FBF0D9")),
                        in: .rect(cornerRadius: 4))
    }
}
