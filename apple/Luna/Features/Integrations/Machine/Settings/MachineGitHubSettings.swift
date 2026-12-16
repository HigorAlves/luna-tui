import LunaMachine
import SwiftUI
import LunaDesign

/// Settings → Integrations → GitHub (`GitHubSettings.dc.html`): whether the machine reads GitHub, the accounts it keeps
/// (`MachineCredentialsCard`), how each account's last read went, and, where several read GitHub, the account of
/// each owner and repository. Nothing in the App Store build, which has no machine.
#if !APPSTORE
struct MachineGitHubAccounts: View {
    let flash: (String) -> Void
    let desk: CredentialDesk
    let github: MachineGitHubDomain
    @Environment(MachineConnection.self) private var connection
    @State private var asking: Asked?
    @State private var sending: String?
    @State private var problem: String?
    @State private var refused: [String: String] = [:]

    private struct Asked: Identifiable { let id: String }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            readsCard
            MachineCredentialsCard(desk: desk, title: "Accounts on the Harness", symbol: "person.2", place: MachineCredentialWords.place(connection.client.endpoint), flash: flash)
            SettingsFootnote(text: "A github.com token with read access to pull requests, checks and your organisations, and write access for what you "
                + "have the Harness do. The Harness keeps it and never shows it again.")
            if !github.readers.isEmpty { readersCard }
            if let list = github.accounts { picks(list) }
        }
    }

    // MARK: Whether it reads

    /// The machine's own reading of GitHub, kept by it for every client; nothing from a machine older than its settings.
    @ViewBuilder private var readsCard: some View {
        if let on = github.served {
            VStack(alignment: .leading, spacing: 6) {
                SettingsCard {
                    SettingsToggleRow(title: "Reads GitHub", subtitle: "The Harness polls your pull requests and runs its pull request tasks. Off, nothing new is read.",
                                      isOn: Binding(get: { on }, set: { value in Task { problem = await github.change(enabled: value) } }))
                }
                .disabled(github.isSwitching || github.status != .live)
                if let problem {
                    Text(problem).font(.system(size: 11.5)).foregroundStyle(InspectorInk.removed).fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled).padding(.leading, 4)
                }
            }
        }
    }

    // MARK: Their last reads

    private var readersCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            SettingsSectionHeader(title: "Last reads", symbol: "arrow.triangle.2.circlepath")
            SettingsCard {
                ForEach(Array(github.readers.enumerated()), id: \.element.id) { index, r in
                    HStack(spacing: 10) {
                        GitHubAccountAvatar(login: r.login ?? "?", index: index)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(r.name).font(.system(size: 12.5, weight: .semibold))
                            Text(GitAccountWords.facts(r)).font(.system(size: 11)).foregroundStyle(.secondary)
                            if let error = r.error {
                                Text(error).font(.system(size: 11.5)).foregroundStyle(InspectorInk.removed).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                            }
                        }
                        Spacer(minLength: 8)
                        MachineCredentialPill(pill: Self.pill(r))
                    }
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .accessibilityElement(children: .combine)
                }
            }
            if github.isMixed { SettingsFootnote(text: "Each account is read on its own: one that fails never stops another, and its pull requests show as last read.") }
        }
    }

    /// "Read 2m ago", or that it can't be read and when it last was.
    nonisolated static func pill(_ r: MachineReader, now: Date = Date()) -> MachineCredentialWords.Pill {
        let read = r.readAt.map { Self.read($0, now: now) }
        if r.error != nil { return .init(text: read ?? "Can't be read", tone: .failed) }
        return .init(text: read ?? "Not read yet", tone: read == nil ? .quiet : .ok)
    }

    /// "Read just now", "Read 2m ago", "Read 3h ago", "Read 2d ago".
    nonisolated static func read(_ at: Date, now: Date) -> String {
        let m = max(0, Int(now.timeIntervalSince(at) / 60))
        switch m {
        case 0: return "Read just now"
        case ..<60: return "Read \(m)m ago"
        case ..<1440: return "Read \(m / 60)h ago"
        default: return "Read \(m / 1440)d ago"
        }
    }

    // MARK: Picks

    @ViewBuilder private func picks(_ list: GitHubAccountList) -> some View {
        let repos = MachineRepoPick.repositories(pulls: [github.inbox, github.all].compactMap { $0 }.flatMap(\.prs).map(\.repo), list: list)
        let chooses = list.isMixed || !list.owners.isEmpty || !list.repos.isEmpty
        if chooses, !list.accounts.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                SettingsSectionHeader(title: "Owners on the Harness, and their account", symbol: "building.2")
                SettingsCard {
                    ForEach(MachineRepoPick.owners(repos, list: list), id: \.self) { ownerRow($0, list) }
                }
            }
        }
        if !repos.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                SettingsSectionHeader(title: "Repositories on the Harness, and the account of each", symbol: "folder")
                SettingsCard { ForEach(repos, id: \.self) { repoRow($0, list, chooses: chooses) } }
                SettingsFootnote(text: "A repository goes to the account chosen for it, else its owner's, else the only account. With none, its pull requests "
                    + "are read by whichever sees them and nothing is sent: never as another account. Everything the Harness does there (merge, close, "
                    + "a comment, a review it posts, its push) goes as that account.")
            }
        }
    }

    private func ownerRow(_ owner: String, _ list: GitHubAccountList) -> some View {
        let id = list.owners["\(GitHubAccountList.host)/\(owner.lowercased())"]
        let gone = id.map { list.account($0) == nil } ?? false
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(owner).font(.system(size: 12.5, weight: .semibold))
                if gone { Text("The one chosen isn't connected: choose another").font(.system(size: 10.5)).foregroundStyle(InspectorInk.approval) }
                refusal("owner:" + owner)
            }
            Spacer(minLength: 8)
            picker("owner:" + owner, title: "Account of \(owner)", chosen: id, name: gone ? "Gone" : id.flatMap { list.account($0) }.map(Self.name) ?? "No default", asks: gone, list: list,
                   none: "No default") { account in await github.pick(account, owner: owner) }
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
    }

    private func repoRow(_ repo: String, _ list: GitHubAccountList, chooses: Bool) -> some View {
        let pick = MachineRepoPick.of(repo, in: list)
        let key = "\(GitHubAccountList.host)/\(repo)".lowercased()
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(GitInbox.shortName(repo)).font(.system(size: 12.5, weight: .semibold))
                Text("\(GitHubAccountList.host)/\(repo)").font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                refusal("repo:" + repo)
            }
            Spacer(minLength: 8)
            if chooses {
                VStack(alignment: .trailing, spacing: 2) {
                    picker("repo:" + repo, title: "Read and act as · \(repo)", chosen: list.repos[key] ?? "", name: pick.account.flatMap { list.account($0) }.map(Self.name) ?? "Choose", asks: pick.asks,
                           list: list, none: "As its owner's, or the only one") { account in await github.pick(account, repo: repo) }
                    if let words = pick.words { Text(words).font(.system(size: 10.5)).foregroundStyle(pick.asks ? AnyShapeStyle(InspectorInk.approval) : AnyShapeStyle(.secondary)) }
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
    }

    @ViewBuilder private func refusal(_ key: String) -> some View {
        if let why = refused[key] { Text(why).font(.system(size: 11)).foregroundStyle(InspectorInk.removed).fixedSize(horizontal: false, vertical: true) }
    }

    nonisolated static func name(_ a: GitHubAccountList.Account) -> String { a.login ?? "An account GitHub hasn't named" }

    private func picker(_ key: String, title: String, chosen: String?, name: String, asks: Bool, list: GitHubAccountList, none: String,
                        send: @escaping (String?) async -> String?) -> some View {
        Button { asking = Asked(id: key) } label: {
            HStack(spacing: 5) {
                Text(sending == key ? "Choosing…" : name).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
            }
        }
        .buttonStyle(InspectorButtonStyle(tone: .grey, height: 24, size: 12))
        .overlay { if asks { RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(InspectorInk.approval, lineWidth: 1.5) } }
        .disabled(sending != nil)
        .accessibilityLabel("\(title): \(name)")
        .popover(isPresented: Binding(get: { asking?.id == key }, set: { if !$0 { asking = nil } }), arrowEdge: .bottom) {
            PopoverList(title: title, rows: [PopoverListRow(id: "", title: none)] + list.accounts.map { PopoverListRow(id: $0.id, title: Self.name($0), detail: $0.error) },
                        chosen: chosen ?? "", width: 300, onPick: { id in
                asking = nil
                sending = key
                refused[key] = nil
                Task {
                    refused[key] = await send(id.isEmpty ? nil : id)
                    sending = nil
                }
            }) { EmptyView() }
        }
    }
}
#endif
