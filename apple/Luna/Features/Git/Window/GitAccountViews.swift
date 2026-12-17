import SwiftUI
import LunaDesign

/// The account a row is read as, only where accounts mix.
struct GitAccountTag: View {
    let name: String
    var body: some View {
        Text(name).font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
            .padding(.horizontal, 7).frame(height: 16)
            .background(Color.primary.opacity(0.06), in: Capsule())
            .frame(maxWidth: 90)
            .fixedSize(horizontal: true, vertical: false)
            .help("Read and acted on as \(name)")
    }
}

/// Whose a pull request is read as, in words.
enum GitAccountWords {
    /// "Read as HigorAlves · the Harness posts as this account".
    nonisolated static func readAs(_ name: String) -> String { "Read as \(name) · the Harness posts as this account" }

    /// "GitHub refused higor-acme's token (401). Its 2 pull requests show as last read; the other accounts carry on."
    nonisolated static func failed(_ reader: MachineReader, others: Int) -> String {
        let error = reader.error ?? ""
        let why = error.hasSuffix(".") ? error : error + "."
        let its = reader.pulls == 0 ? "" : reader.pulls == 1 ? " Its pull request shows as last read" : " Its \(reader.pulls) pull requests show as last read"
        let rest = others == 0 ? "" : others == 1 ? "the other account carries on." : "the other accounts carry on."
        return "\(reader.name): \(why)" + (its.isEmpty ? (rest.isEmpty ? "" : " " + rest.sentence) : its + (rest.isEmpty ? "." : "; " + rest))
    }

    /// "2 pull requests · 1 review requested", or that it was never read.
    nonisolated static func facts(_ reader: MachineReader) -> String {
        if reader.readAt == nil, reader.error == nil { return "Not read yet" }
        var parts: [String] = []
        if reader.pulls > 0 { parts.append(reader.pulls == 1 ? "1 pull request" : "\(reader.pulls) pull requests") }
        if reader.reviews > 0 { parts.append(reader.reviews == 1 ? "1 review requested" : "\(reader.reviews) reviews requested") }
        return parts.isEmpty ? "Nothing open" : parts.joined(separator: " · ")
    }

    /// The repositories of these pull requests with no account chosen, each once, by name.
    nonisolated static func unchosen(_ pulls: [GitPull]) -> [String] {
        Array(Set(pulls.filter { $0.pr.machine?.account == .notChosen }.map(\.pr.repository))).sorted()
    }

    /// "acme/web has no account: several see it. Nothing is sent to it until you choose one."
    nonisolated static func unchosenLine(_ repos: [String]) -> String {
        let names = repos.count <= 2 ? repos.joined(separator: " and ") : "\(repos[0]), \(repos[1]) and \(repos.count - 2) more"
        return repos.count == 1 ? "\(names) has no account: several see it. Nothing is sent to it until you choose one."
            : "\(names) have no account: several see them. Nothing is sent to them until you choose one."
    }
}

/// Above the list: an account GitHub can't be read as, or a repository waiting for one. Neither blocks what was read.
struct GitAccountProblems: View {
    @Environment(IslandState.self) private var state
    let readers: [MachineReader]
    let unchosen: [String]
    /// Why nothing new may be read (`GitDesk.notice`).
    var notice: String?

    nonisolated static let offLine = "GitHub is off on the Harness, so nothing new is read. Turn it on in Settings → Integrations → GitHub."

    var body: some View {
        // One account alone failing is the poll's own error, said by the offline card.
        let failing = readers.count > 1 ? readers.filter { $0.error != nil } : []
        if notice != nil || !failing.isEmpty || !unchosen.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                if let notice { line(notice) }
                ForEach(failing) { r in line(GitAccountWords.failed(r, others: readers.count - 1)) }
                if !unchosen.isEmpty { line(GitAccountWords.unchosenLine(unchosen)) }
                Button("Open Settings → Integrations → GitHub") { state.openSettings(at: .machineGitHub) }
                    .buttonStyle(InspectorButtonStyle(tone: .grey, height: 24))
                    .padding(.leading, 20)
            }
            .inspectorCard()
            .frame(maxWidth: 520, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func line(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.triangle").font(.system(size: 11.5)).foregroundStyle(InspectorInk.approval).frame(width: 14)
                .accessibilityHidden(true)
            Text(text).font(.system(size: 12)).foregroundStyle(GitInk.strong).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The inspector's "Read as HigorAlves", with another account to choose; amber where none is.
struct GitReadAs: View {
    let pull: GitPull
    @Environment(GitDesk.self) private var desk
    @State private var choosing = false
    @State private var sending = false
    @State private var failure: String?

    var body: some View {
        let readers = desk.readers
        let account = pull.pr.machine?.account ?? .unsaid
        if readers.count > 1 || account == .notChosen {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: account == .notChosen ? "exclamationmark.triangle" : "person.crop.circle").font(.system(size: 11.5))
                        .foregroundStyle(account == .notChosen ? AnyShapeStyle(InspectorInk.approval) : AnyShapeStyle(.secondary))
                        .accessibilityHidden(true)
                    Text(words(account, readers)).font(.system(size: 11.5)).foregroundStyle(GitInk.strong).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button(sending ? "Choosing…" : account == .notChosen ? "Choose" : "Change") { choosing = true }
                        .buttonStyle(.plain).font(.system(size: 11.5)).foregroundStyle(SettingsTheme.accent)
                        .disabled(sending || readers.isEmpty)
                        .popover(isPresented: $choosing, arrowEdge: .bottom) { picker(readers) }
                }
                GitSheetFailure(text: failure)
            }
        }
    }

    private func words(_ account: MachinePullFacts.Account, _ readers: [MachineReader]) -> String {
        guard account != .notChosen else { return "No account is chosen for \(pull.pr.repository), and several see it" }
        switch desk.writer(pull) {
        case .login(let login): return GitAccountWords.readAs(login)
        case .refused(let why): return why.sentence
        case .unsaid: return "Read as the Harness's account"
        }
    }

    private func picker(_ readers: [MachineReader]) -> some View {
        PopoverList(title: "Read and act as · \(pull.pr.repository)", rows: readers.map { PopoverListRow(id: $0.id, title: $0.name, detail: $0.error ?? GitAccountWords.facts($0)) },
                    chosen: desk.account(of: pull.pr.repository) ?? "", width: 300,
                    footer: AnyView(Text("For this repository alone. An owner's default is in Settings → Integrations → GitHub.")
                        .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)),
                    onPick: { id in
            choosing = false
            sending = true; failure = nil
            Task {
                failure = await desk.pick(id, repo: pull.pr.repository)
                sending = false
            }
        }) { EmptyView() }
    }
}

/// An account's round mark: its initials on a colour kept by its place in the list.
struct GitHubAccountAvatar: View {
    let login: String
    let index: Int
    var size: CGFloat = 26

    nonisolated static let palette: [Color] = [
        Color(red: 0.40, green: 0.31, blue: 0.78), Color(red: 0.05, green: 0.48, blue: 0.31),
        Color(red: 0.11, green: 0.11, blue: 0.13), Color(red: 0.76, green: 0.25, blue: 0.05),
    ]

    var body: some View {
        Text(GitHubLogin.initials(login))
            .font(.system(size: size * 0.38, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Self.palette[index % Self.palette.count], in: Circle())
            .accessibilityHidden(true)
    }
}

/// A small grey tag: an account's name where accounts mix.
struct GitHubTag: View {
    let text: String
    var body: some View {
        Text(text).font(.system(size: 10, weight: .bold))
            .padding(.horizontal, 6).frame(height: 16)
            .background(Color.primary.opacity(0.07), in: Capsule())
            .foregroundStyle(.secondary)
    }
}
