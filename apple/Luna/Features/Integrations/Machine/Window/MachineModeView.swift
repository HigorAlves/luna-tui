import SwiftUI
import LunaDesign

// The window's Machine mode (Labs: Machine mode). Only these names are
// `AgentsView`'s. The detail draws the list and its inspector together, so one
// set of keys is around both.

#if APPSTORE
struct MachineSidebar: View {
    var body: some View { Spacer(minLength: 0) }
}

struct MachineModeView: View {
    var body: some View { Spacer(minLength: 0) }
}
#else
import LunaMachine
import BuddyEngine

/// The sidebar's column, under the mode switch: find, the views with what waits
/// in each, and the machine at the foot. The repositories are the Repositories view's.
struct MachineSidebar: View {
    @Environment(MachineWindow.self) private var shared
    @Environment(MachineConnection.self) private var connection
    private let given: MachineWindow?
    /// Where the machine is, for the foot; a test's own.
    var address: String?

    /// A test hands in its own window; Luna reads the shared one.
    init(window: MachineWindow? = nil, address: String? = nil) {
        given = window
        self.address = address
    }

    var window: MachineWindow { given ?? shared }

    var body: some View {
        @Bindable var window = window
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                header("Views")
                ForEach(MachineView.allCases) { view in row(view) }
            }
            .padding(.horizontal, 10).padding(.bottom, 6)
        }
        .scrollIndicators(.never)
        .safeAreaInset(edge: .top, spacing: 0) {
            SidebarSearchField(text: $window.query, prompt: window.view.find ?? "Nothing to find here", keycap: window.view.find == nil ? nil : "/", focusAsk: window.searchAsks)
                .disabled(window.view.find == nil).opacity(window.view.find == nil ? 0.5 : 1)
                .padding(.horizontal, 10).padding(.top, 4).padding(.bottom, 2)
        }
        .safeAreaInset(edge: .bottom) {
            MachineOpsFoot(status: window.ops.away.map { .down($0) } ?? window.ops.status, address: address ?? connection.address)
        }
    }

    private func row(_ view: MachineView) -> some View {
        let on = window.view == view, count = view == .running ? window.runningCount : window.ops.count(view) ?? 0, amber = window.ops.waits(view) && !on
        return ThemedSidebarRow(selected: on, horizontal: 10, vertical: 6, action: { window.view = view }) {
            HStack(spacing: 8) {
                Image(systemName: view.symbol).font(.system(size: 13)).frame(width: 16)
                Text(view.title).font(.system(size: 13, weight: on ? .semibold : .regular))
                Spacer(minLength: 4)
                if count > 0 {
                    Text("\(count)").font(.system(size: 11, weight: amber ? .semibold : .regular)).monospacedDigit()
                        .foregroundStyle(amber ? InspectorInk.approval : SidebarRowStyle.subtitle(selected: on))
                }
            }
        }
    }

    private func header(_ title: String) -> some View {
        Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            .padding(.horizontal, 10).padding(.top, 10).padding(.bottom, 2)
            .accessibilityAddTraits(.isHeader)
    }
}

/// The sidebar's foot: the machine, and whether it is heard.
struct MachineOpsFoot: View {
    let status: MachineConnection.Status
    let address: String

    nonisolated static func words(_ status: MachineConnection.Status) -> String {
        switch status {
        case .live: "Harness · live"
        case .connecting: "Harness · connecting"
        case .off: "Harness · off"
        case .down: "Harness · not reachable"
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(status == .live ? InspectorInk.added : InspectorInk.approval).frame(width: 7, height: 7).accessibilityHidden(true)
            Text(Self.words(status)).fixedSize()
            Spacer(minLength: 4)
            Text(verbatim: address).lineLimit(1).truncationMode(.middle).font(.system(size: 11, design: .monospaced)).foregroundStyle(.tertiary)
        }
        .font(.system(size: 11)).foregroundStyle(.secondary)
        .padding(.horizontal, 18).padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .help("What the mode shows is read from the Harness at \(address) as it changes")
    }
}

/// The detail: the band and what is picked's list, its inspector beside it, the keys at the foot.
struct MachineModeView: View {
    static let inspectorWidth: CGFloat = 400
    /// Beside a list: the window at its narrowest keeps 440 of it.
    @Environment(MachineWindow.self) private var shared
    @Environment(MachineConnection.self) private var connection
    @Environment(BoardNavigator.self) private var nav
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let given: MachineWindow?

    /// A test hands in its own window; Luna reads the shared one.
    init(window: MachineWindow? = nil) { given = window }

    var window: MachineWindow { given ?? shared }

    var body: some View {
        HarnessGate(subject: .init(name: "Harness mode"), isSetUp: connection.isSetUp) { views }
    }

    private var views: some View {
        @Bindable var window = window
        let inspects = Self.inspects(window)
        return HStack(spacing: 0) {
            VStack(spacing: 0) {
                MachineBand(window: window)
                Group {
                    switch window.view {
                    case .floor: FloorView(window: window)
                    case .running: RunningView(window: window)
                    case .backlog: BacklogView(window: window)
                    case .tickets: MachineTicketsView(window: window)
                    case .compliance: ComplianceView(window: window)
                    case .economy: EconomyView(window: window)
                    case .repos: ReposView(window: window)
                    case .design: DesignReportView(window: window)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .transition(.opacity)
                if let said = window.said {
                    Text(said).font(.system(size: 11.5)).foregroundStyle(GitInk.strong).lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.vertical, 6)
                        .accessibilityAddTraits(.updatesFrequently)
                }
                KeyFooter(desk: window.desk)
            }
            .frame(minWidth: 0, maxWidth: .infinity)
            if inspects {
                inspector
                    .frame(width: Self.inspectorWidth).frame(maxHeight: .infinity, alignment: .top)
                    .background(SettingsTheme.page)
                    .overlay(alignment: .leading) { Rectangle().fill(WindowChrome.hairline).frame(width: 1) }
                    .transition(.move(edge: .trailing))
            }
        }
        .animation(Motion.fade(reduceMotion), value: window.view)
        .animation(Motion.select(reduceMotion), value: inspects)
        .surfaceKeys(window.desk, window.source)
        .onAppear { window.appear() }
        .onDisappear { window.disappear() }
        .onChange(of: nav.machineAsks) { _, _ in window.asked() }
        .sheet(item: $window.sheet) { MachineSheetView(window: window, sheet: $0) }
    }

    static func inspects(_ w: MachineWindow) -> Bool {
        switch w.view {
        case .floor: w.floorPick != nil
        case .running: w.runningPick != nil
        case .backlog: w.item != nil
        case .tickets: w.ticket != nil
        case .compliance: w.draft != nil
        case .economy: w.row != nil
        case .repos: w.repo != nil
        case .design: false
        }
    }

    @ViewBuilder private var inspector: some View {
        switch window.view {
        case .floor: if let pick = window.floorPick { FloorRepoInspector(window: window, pick: pick) }
        case .running: if let row = window.runningPick { RunningInspector(window: window, row: row).id(row.id) }
        case .backlog: if let item = window.item { BacklogInspector(window: window, item: item) }
        case .tickets: if let ticket = window.ticket { MachineTicketInspector(window: window, ticket: ticket).id(ticket.key) }
        case .compliance: if let draft = window.draft { ComplianceInspector(window: window, draft: draft).id(draft.id) }
        case .economy: if let row = window.row { EconomyInspector(window: window, row: row) }
        case .repos: if let repo = window.repo { RepoInspector(window: window, health: repo).id(repo.id) }
        case .design: EmptyView()
        }
    }
}

/// The band: the view, one line of what it holds, its own controls, Refresh.
struct MachineBand: View {
    let window: MachineWindow
    @State private var picking = false
    @State private var writing = false

    var body: some View {
        let key = window.desk.shown.rows.first { $0.label.hasPrefix("read ") }
        WindowBand {
            VStack(alignment: .leading, spacing: 1) {
                Text(window.view.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Text(window.summary).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
        } trailing: {
            switch window.view {
            case .economy:
                OpsRangeControl(window: window)
                repoChip
            case .compliance: draftChip
            case .design:
                Button("Read a design…") { window.sheet = .job(.init(kind: .designSpec, repo: window.repos.first)) }
                    .buttonStyle(InspectorButtonStyle(tone: window.report == nil ? .primary : .grey)).disabled(window.ops.offline != nil)
                    .help(window.ops.offline.map { "Off: \($0)" } ?? "A spec from a Figma link, or an audit of a QA target")
            case .floor: OpsRangeControl(window: window)
            case .running, .backlog, .tickets, .repos: EmptyView()
            }
            ComposerChip(open: false, help: window.ops.offline.map { "Off: \($0)" } ?? "Read it again now", chevron: false,
                         action: { if let key { window.desk.fire(key) } else { window.ops.refresh(view: window.view) } }) {
                HStack(spacing: 5) {
                    Label("Refresh", systemImage: "arrow.triangle.2.circlepath")
                    if let key { InspectorKeycap(keys: key.keycap) }
                }
            }
            .disabled(window.ops.offline != nil)
        }
    }

    private var repoChip: some View {
        ComposerChip(open: picking, help: "Whose economy", action: { picking.toggle() }) {
            Text(window.ops.economyRepo?.label ?? "Repository")
        }
        .popover(isPresented: $picking, arrowEdge: .bottom) {
            PopoverList(title: "Repository", rows: window.repos.map { PopoverListRow(id: $0.raw, title: $0.label) }, chosen: window.ops.economyRepo?.raw,
                        empty: "The Harness knows no repository.", width: 260,
                        onPick: { window.ops.showEconomy(OpsRepo($0)); picking = false }) { EmptyView() }
        }
    }

    private var draftChip: some View {
        ComposerChip(open: writing, help: "Have the Harness write one", action: { writing.toggle() }) { Text("Write a draft") }
            .popover(isPresented: $writing, arrowEdge: .bottom) {
                PopoverList(title: "Write a draft", rows: MachineJobForm.compliance.map { PopoverListRow(id: $0.rawValue, title: $0.title + "…", off: window.ops.offline) },
                            chosen: nil, width: 260,
                            onPick: { id in
                                writing = false
                                if let kind = MachineJobForm.compliance.first(where: { $0.rawValue == id }) { window.sheet = .job(.init(kind: kind, repo: window.repos.first)) }
                            }) { EmptyView() }
            }
    }
}

extension MachineWindow {
    /// Why the view's own part wasn't read.
    private var problem: String? {
        switch view {
        case .floor, .running: ops.floor.problem
        case .backlog: ops.backlog.problem
        case .tickets: ops.tickets.problem
        case .compliance: ops.drafts.problem
        case .economy: ops.economy.problem
        case .repos: ops.repos.problem
        case .design: nil
        }
    }

    /// "4 tickets · 2 waiting on you": the band's one line. Zero is left out.
    var summary: String {
        func words(_ parts: [String?], else none: String) -> String {
            let said = parts.compactMap { $0 }
            return said.isEmpty ? none : said.joined(separator: " · ")
        }
        func n(_ count: Int, _ text: (Int) -> String) -> String? { count > 0 ? text(count) : nil }
        let none = ops.offline != nil ? "Nothing read yet" : problem == nil ? "Reading…" : "Not read"
        switch view {
        case .floor:
            guard let floor = ops.floor.value else { return none }
            return words([floorPick?.name ?? "Every repository", floor.health?.pool?.line, n(ops.count(.floor) ?? 0) { "\(OpsText.count($0, "base image")) waiting on you" }], else: none)
        case .running:
            return words([n(runningCount) { "\($0) running" }, ops.floor.value?.health?.pool?.line], else: "Nothing runs")
        case .backlog:
            guard let items = ops.backlog.value else { return none }
            return words([n(items.count) { OpsText.count($0, "item") }, n(items.filter(\.stale).count) { "\($0) stale" }, n(items.filter { !$0.isSchedulable }.count) { "\($0) waiting for something" }, items.isEmpty ? nil : "by the Harness's score"], else: "Empty")
        case .tickets:
            guard let tickets = ops.tickets.value else { return none }
            return words([n(tickets.count) { OpsText.count($0, "ticket") }, n(ops.count(.tickets) ?? 0) { "\($0) waiting on you" }, n(tickets.filter { !$0.overdue.isEmpty }.count) { "\($0) overdue" }], else: "Empty")
        case .compliance:
            guard let drafts = ops.drafts.value else { return none }
            return words([n(drafts.count) { OpsText.count($0, "draft") }, n(ops.count(.compliance) ?? 0) { "\($0) waiting on you" }, n(ops.jobs.filter { MachineJobForm.compliance.contains($0.kind) && !$0.isOver }.count) { "\($0) being written" }], else: "Empty")
        case .economy:
            if ops.economyOff { return "Off on this Harness" }
            guard let economy = ops.economy.value else { return ops.economyRepo == nil ? "Pick a repository" : none }
            return words([n(economy.facts.count) { OpsText.count($0, "fact") }, n(economy.tools.values.map(\.proposal.count).reduce(0, +)) { "\($0) proposed for the mask" }, economy.cost.overheadLine], else: "Empty")
        case .repos:
            guard let repos = ops.repos.value else { return none }
            return words([n(repos.count) { $0 == 1 ? "1 repository" : "\($0) repositories" }, n(ops.count(.floor) ?? 0) { "\($0) waiting on you" }, n(repos.filter(\.failed).count) { "\($0) with a failed build" }], else: "None yet")
        case .design:
            return words([n(ops.reports.count) { OpsText.count($0, "report") }, n(ops.jobs.filter { [.designSpec, .designAudit].contains($0.kind) && !$0.isOver }.count) { "\($0) being read" }], else: "Nothing asked yet")
        }
    }
}
#endif

/// The inspector's column beside the mode: the mode draws its own.
struct MachineModeInspector: View {
    var body: some View { EmptyView() }
}
