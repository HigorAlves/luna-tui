import LunaMachine
import LunaDesign
import SwiftUI

#if APPSTORE
/// The App Store build has no areas of the machine's.
struct MachineSlackSettings: View {
    var flash: (String) -> Void = { _ in }
    var body: some View { EmptyView() }
}
#else
/// Settings → Chat → Slack: the machine's workspaces, what it reads and its rules, in one column.
/// Nothing is set on the machine but from a click.
struct MachineSlackSettings: View {
    var flash: (String) -> Void = { _ in }
    var desk: CredentialDesk = MachineCredentials.slack
    @Environment(MachineConnection.self) private var connection
    private let givenDomain: MachineSlackDomain?
    private let givenPlace: String?

    /// A test or snapshot hands in its own domain and place; Luna reads the connection's.
    init(flash: @escaping (String) -> Void = { _ in }, domain: MachineSlackDomain? = nil,
         desk: CredentialDesk = MachineCredentials.slack, place: String? = nil) {
        self.flash = flash
        self.givenDomain = domain
        self.desk = desk
        self.givenPlace = place
    }

    var domain: MachineSlackDomain { givenDomain ?? connection.domains.slack }
    var place: String { givenPlace ?? MachineCredentialWords.place(connection.client.endpoint) }

    /// Why an edit didn't go through, and the row it was made in.
    @State private var problem: (row: String, text: String)?
    @State private var newVip = ""
    @State private var newWord = ""
    @State private var newMuted = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            MachineCredentialsCard(desk: desk, title: "Slack workspaces", symbol: "bubble.left", place: place, flash: flash)
            readsCard
            if let values = domain.values { rules(values) }
        }
    }

    // MARK: What it reads

    private var readsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            SettingsSectionHeader(title: "What it reads", symbol: "tray.and.arrow.down")
            SettingsCard {
                ForEach([MachineSlackWorkspace.Scope.all, .optedIn], id: \.self) { choice in
                    Button { pick(choice) } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 9) {
                            Image(systemName: shownScope == choice ? "largecircle.fill.circle" : "circle").font(.system(size: 12))
                                .foregroundStyle(shownScope == choice ? SettingsTheme.accent : Color.secondary)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(Self.title(choice)).font(.system(size: 12.5))
                                Text(Self.detail(choice)).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 14).padding(.vertical, 9).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(shownScope == choice ? .isSelected : [])
                }
            }
            SettingsFootnote(text: "Kept by the Harness, for every workspace.")
            failure("scope")
        }
    }

    private var shownScope: MachineSlackWorkspace.Scope { domain.values?.scope ?? .unknown }

    private func pick(_ choice: MachineSlackWorkspace.Scope) {
        if choice != shownScope { change("scope", MachineSlackValues.patch(scope: choice)) }
    }

    nonisolated static func title(_ scope: MachineSlackWorkspace.Scope) -> String {
        switch scope {
        case .all: "Mentions and DMs"
        case .optedIn: "Watched and claimed channels only"
        case .unknown: "As the Harness is set"
        }
    }
    nonisolated static func detail(_ scope: MachineSlackWorkspace.Scope) -> String {
        switch scope {
        case .all: "As today: your mentions, your DMs, the threads you're in and the channels you watch."
        case .optedIn: "Only channels you watch, or a repository claims. No mention elsewhere and no DM."
        case .unknown: ""
        }
    }

    private func change(_ row: String, _ values: [String: WireValue], then: @escaping () -> Void = {}) {
        problem = nil
        Task {
            problem = await domain.change(values).map { (row, $0) }
            if problem == nil { then() }
        }
    }

    /// Under the row it was made in.
    @ViewBuilder private func failure(_ row: String) -> some View {
        if let problem, problem.row == row {
            Text(problem.text).font(.system(size: 11.5)).foregroundStyle(InspectorInk.removed)
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: The machine's rules

    @ViewBuilder private func rules(_ v: MachineSlackValues) -> some View {
        SettingsSectionHeader(title: "The Harness's rules", symbol: "slider.horizontal.3")
        SettingsCard {
            ChatSettingsRow("VIPs", hint: "Never below P1", top: true) {
                tokens("vips", v.vips, add: "Name, handle or id", text: $newVip, key: { MachineSlackValues.patch(vips: $0) })
            }
            ChatSettingsRow("Always P0", top: true) {
                tokens("p0", v.p0Keywords, add: "Add a word", text: $newWord, key: { MachineSlackValues.patch(p0Keywords: $0) })
            }
            ChatSettingsRow("Muted", hint: "Never kept", top: true) {
                tokens("muted", v.muted, add: "Channel", text: $newMuted, key: { MachineSlackValues.patch(muted: $0) })
            }
            ChatSettingsRow("Reply within") { clocks(v) }
            failureRow("clocks")
            ChatSettingsRow("Quiet hours") { quiet(v) }
            failureRow("quiet")
            ChatSettingsRow("Mark read in Slack") {
                Toggle(isOn: Binding(get: { v.markRead }, set: { change("read", MachineSlackValues.patch(markRead: $0)) })) {
                    Text("Done also moves your read cursor").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                .toggleStyle(AccentSwitchStyle()).accessibilityLabel("Mark read in Slack")
            }
            failureRow("read")
            ChatSettingsRow("Read every") {
                ChatValueMenu(label: "Read every", value: "\(v.intervalSeconds) s", choices: [30, 60, 120, 300, 600].map { ("\($0) s", $0) }, boxed: true) {
                    change("every", MachineSlackValues.patch(intervalSeconds: $0))
                }
                .font(.system(size: 12))
            }
            failureRow("every")
            ChatSettingsRow("Daily digest") { digest(v) }
            failureRow("digest")
        }
        SettingsFootnote(text: "The Harness's, for Slack in every workspace. Microsoft Teams keeps its own list on this Mac. The Harness sorts what these don't decide, so Sort the rest isn't used.")
    }

    /// The same, as a line of its own right under a row with no room for it.
    @ViewBuilder private func failureRow(_ row: String) -> some View {
        if problem?.row == row { failure(row).padding(.horizontal, 14).padding(.vertical, 7) }
    }

    private func tokens(_ row: String, _ list: [String], add: String, text: Binding<String>, key: @escaping ([String]) -> [String: WireValue]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ChatTokens(tokens: list.map { ($0, $0) }, remove: { gone in change(row, key(list.filter { $0 != gone })) }) {
            TextField(add, text: text).textFieldStyle(.plain).font(.system(size: 11.5)).frame(width: 110)
                .onSubmit {
                    let new = text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
                    text.wrappedValue = ""
                    guard !new.isEmpty, !list.contains(where: { $0.lowercased() == new.lowercased() }) else { return }
                    change(row, key(list + [new]))
                }
                .accessibilityLabel(add)
            }
            failure(row)
        }
    }

    private func clocks(_ v: MachineSlackValues) -> some View {
        HStack(spacing: 5) {
            ForEach(ChatPriority.allCases, id: \.self) { p in
                if p != .p0 { Text("·").foregroundStyle(.secondary) }
                Text(p.label).foregroundStyle(.secondary)
                ChatValueMenu(label: "\(p.label) reply within", value: ChatWords.minutes(v.replyClocks[p.wire].map { $0 / 60 }),
                              choices: ChatRules.replyChoices.map { (ChatWords.minutes($0), $0) }) { m in
                    change("clocks", MachineSlackValues.patch(replyClocks: [p.wire: m.map { $0 * 60 }]))
                }
            }
        }
        .font(.system(size: 11.5)).fixedSize()
    }

    @ViewBuilder private func quiet(_ v: MachineSlackValues) -> some View {
        HStack(spacing: 5) {
            if let q = v.quietHours {
                ChatValueMenu(label: "Quiet from", value: ChatQuietHours.clock(q.start), choices: Self.halfHours) { change("quiet", MachineSlackValues.patch(quietHours: .some(.init(start: $0, end: q.end)))) }
                Text("–").foregroundStyle(.secondary)
                ChatValueMenu(label: "Quiet until", value: ChatQuietHours.clock(q.end), choices: Self.halfHours) { change("quiet", MachineSlackValues.patch(quietHours: .some(.init(start: q.start, end: $0)))) }
                Text(", P0 only").foregroundStyle(.secondary).padding(.leading, -5)
            } else {
                Text("Off: every notice is said").foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 11.5)).fixedSize()
        Spacer(minLength: 8)
        Toggle(isOn: Binding(get: { v.quietHours != nil },
                             set: { on in change("quiet", MachineSlackValues.patch(quietHours: .some(on ? .init(start: 20 * 60, end: 8 * 60) : nil))) })) { EmptyView() }
            .toggleStyle(AccentSwitchStyle()).fixedSize().accessibilityLabel("Quiet hours")
    }

    /// One workspace's, to yourself there: several are each named.
    @ViewBuilder private func digest(_ v: MachineSlackValues) -> some View {
        let teams = (domain.snapshot?.workspaces ?? []).compactMap { w in w.team.map { (w.name ?? $0, $0) } }
        Text("A DM to yourself").font(.system(size: 11)).foregroundStyle(.secondary)
        Spacer(minLength: 8)
        if teams.count > 1, let d = v.digest {
            ChatValueMenu(label: "Digest of", value: teams.first { $0.1 == d.workspace }?.0 ?? d.workspace, choices: teams, boxed: true) {
                change("digest", MachineSlackValues.patch(digest: .some(.init(workspace: $0, at: d.at))))
            }
            .font(.system(size: 12))
        }
        ChatValueMenu(label: "Daily digest", value: v.digest.map { ChatQuietHours.clock($0.at) } ?? "Off",
                      choices: [("Off", Int?.none)] + ChatQuietHours.halfHours.map { (ChatQuietHours.clock($0), Int?.some($0)) }, boxed: true) { at in
            guard let team = v.digest?.workspace ?? teams.first?.1 else { return }
            change("digest", MachineSlackValues.patch(digest: .some(at.map { .init(workspace: team, at: $0) })))
        }
        .font(.system(size: 12))
        .disabled(teams.isEmpty && v.digest == nil)
    }

    private static let halfHours = ChatQuietHours.halfHours.map { (ChatQuietHours.clock($0), $0) }
}
#endif
