import SwiftUI
import LunaDesign

/// Git's sidebar, as the study draws it: Find a pull request, the Inbox
/// (Needs you, then each group with its count; Review requested's in amber),
/// the repositories in their colours with their counts or "no checkout", and
/// the machine and when it last read GitHub at the foot.
struct GitSidebar: View {
    @Environment(GitStore.self) private var git
    @Environment(IslandState.self) private var state
    @Environment(GitDesk.self) private var desk
    @Environment(BoardStore.self) private var board

    var body: some View {
        let pulls = git.pulls
        let counts = GitInbox.counts(pulls)
        let now = Date()
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                header("Inbox")
                row(view: .needsYou, symbol: "tray", label: "Needs you", count: GitInbox.needsYouCount(pulls))
                ForEach(GitSplit.allCases, id: \.self) { s in
                    row(view: .split(s), symbol: s.symbol, label: s.sidebarLabel, count: counts[s] ?? 0,
                        alarm: s == .reviewRequested, red: s == .ciFailed, quiet: !s.needsMe)
                }
                // The Luna machine's all-list: every open PR in your repos, newest first.
                if state.githubAllSnapshot != nil {
                    row(view: .allRepos, symbol: "square.grid.2x2", label: "All repos", count: git.allCount, quiet: true)
                }
                // The machine's accounts, where several read GitHub.
                let readers = desk.readers
                if readers.count > 1 {
                    header("Accounts")
                    ForEach(readers) { r in
                        row(view: .account(r.id), symbol: r.error == nil ? "person.crop.circle" : "exclamationmark.triangle", label: r.name, count: r.pulls,
                            quiet: true)
                            .help(r.error ?? GitAccountWords.facts(r))
                    }
                }
                let repos = GitInbox.repositories(pulls)
                if !repos.isEmpty {
                    header("Repositories")
                    // Read once for every row: the colours are the board's projects'.
                    let projects = board.board.projects
                    ForEach(repos) { r in repoRow(r, hex: GitInbox.colorHex(r.name, projects: projects)) }
                }
            }
            .padding(.horizontal, 10).padding(.bottom, 6)
        }
        .scrollIndicators(.never)
        .safeAreaInset(edge: .top, spacing: 0) {
            SidebarSearchField(text: Binding(get: { git.query }, set: { git.query = $0 }), prompt: "Find a pull request", keycap: "/", focusAsk: searchAsks)
                .padding(.horizontal, 10).padding(.top, 4).padding(.bottom, 2)
        }
        .safeAreaInset(edge: .bottom) {
            if GitStore.hasMachine {
                GitMachineFoot(problem: state.machineProblem, line: GitInbox.readLine(state.githubUpdatedAt, now: now))
            }
        }
    }

    /// Bumped by `/` in the list: the search takes the cursor.
    var searchAsks = 0

    private func row(view: GitView, symbol: String, label: String, count: Int,
                     alarm: Bool = false, red: Bool = false, quiet: Bool = false) -> some View {
        let on = git.view == view
        let amber = alarm && count > 0 && !on
        return ThemedSidebarRow(selected: on, horizontal: 10, vertical: 6, action: { pick(view) }) {
            HStack(spacing: 8) {
                Image(systemName: symbol).font(.system(size: 13)).frame(width: 16)
                    .foregroundStyle(on ? SettingsTheme.onAccent : red ? InspectorInk.removed : quiet ? GitInk.strong : Color.primary)
                Text(label).font(.system(size: 13, weight: on ? .semibold : .regular))
                    .foregroundStyle(on ? SettingsTheme.onAccent : quiet ? GitInk.strong : Color.primary)
                Spacer(minLength: 4)
                if count > 0 {
                    Text("\(count)").font(.system(size: 11, weight: amber ? .semibold : .regular)).monospacedDigit()
                        .foregroundStyle(amber ? InspectorInk.approval : SidebarRowStyle.subtitle(selected: on))
                }
            }
        }
    }

    private func repoRow(_ r: GitRepository, hex: String) -> some View {
        let on = git.view == .repository(r.name)
        return ThemedSidebarRow(selected: on, horizontal: 10, vertical: 6, action: { pick(.repository(r.name)) }) {
            HStack(spacing: 8) {
                GitRepoDot(hex: hex).frame(width: 16)
                Text(r.shortName).font(.system(size: 13, weight: on ? .semibold : .regular)).lineLimit(1)
                    .foregroundStyle(on ? SettingsTheme.onAccent : r.hasCheckout ? Color.primary : GitInk.strong)
                Spacer(minLength: 4)
                if r.hasCheckout {
                    Text("\(r.count)").font(.system(size: 11)).monospacedDigit().foregroundStyle(SidebarRowStyle.subtitle(selected: on))
                } else {
                    HStack(spacing: 4) {
                        Image(systemName: "house").font(.system(size: 9.5))
                        Text("no checkout")
                    }
                    .font(.system(size: 11)).foregroundStyle(SidebarRowStyle.subtitle(selected: on))
                    .help("No folder on this Mac has \(r.name)")
                }
            }
        }
    }

    private func pick(_ view: GitView) {
        // The store moves a pick the new view hides to its first row.
        git.view = view
    }

    private func header(_ title: String) -> some View {
        Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            .padding(.horizontal, 10).padding(.top, 10).padding(.bottom, 2)
            .accessibilityAddTraits(.isHeader)
    }
}

/// The sidebar's foot while the Luna machine reads GitHub: green and when it
/// last read, or amber and why it can't be reached.
struct GitMachineFoot: View {
    #if !APPSTORE
    @Environment(MachineConnection.self) private var machine
    #endif
    let problem: String?
    let line: String?

    /// Where it is: "127.0.0.1:4318".
    private var address: String {
        #if APPSTORE
        ""
        #else
        machine.address
        #endif
    }

    /// "Harness · read 40 s ago", or "Harness · not reachable".
    nonisolated static func words(problem: String?, line: String?) -> String {
        if problem != nil { return "Harness · not reachable" }
        guard let line else { return "Harness · connecting" }
        return "Harness · " + read(line)
    }

    /// "GitHub read 2 m ago" after the machine's name: "read 2 m ago".
    nonisolated static func read(_ line: String) -> String {
        let said = line.hasPrefix("GitHub ") ? String(line.dropFirst(7)) : line
        return said.prefix(1).lowercased() + said.dropFirst()
    }

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(problem == nil ? InspectorInk.added : InspectorInk.approval).frame(width: 7, height: 7)
                .accessibilityHidden(true)
            Text(Self.words(problem: problem, line: line))
            Spacer(minLength: 4)
            Text(verbatim: address).lineLimit(1).truncationMode(.middle).font(.system(size: 11, design: .monospaced)).foregroundStyle(.tertiary)
        }
        .font(.system(size: 11)).foregroundStyle(.secondary)
        .padding(.horizontal, 18).padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(problem ?? "GitHub is read by the Harness at \(address); its updates arrive as they happen")
    }
}
