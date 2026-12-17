import SwiftUI
import LunaDesign
import AppKit

/// Jira's list, as the study draws it: the band (the view's name, "7 open ·
/// 5 on the board · by status"; Filter, Refresh, New issue), then a section
/// per status category with its chevron and count, Done folded at the
/// bottom. The registry's keys (`JiraSurface`) walk the rows and act on the pick
/// (o i t c n R), All sites and each site's own problem. When Jira can't be read it
/// says why above what was read; with no machine, one "Connect a Harness" card.
struct JiraListView: View {
    var onSearch: () -> Void = {}
    var onOpenTicket: (UUID) -> Void = { _ in }
    @Environment(JiraWindow.self) private var window
    @Environment(JiraStore.self) private var jira
    @Environment(BoardStore.self) private var boardStore
    @Environment(IslandState.self) private var island
    @State private var filtering = false
    @State private var siting = false
    /// The list is short of room (the machine's, with a site beside each issue).
    @State private var narrow = false
    @State private var keys = KeyDesk()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        @Bindable var window = window
        let board = boardStore.board
        let now = Date()
        let listed = window.listed(board: board, now: now)
        VStack(spacing: 0) {
            list(listed, board: board, now: now)
            KeyFooter(desk: keys)
        }
        .onGeometryChange(for: Bool.self) { $0.size.width < 600 } action: { narrow = $0 }
        .surfaceKeys(keys, source(listed, board: board))
        .onAppear { window.settle(listed.order) }
        .onChange(of: listed.order) { _, order in window.settle(order) }
        .animation(Motion.fade(reduceMotion), value: window.view)
        .sheet(isPresented: $window.creating) {
            JiraNewIssueSheet(projects: window.projects(board: board), onDone: { window.creating = false })
        }
        .sheet(item: $window.commenting) { issue in
            JiraCommentSheet(issue: issue, onDone: { window.commenting = nil })
        }
        .sheet(item: $window.moving) { issue in
            JiraMoveSheet(issue: issue, account: window.account(of: issue)?.displayName, machine: jira.machine, onDone: { window.moving = nil })
        }
        .sheet(item: $window.importing) { issue in
            JiraImportSheet(model: .live(issue, state: island, jira: jira, window: window), onDone: { window.importing = nil },
                            onOpenTicket: { id in window.importing = nil; onOpenTicket(id) })
        }
    }

    private func list(_ listed: JiraWindow.Listed, board: Board, now: Date) -> some View {
        VStack(spacing: 0) {
            band(listed, board: board)
            HarnessGate(subject: .init(name: "Jira"), isSetUp: jira.hasMachine()) { issues(listed, now: now) }
        }
    }

    @ViewBuilder private func issues(_ listed: JiraWindow.Listed, now: Date) -> some View {
        VStack(spacing: 0) {
            if !jira.isSetUp {
                JiraNotSetUpCard().padding(.horizontal, 14).padding(.top, 14)
                Spacer(minLength: 0)
            } else {
                ScrollViewReader { scroll in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            machineProblems(now)
                            ForEach(listed.sections) { s in sectionView(s, now: now) }
                            if listed.sections.isEmpty { empty(listed) }
                        }
                        .padding(.horizontal, 14).padding(.vertical, 4)
                    }
                    .scrollIndicators(.automatic)
                    .onChange(of: window.selected) { _, key in
                        if let key { withAnimation(Motion.select(reduceMotion)) { scroll.scrollTo(key) } }
                    }
                }
            }
        }
    }

    // MARK: The machine's

    /// What can't be read: all of Jira, or one site beside the others.
    @ViewBuilder private func machineProblems(_ now: Date) -> some View {
        let reads = jira.machineReads
        let bad = (reads?.sites ?? []).filter { $0.problem != nil }
        let ago = jira.lastRead.map { JiraWords.readAgo($0, now: now) }
        if case .failed(let why) = jira.state {
            JiraMachineOfflineCard(reason: why, readAgo: ago, opensSettings: window.offline == nil && bad.contains(where: \.isRefused)).padding(.top, 10)
        } else {
            VStack(spacing: 6) {
                ForEach(bad) { site in
                    JiraSiteProblemRow(site: site, readAgo: ago, alone: reads?.sites.count == 1)
                }
            }
            .padding(.top, bad.isEmpty ? 0 : 10)
        }
    }

    private func facts(_ listed: JiraWindow.Listed, board: Board) -> JiraSurface.Facts {
        let pick = window.pick(in: listed)
        let issue = pick.map { window.issue(for: $0) }
        return JiraSurface.Facts(hasPick: pick != nil, hasTicket: pick?.ticket != nil, offline: window.offline,
                                 commentOff: issue?.off["comment"], importOff: issue?.off["import"],
                                 newOff: window.projects(board: board).isEmpty ? "no project is set up for Jira" : nil,
                                 isReading: window.refreshing || jira.reading)
    }

    private func source(_ listed: JiraWindow.Listed, board: Board) -> KeySource {
        KeySource([.surface(JiraSurface.self, facts: { facts(listed, board: board) }, run: { action, _ in
            perform(action, listed)
        })])
    }

    /// All sites · acme 7 · home 1: only where two meet.
    @ViewBuilder private func siteSegment(_ listed: JiraWindow.Listed) -> some View {
        if let reads = jira.machineReads, reads.mixes {
            let names = reads.sites.map(\.site)
            let pick = Binding(get: { window.site ?? "" }, set: { window.site = $0.isEmpty ? nil : $0 })
            let count = { (site: String) in listed.rows.filter { $0.issue.site == site && JiraLozenge.of($0.issue.statusCategory) != .done }.count }
            let segments = [ThemedSegment(id: "", label: "All sites")] + names.map { n in
                let open = count(n)
                return ThemedSegment(id: n, label: JiraMachineWords.tag(n, among: names) + (open > 0 ? " \(open)" : ""))
            }
            // Where the band is short of room, the same choice as a chip.
            ViewThatFits(in: .horizontal) {
                ThemedSegments(segments: segments, selection: pick, raised: true).fixedSize()
                ComposerChip(open: siting, help: "Which site's issues show", action: { siting.toggle() }) {
                    Text(segments.first { $0.id == pick.wrappedValue }?.label ?? "All sites")
                }
                .popover(isPresented: $siting, arrowEdge: .bottom) {
                    PopoverList(title: "Site", rows: segments.map { PopoverListRow(id: $0.id, title: $0.label, detail: $0.id.isEmpty ? nil : $0.id) }, chosen: pick.wrappedValue, width: 260,
                                onPick: { pick.wrappedValue = $0; siting = false }) { EmptyView() }
                }
            }
        }
    }

    // MARK: Band

    private func band(_ listed: JiraWindow.Listed, board: Board) -> some View {
        let projects = window.projects(board: board)
        let name: String? = if case .project(let key, _) = window.view { projects.first { $0.key == key }?.name } else { nil }
        return WindowBand {
            VStack(alignment: .leading, spacing: 1) {
                Text(JiraInbox.title(window.view, projectName: name, found: window.found?.key)).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Text(jira.isSetUp ? JiraInbox.subtitle(listed.sections) : "Not connected").font(.system(size: 11)).foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .layoutPriority(-1)
            Spacer(minLength: 8)
            siteSegment(listed)
            ComposerChip(open: filtering, help: "Show one Jira project's issues", chevron: false, action: { filtering.toggle() }) {
                bandLabel(window.project ?? "Filter", symbol: "line.3.horizontal.decrease")
            }
            .disabled(!jira.isSetUp)
            .popover(isPresented: $filtering, arrowEdge: .bottom) {
                let keys = Self.projectKeys(listed.rows)
                PopoverList(title: "Jira project", rows: [PopoverListRow(id: "", title: "Every project", detail: "\(listed.rows.count) here")]
                            + keys.map { k in PopoverListRow(id: k, title: projects.first { $0.key == k }.map { "\(k) · \($0.name)" } ?? k,
                                                              detail: "\(listed.rows.filter { $0.issue.projectKey == k }.count) here") },
                            chosen: window.project ?? "", width: 260,
                            onPick: { id in window.project = id.isEmpty ? nil : id; filtering = false }) { EmptyView() }
            }
            ComposerChip(open: window.refreshing, help: "Read Jira again (R)", chevron: false, action: { Task { await window.refresh() } }) {
                bandLabel(window.refreshing || jira.reading ? "Reading…" : "Refresh", symbol: "arrow.triangle.2.circlepath")
            }
            .disabled(window.refreshing || !jira.isSetUp)
            Button { window.creating = true } label: {
                Label("New issue", systemImage: "plus").labelStyle(.titleAndIcon)
            }
            .buttonStyle(InspectorButtonStyle(tone: .primary, height: 26))
            .disabled(!jira.isSetUp || projects.isEmpty || window.offline != nil)
            .help(window.offline.map(JiraMachineWords.off) ?? (projects.isEmpty ? "Off: set a project up for Jira in Settings → Harness → Projects" : "Make an issue in Jira (n)"))
        }
    }

    /// A chip's words; its glyph alone where the band is short of room.
    @ViewBuilder private func bandLabel(_ title: String, symbol: String) -> some View {
        if narrow { Label(title, systemImage: symbol).labelStyle(.iconOnly) } else { Label(title, systemImage: symbol) }
    }

    /// The Jira projects the rows come from, in key order.
    nonisolated static func projectKeys(_ rows: [JiraIssueItem]) -> [String] {
        Array(Set(rows.map(\.issue.projectKey).filter { !$0.isEmpty })).sorted()
    }

    // MARK: Sections

    @ViewBuilder private func sectionView(_ s: JiraSection, now: Date) -> some View {
        let open = JiraInbox.isOpen(s, toggled: window.toggled)
        Button {
            withAnimation(Motion.select(reduceMotion)) {
                if window.toggled.contains(s.kind) { window.toggled.remove(s.kind) } else { window.toggled.insert(s.kind) }
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: open ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .bold)).frame(width: 11)
                Text(s.title)
                Text("\(s.rows.count)").fontWeight(.medium).foregroundStyle(GitInk.faint)
                Spacer(minLength: 4)
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(s.folded ? GitInk.faint : GitInk.strong)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(.isHeader)
        .padding(.horizontal, 4).padding(.top, 12).padding(.bottom, 6)
        if open {
            ForEach(s.rows) { r in
                JiraIssueRow(row: r, selected: window.selected == r.id, due: JiraInbox.due(r.issue.dueAt, now: now, timeZone: window.timeZone(of: r.issue)),
                             site: window.site == nil ? window.siteTag(of: r.issue) : nil, narrow: narrow, importOff: window.offline ?? r.issue.off["import"],
                             onPick: { window.selected = r.id; keys.refocus() },
                             onImport: { importIssue(r) },
                             onOpenTicket: onOpenTicket)
                    .id(r.id)
            }
        }
    }

    @ViewBuilder private func empty(_ listed: JiraWindow.Listed) -> some View {
        let words: String = if jira.lastRead == nil, jira.state != .connected, window.view != .found {
            "Reading Jira…"
        } else if !window.query.isEmpty, JiraInbox.key(in: window.query) != nil {
            "No issue here matches “\(window.query)”. Press return to look it up in Jira."
        } else if !window.query.isEmpty {
            "No issue matches “\(window.query)”."
        } else {
            switch window.view {
            case .assigned: "Nothing is assigned to you."
            case .intake: "Nothing new: every issue the intake matches is on the board."
            case .linked: "No ticket carries an issue yet."
            case .dueThisWeek: "Nothing is due this week."
            case .project: "No issue from this project here."
            case .found: "No issue here."
            }
        }
        Text(words).font(.system(size: 12)).foregroundStyle(.secondary).multilineTextAlignment(.center)
            .frame(maxWidth: .infinity).padding(.top, 40)
    }

    // MARK: Keys

    private func perform(_ action: JiraSurface.Action, _ listed: JiraWindow.Listed) {
        let pick = window.pick(in: listed)
        switch action {
        case .up: window.selected = GitStore.step(listed.order, from: window.selected, by: -1)
        case .down: window.selected = GitStore.step(listed.order, from: window.selected, by: 1)
        case .search: onSearch()
        case .refresh: Task { await window.refresh() }
        case .newIssue: if jira.isSetUp { window.creating = true }
        case .open:
            guard let pick, let url = URL(string: pick.issue.url) else { NSSound.beep(); return }
            if !HookServer.isTestHost { NSWorkspace.shared.open(url) }
        case .importIssue:
            guard let pick, pick.ticket == nil else { NSSound.beep(); return }
            importIssue(pick)
        case .ticket:
            guard let id = pick?.ticket?.id else { NSSound.beep(); return }
            onOpenTicket(id)
        case .comment:
            guard let pick, jira.isSetUp else { NSSound.beep(); return }
            window.commenting = window.issue(for: pick)
        }
    }

    /// The Import sheet on the row's issue, picked so its whole read
    /// follows; nothing is made or sent until the sheet's Create.
    private func importIssue(_ row: JiraIssueItem) {
        window.selected = row.id
        let issue = window.issue(for: row)
        Task { await window.startImport(issue) }
    }
}

/// The machine has no Jira site: where to add one.
struct JiraNotSetUpCard: View {
    @Environment(IslandState.self) private var island
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "link").font(.system(size: 12.5)).foregroundStyle(.secondary)
                Text("Jira isn't connected").font(.system(size: 12.5, weight: .semibold))
            }
            Text("Add a site in Settings → Integrations → Jira; the Harness keeps its token and reads it. Your issues, what is taken in and each ticket's issue show here.")
                .font(.system(size: 12)).foregroundStyle(GitInk.strong).fixedSize(horizontal: false, vertical: true)
            Button("Open Settings → Integrations → Jira") { island.openSettings(at: .machineJira) }
                .buttonStyle(InspectorButtonStyle(tone: .grey, height: 24))
        }
        .inspectorCard(padding: EdgeInsets(top: 14, leading: 14, bottom: 14, trailing: 14))
        .frame(maxWidth: 420, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
