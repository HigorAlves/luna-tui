import SwiftUI
import LunaDesign
import AppKit
import BuddyEngine

/// Git's list, as the study draws it: the band (the view's name, how many
/// and "oldest first"; Filter, Refresh), then a section per group with its
/// chevron and count, the groups that don't wait on you folded at the
/// bottom. ↑↓ walk the rows, ⌘K or a right-click opens a row's actions, c t
/// v m ⇧X o run one. When GitHub can't be read it says why above what was
/// read; with nothing waiting it says so; with no machine it asks for one.
struct GitListView: View {
    let onRun: (GitAction, GitPull) -> Void
    var onSearch: () -> Void = {}
    @Environment(GitStore.self) private var git
    @Environment(IslandState.self) private var state
    @Environment(BoardStore.self) private var board
    /// The Luna machine's keys, questions and accounts.
    @Environment(GitDesk.self) private var desk
    /// The row whose actions are open.
    @State private var menuFor: String?
    @State private var filtering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HarnessGate(subject: .init(name: "Pull requests", plural: true), isSetUp: GitStore.hasMachine) { list }
    }

    @ViewBuilder private var list: some View {
        let pulls = git.pulls
        // The store's, worked out once per change, not per draw.
        let sections = git.sections
        let count = git.shownCount
        let now = Date()
        // Read once for every row: the repositories' colours are the board's projects'.
        let projects = board.board.projects
        let snapshot = state.githubSnapshot
        let capped = Self.capped(snapshot, view: git.view)
        VStack(spacing: 0) {
            band(count: count, pulls: git.shownPulls)
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if let offline = unreadable {
                            GitOfflineCard(offline: offline, readAgo: offline == .unread ? nil : state.githubUpdatedAt.map { GitInbox.age($0, now: now) })
                                .padding(.top, 10)
                        }
                        GitAccountProblems(readers: desk.readers, unchosen: GitAccountWords.unchosen(git.shownPulls), notice: desk.notice).padding(.top, 10)
                        if snapshot != nil, git.view == .needsYou, count == 0, git.query.isEmpty {
                            GitNothingCard(line: GitInbox.nothingLine(pulls)).padding(.vertical, 12)
                        }
                        ForEach(Array(sections.enumerated()), id: \.element.id) { i, s in
                            sectionView(s, caption: s.folded && !(i > 0 && sections[i - 1].folded), now: now, projects: projects,
                                        capped: s.split == .reviewRequested ? capped.reviews : nil)
                        }
                        if sections.isEmpty, snapshot != nil, !(git.view == .needsYou && count == 0 && git.query.isEmpty) {
                            Text(git.query.isEmpty ? "No pull request here." : "No pull request matches “\(git.query)”.")
                                .font(.system(size: 12)).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity).padding(.top, 40)
                        }
                        if let mine = capped.mine {
                            GitCappedLink(text: mine + " of your pull requests listed", url: Self.minePage)
                                .padding(.horizontal, 4).padding(.top, 12).padding(.bottom, 6)
                        }
                    }
                    .padding(.horizontal, 14).padding(.vertical, 4)
                    // One popover for the list, at the row whose actions are open.
                    .overlayPreferenceValue(GitMenuAnchor.self) { anchor in
                        GeometryReader { geo in
                            let r = anchor.map { geo[$0] } ?? .zero
                            Color.clear
                                .frame(width: r.width, height: r.height)
                                .popover(isPresented: menuShown, arrowEdge: .bottom) {
                                    if let p = git.pull(menuFor) {
                                        GitActionMenu(pull: p, readAt: state.githubUpdatedAt) { a in run(a, p) }
                                    }
                                }
                                // Laid out there, not offset: the popover points at the frame.
                                .padding(.leading, r.minX).padding(.top, r.minY)
                        }
                    }
                }
                .scrollIndicators(.automatic)
                .onChange(of: git.selected) { _, id in
                    if let id { withAnimation(Motion.select(reduceMotion)) { scroll.scrollTo(id) } }
                }
            }
            KeyFooter(desk: desk.keys)
        }
        .surfaceKeys(desk.keys, keySource)
        .onAppear {
            if git.selected == nil || !GitStore.order(sections, toggled: git.toggled).contains(git.selected ?? "") {
                git.selected = GitStore.order(sections, toggled: git.toggled).first
            }
        }
        .animation(Motion.fade(reduceMotion), value: git.view)
    }

    /// When GitHub can't be read, and why: what the card advises follows from it.
    private var unreadable: GitOffline? {
        // The Luna machine being down is what keeps the list stale, said in its words.
        if let why = state.machineProblem { return .machineDown(why) }
        return GitOffline.kind(error: state.githubError, read: state.githubSnapshot != nil)
    }

    /// The actions open on a row, as the one popover's binding.
    private var menuShown: Binding<Bool> {
        Binding(get: { menuFor != nil }, set: { if !$0 { menuFor = nil } })
    }

    // MARK: Capped searches

    /// GitHub's two searches read one page each: "20 of 25" where they were cut,
    /// for Review requested's section and for yours at the foot; nil where nothing was.
    /// A repository's view is left out: the totals are every repository's.
    nonisolated static func capped(_ snapshot: GitHubSnapshot?, view: GitView) -> (reviews: String?, mine: String?) {
        guard let snapshot else { return (nil, nil) }
        if case .repository = view { return (nil, nil) }
        if view == .allRepos { return (nil, nil) }
        if case .account = view { return (nil, nil) }
        let mineShown: Bool = switch view {
        case .needsYou, .repository, .allRepos, .account: true
        case .split(let s): s != .reviewRequested
        }
        let reviewsShown: Bool = if case .split(let s) = view { s == .reviewRequested } else { true }
        return (reviewsShown ? snapshot.reviewsListed.label : nil, mineShown ? snapshot.mineListed.label : nil)
    }

    /// GitHub's own lists, for the ones a page left out.
    static let reviewsPage = URL(string: "https://github.com/pulls/review-requested")!
    static let minePage = URL(string: "https://github.com/pulls")!

    // MARK: Band

    private func band(count: Int, pulls: [GitPull]) -> some View {
        WindowBand {
            VStack(alignment: .leading, spacing: 1) {
                Text(GitInbox.title(git.view, readers: desk.readers)).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Text(GitInbox.subtitle(count: count, view: git.view, accounts: desk.isMixed ? GitInbox.accounts(pulls, in: git.view) : 0)).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            ComposerChip(open: filtering, help: "Show one repository's pull requests", chevron: false, action: { filtering.toggle() }) {
                HStack(spacing: 5) {
                    Label(git.repository.map(GitInbox.shortName) ?? "Filter", systemImage: "line.3.horizontal.decrease")
                    InspectorKeycap(keys: PullKeys.keys(.filter))
                }
            }
            .popover(isPresented: $filtering, arrowEdge: .bottom) {
                let repos = GitInbox.repositories(pulls)
                PopoverList(title: "Repository", rows: [PopoverListRow(id: "", title: "Every repository", detail: "\(pulls.count) open")]
                            + repos.map { PopoverListRow(id: $0.name, title: $0.shortName, detail: "\($0.count) open" + ($0.hasCheckout ? "" : " · no checkout")) },
                            chosen: git.repository ?? "", width: 260,
                            onPick: { id in git.repository = id.isEmpty ? nil : id; filtering = false }) { EmptyView() }
            }
            ComposerChip(open: git.refreshing, help: "Read GitHub now", chevron: false, action: { git.refresh() }) {
                HStack(spacing: 5) {
                    Label(git.refreshing ? "Reading…" : "Refresh", systemImage: "arrow.triangle.2.circlepath")
                    InspectorKeycap(keys: PullKeys.keys(.refresh))
                }
            }
            .disabled(git.refreshing)
        }
    }

    // MARK: Sections

    @ViewBuilder private func sectionView(_ s: GitSection, caption: Bool, now: Date, projects: [BoardProject], capped: String?) -> some View {
        let open = GitStore.isOpen(s, toggled: git.toggled)
        HStack(spacing: 8) {
            Button {
                withAnimation(Motion.select(reduceMotion)) {
                    if git.toggled.contains(s.split) { git.toggled.remove(s.split) } else { git.toggled.insert(s.split) }
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: open ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .bold)).frame(width: 11)
                    Text(s.split.sectionLabel)
                    Text("\(s.pulls.count)").fontWeight(.medium).foregroundStyle(GitInk.faint)
                    Spacer(minLength: 4)
                    if caption { Text("not waiting on you").font(.system(size: 11, weight: .regular)).foregroundStyle(GitInk.faint) }
                }
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(s.folded ? GitInk.faint : GitInk.strong)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(.isHeader)
            if let capped { GitCappedLink(text: capped, url: Self.reviewsPage) }
        }
        .padding(.horizontal, 4).padding(.top, 12).padding(.bottom, 6)
        if open {
            ForEach(s.pulls) { p in
                GitPullRow(pull: p, selected: git.selected == p.id, now: now,
                           repoHex: GitInbox.colorHex(p.pr.repository, projects: projects),
                           account: desk.tag(p),
                           onPick: { git.selected = p.id; desk.keys.refocus() },
                           onMenu: { menuFor = p.id },
                           onRun: { a in run(a, p) })
                    .id(p.id)
                    .anchorPreference(key: GitMenuAnchor.self, value: .bounds) { menuFor == p.id ? $0 : nil }
            }
        }
    }

    // MARK: Keys

    private var keySource: KeySource {
        KeySource([.surface(PullKeys.self, facts: {
            desk.facts(git.pick, filtered: git.repository != nil, refreshing: git.refreshing, hasAll: state.githubAllSnapshot != nil,
                       hasRows: !git.order.isEmpty)
        }, run: { action, stroke in perform(action, stroke) }, prompt: { action in
            guard let pick = git.pick else { return nil }
            return action == .clone ? desk.clonePrompt(pick) : PullKeys.action(action).flatMap { desk.prompt($0, pick) }
        })], commands: .init(run: { command in
            switch command {
            case .filter(let text): git.query = text
            case .view(.pulls): git.view = .needsYou
            default: return PaletteProblem("That isn't Pulls': open it from its own view")
            }
            return nil
        }, ask: { _ in .failure(PaletteProblem("That isn't Pulls': open it from its own view")) }))
    }

    private func perform(_ action: PullKeys.Action, _ stroke: KeyStroke) {
        let order = git.order
        func move(_ by: Int) { git.selected = GitStore.step(order, from: git.selected, by: by) }
        switch action {
        case .up: move(-1)
        case .down: move(1)
        case .halfUp: move(-8)
        case .halfDown: move(8)
        case .first: git.selected = order.first
        case .last: git.selected = order.last
        case .previousSplit: git.view = PullKeys.step(from: git.view, by: -1, hasAll: state.githubAllSnapshot != nil)
        case .nextSplit: git.view = PullKeys.step(from: git.view, by: 1, hasAll: state.githubAllSnapshot != nil)
        case .split: if let digit = stroke.digit, PullKeys.views.indices.contains(digit - 1) { git.view = PullKeys.views[digit - 1] }
        case .allRepos: git.view = .allRepos
        case .find: onSearch()
        case .filter: filtering = true
        case .everyRepo: git.repository = nil
        case .refresh: git.refresh()
        case .fixCI, .review, .threads, .open:
            if let pick = git.pick, let a = PullKeys.action(action) { run(a, pick) }
        // Asked first: their prompts act.
        case .merge, .close, .clone: break
        }
    }

    /// An action on a row, from its menu, a key or VoiceOver: the one way
    /// the list hands it to the window, which asks or starts it. One that
    /// can't run does nothing but say so.
    private func run(_ action: GitAction, _ pull: GitPull) {
        guard GitInbox.blocker(pull, action, directBuild: GitStore.directBuild) == nil else { NSSound.beep(); return }
        menuFor = nil
        // What sends is asked by the list's own question, where only y answers.
        if action == .merge || action == .close { desk.ask(action, pull) } else { onRun(action, pull) }
    }
}

/// Where the open actions' row is, for the list's one popover.
private struct GitMenuAnchor: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = value ?? nextValue() }
}

/// "20 of 25 · Open on GitHub": a search GitHub cut at a page, and where the rest are.
struct GitCappedLink: View {
    let text: String
    let url: URL
    var body: some View {
        HStack(spacing: 4) {
            Text(text).foregroundStyle(GitInk.faint)
            Text("·").foregroundStyle(GitInk.faint)
            Button("Open on GitHub") { if !HookServer.isTestHost { NSWorkspace.shared.open(url) } }
                .buttonStyle(.plain).foregroundStyle(SettingsTheme.accent)
                .help("GitHub's search gave Luna one page: the rest are on GitHub")
        }
        .font(.system(size: 11))
        .fixedSize()
    }
}

/// "Nothing needs you": a green check, and what is left.
struct GitNothingCard: View {
    let line: String
    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: "checkmark").font(.system(size: 13, weight: .bold)).foregroundStyle(InspectorInk.added)
                .frame(width: 30, height: 30).background(InspectorInk.state(.finished).opacity(0.17), in: Circle())
            Text("Nothing needs you").font(.system(size: 12.5, weight: .semibold))
            Text(line).font(.system(size: 12)).foregroundStyle(GitInk.strong).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(14)
    }
}

/// Why GitHub can't be read, from what the machine's poll left: the machine can't be reached, GitHub
/// refused it or said something else, or there is no read yet. Each has its own advice.
enum GitOffline: Equatable {
    case unread
    /// GitHub's words, or the machine's.
    case failed(String)
    /// The Luna machine can't be reached, or refused Luna: its words.
    case machineDown(String)

    /// Nil when GitHub was read and nothing went wrong since: "not read yet" otherwise.
    static func kind(error: String?, read: Bool) -> GitOffline? {
        guard let error, !error.isEmpty else { return read ? nil : .unread }
        return .failed(error)
    }

    var title: String { "GitHub can't be read" }

    var reason: String {
        switch self {
        case .unread: "GitHub hasn't been read yet."
        case .failed(let error): error.hasSuffix(".") ? error : error + "."
        case .machineDown(let why): why
        }
    }

    /// The command that fixes it, to copy into a terminal.
    var command: String? {
        switch self {
        case .machineDown: "pnpm start"
        default: nil
        }
    }

    /// What to do when there is no command.
    var advice: String? {
        switch self {
        case .machineDown: "Start it with make up; Luna connects again by itself."
        default: nil
        }
    }

    /// Settings → Integrations → GitHub is where an account GitHub refused is replaced.
    var opensSettings: Bool {
        if case .failed = self { true } else { false }
    }
}

/// "GitHub can't be read": why, what the list shows, and what fixes it.
struct GitOfflineCard: View {
    @Environment(IslandState.self) private var state
    let offline: GitOffline
    /// How long ago the list shown was read; nil when nothing was.
    let readAgo: String?
    @State private var copied = false

    /// "GitHub refused the token (401). The list shows what was read 2 h ago."
    nonisolated static func line(reason: String, readAgo: String?) -> String {
        reason + (readAgo.map { " The list shows what was read \($0) ago." } ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 12.5)).foregroundStyle(InspectorInk.approval)
                Text(offline.title).font(.system(size: 12.5, weight: .semibold))
            }
            Text(Self.line(reason: offline.reason, readAgo: readAgo)).font(.system(size: 12)).foregroundStyle(GitInk.strong)
                .fixedSize(horizontal: false, vertical: true)
            if let advice = offline.advice {
                Text(advice).font(.system(size: 12)).foregroundStyle(GitInk.faint).fixedSize(horizontal: false, vertical: true)
            }
            if let command = offline.command {
                HStack {
                    Text(command).font(.system(size: 11.5, design: .monospaced)).textSelection(.enabled)
                    Spacer()
                    Button(copied ? "Copied" : "Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(command, forType: .string)
                        copied = true
                    }
                    .buttonStyle(.plain).font(.system(size: 11.5)).foregroundStyle(SettingsTheme.accent)
                }
                .padding(.horizontal, 8).padding(.vertical, 6)
                .background(Color.primary.opacity(0.04), in: .rect(cornerRadius: 7, style: .continuous))
            }
            if offline.opensSettings {
                Button("Open Settings → Integrations → GitHub") { state.openSettings(at: .machineGitHub) }
                    .buttonStyle(InspectorButtonStyle(tone: .grey, height: 24))
            }
        }
        .inspectorCard(padding: EdgeInsets(top: 14, leading: 14, bottom: 14, trailing: 14))
        .frame(maxWidth: 420, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
