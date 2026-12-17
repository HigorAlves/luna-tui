import LunaMachine
import LunaDesign
import SwiftUI

/// The Inbox pane's shape, from the Inbox Wide Pane Study's Option 1: one decision column (780 pt, up to 880 on a very wide pane)
/// with a 300 pt context rail beside it, the two centred in the pane so no side is left empty. Below 1100 pt of pane the rail drops
/// under the column. Pure.
enum InboxPaneLayout {
    nonisolated static let column: CGFloat = 780
    nonisolated static let wideColumn: CGFloat = 880
    nonisolated static let rail: CGFloat = 300
    nonisolated static let gutter: CGFloat = 24
    /// From this pane width the rail sits beside the column.
    nonisolated static let railBeside: CGFloat = 1100

    /// The list's width in a stream `available` wide: the room the pane leaves, between 460 and 720 pt; nil while the pane has no room
    /// (the list alone).
    nonisolated static func list(available: CGFloat, paneMinimum: CGFloat = 380) -> CGFloat? {
        guard available >= 460 + paneMinimum else { return nil }
        return min(720, max(460, available - paneMinimum))
    }

    nonisolated static func railBeside(_ pane: CGFloat) -> Bool { pane >= railBeside }

    /// The decision column's width: 880 once the pane holds it with the rail and its margins, else 780, else what the pane has.
    nonisolated static func columnWidth(_ pane: CGFloat) -> CGFloat {
        let margins = 2 * gutter
        if railBeside(pane) {
            return pane - margins - rail - gutter >= wideColumn ? wideColumn : min(column, pane - margins - rail - gutter)
        }
        return min(column, pane - margins)
    }
}

/// The five layers of what the Inbox picked: the decision (what it is, why it is here, the verbs once), what each verb does, the
/// facts that matter, the evidence, and the context rail (properties and a quiet Activity), after the study.
struct InboxPaneView: View {
    /// A reference is a plain string, never a number formatted for the locale.
    nonisolated static func shipLine(_ pr: BoardPullRequest) -> String {
        let number = String(pr.number)
        let checks = pr.checks == .failing ? " · checks failing" : pr.checks == .passing ? " · checks passing" : ""
        return "Pull request #" + number + checks
    }
    let row: InboxMachine.Row
    let layers: InboxMachine.Layers
    let title: String
    let tile: AnyView
    /// The verbs, drawn once here (the row's own are hidden while the pane shows).
    let verbs: AnyView
    /// A held request's question or approval, answered in place.
    var answer: AnyView? = nil
    let task: BoardTask?
    let pull: GitPull?
    let width: CGFloat
    let now: Date
    let onOpenTicket: () -> Void
    @State private var workspace: TicketWorkspace?
    @Environment(BoardStore.self) private var store
    @State private var briefOpen = false

    init(row: InboxMachine.Row, layers: InboxMachine.Layers, title: String, tile: AnyView, verbs: AnyView, answer: AnyView? = nil,
         task: BoardTask?, source: (any MachineTicketsSource)?, pull: GitPull?, width: CGFloat, now: Date, onOpenTicket: @escaping () -> Void,
         boardStore: BoardStore = .shared, runs: RunController = .shared) {
        self.row = row; self.layers = layers; self.title = title; self.tile = tile; self.verbs = verbs; self.answer = answer
        self.task = task; self.pull = pull; self.width = width; self.now = now; self.onOpenTicket = onOpenTicket
        let makes = task != nil && source != nil
        _workspace = State(initialValue: makes ? TicketWorkspace(id: task!.id, source: source!, verbs: TicketVerbs(source: source!, store: { boardStore }, here: { runs.here(on: $0) })) : nil)
    }

    private var beside: Bool { InboxPaneLayout.railBeside(width) }
    private var column: CGFloat { InboxPaneLayout.columnWidth(width) }

    var body: some View {
        ScrollView {
            Group {
                if beside {
                    HStack(alignment: .top, spacing: InboxPaneLayout.gutter) {
                        main.frame(width: column, alignment: .leading)
                        rail.frame(width: InboxPaneLayout.rail, alignment: .leading)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 22) { main; rail }.frame(width: column, alignment: .leading)
                }
            }
            .padding(.vertical, 20)
            .frame(maxWidth: .infinity)
        }
        .onAppear { workspace?.load(); workspace?.loadTimeline() }
        .onDisappear { workspace?.close() }
        .onChange(of: workspace?.ticket?.seq) { _, _ in workspace?.load(); workspace?.loadTimeline() }
    }

    // MARK: - The column

    private var main: some View {
        VStack(alignment: .leading, spacing: 18) {
            decision
            if !layers.consequences.isEmpty { consequences }
            if !layers.facts.isEmpty { facts }
            evidence
            brief
        }
    }

    /// 1. What this is, why it is here, the verbs.
    private var decision: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(layers.eyebrow.uppercased()).font(.system(size: 10.5, weight: .bold)).tracking(0.5).foregroundStyle(SettingsTheme.accent)
            HStack(alignment: .top, spacing: 10) {
                tile
                Text(title).font(.system(size: 17, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
            }
            Text(layers.status).font(.system(size: 12.5)).foregroundStyle(row.overdue ? InspectorInk.removed : Color.secondary)
            verbs
        }
    }

    /// 2. One sentence for each verb: what happens if you act.
    private var consequences: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(layers.consequences, id: \.verb) { c in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(c.verb).font(.system(size: 12, weight: .semibold)).frame(width: 92, alignment: .leading)
                    Text(c.text).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    /// 3. The few facts that matter, with colour only where it means something.
    private var facts: some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(Array(layers.facts.enumerated()), id: \.offset) { i, f in
                if i > 0 { Rectangle().fill(WindowChrome.hairline).frame(width: 1).padding(.vertical, 2) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(f.label).font(.system(size: 10.5)).foregroundStyle(.secondary)
                    Text(f.value).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Self.ink(f.tone)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 12).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.vertical, 10)
        .background(WindowChrome.raised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.07)))
    }

    private static func ink(_ tone: InboxMachine.Layers.Fact.Tone) -> Color {
        switch tone {
        case .plain: .primary
        case .good: InspectorInk.added
        case .warn: InspectorInk.approval
        case .bad: InspectorInk.removed
        }
    }

    // MARK: 4. The evidence

    @ViewBuilder private var evidence: some View {
        switch row {
        case .local:
            if let answer { answer }
        case .machine(let item):
            switch item.kind {
            case .pr: if let pull { pullEvidence(pull) }
            case .ticket, .budget, .jira, .unknown: ticketEvidence(item)
            default: EmptyView()
            }
        }
    }

    @ViewBuilder private func ticketEvidence(_ item: MachineInbox.Item) -> some View {
        if item.split == .failed || item.split == .stale || item.kind == .budget {
            TicketBlock(title: item.split == .failed ? "What it said" : "Why") { TicketText(InboxMachineView.details(item, now: now)) }
        }
        if let ticket = workspace?.ticket, let plan = PlanPage(ticket, workspace?.detail), item.split == .approve, plan.brief != nil || !plan.steps.isEmpty {
            TicketBlock(title: "The plan", count: plan.steps.isEmpty ? nil : "\(plan.steps.count) steps") {
                VStack(alignment: .leading, spacing: 8) {
                    if let brief = plan.brief { TicketText(brief) }
                    ForEach(Array(plan.steps.prefix(5).enumerated()), id: \.offset) { i, step in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("\(i + 1)").font(.system(size: 11)).foregroundStyle(.tertiary).monospacedDigit().frame(width: 14, alignment: .trailing)
                            Text(step.text).font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 6)
                            if let n = step.lines { Text("~\(n) lines").font(.system(size: 11)).foregroundStyle(.secondary) }
                        }
                    }
                    if plan.steps.count > 5 { Text("And \(plan.steps.count - 5) more in the ticket").font(.system(size: 11.5)).foregroundStyle(.secondary) }
                    if !plan.flags.isEmpty {
                        ForEach(plan.flags, id: \.self) { flag in
                            Label(flag, systemImage: "flag.fill").font(.system(size: 12)).foregroundStyle(InspectorInk.approval).labelStyle(.titleAndIcon)
                        }
                    }
                }
                .inspectorCard()
            }
        }
        if let pr = task?.pullRequest, item.split == .approve, workspace?.ticket?.state == "awaiting_ship" {
            TicketBlock(title: "What ships") { TicketText(Self.shipLine(pr)) }
        }
    }

    /// A pull request's own evidence: its checks, the review and merge state in GitHub's words, then its threads and files.
    @ViewBuilder private func pullEvidence(_ p: GitPull) -> some View {
        let checks = GitInbox.checksCard(p.checks), review = GitInbox.reviewCard(p), merge = GitInbox.mergeCard(p)
        TicketBlock(title: "Checks", count: checks.tally) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) { GitCheckGlyph(state: p.checks.state); Text(checks.title).font(.system(size: 12.5, weight: .semibold)) }
                if !p.checks.all.isEmpty {
                    WrapLayout(spacing: 12) {
                        ForEach(p.checks.all.sorted { ($0.verdict == .failed ? 0 : 1) < ($1.verdict == .failed ? 0 : 1) }, id: \.name) { c in
                            HStack(spacing: 3) {
                                Image(systemName: c.verdict == .passed ? "checkmark" : c.verdict == .failed ? "xmark" : "circle.dashed").font(.system(size: 8.5, weight: .bold))
                                Text(c.name).lineLimit(1)
                            }
                            .foregroundStyle(c.verdict == .failed ? InspectorInk.removed : c.verdict == .pending ? InspectorInk.working : GitInk.strong)
                        }
                    }
                    .font(.system(size: 11.5)).padding(.leading, 24)
                }
            }
            .inspectorCard()
        }
        TicketBlock(title: "Review and merge") {
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(review.title).font(.system(size: 12.5, weight: .semibold))
                    Text(review.detail).font(.system(size: 12)).foregroundStyle(GitInk.strong).fixedSize(horizontal: false, vertical: true)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(merge.title + (merge.githubSays ? " · GitHub says" : "")).font(.system(size: 12.5, weight: .semibold))
                    Text(merge.detail).font(.system(size: 12)).foregroundStyle(GitInk.strong).fixedSize(horizontal: false, vertical: true)
                }
            }
            .inspectorCard()
        }
        #if !APPSTORE
        GitPullDetailSection(pull: p).id(p.id)
        #endif
    }

    /// The brief, folded under the evidence; its edit controls are the ticket's, shown once it is opened.
    @ViewBuilder private var brief: some View {
        if let task, let ticket = workspace?.ticket {
            VStack(alignment: .leading, spacing: 8) {
                Button { briefOpen.toggle() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: briefOpen ? "chevron.down" : "chevron.right").font(.system(size: 9, weight: .semibold))
                        Text(InboxPaneView.briefLine(ticket, task: task))
                    }
                    .font(.system(size: 12)).foregroundStyle(.secondary).contentShape(.rect)
                }
                .buttonStyle(.plain)
                if briefOpen { TaskBodySections(ticket: ticket, detail: workspace?.detail, task: task, store: store, readOnly: workspace?.source.refusal != nil) }
            }
        }
    }

    nonisolated static func briefLine(_ ticket: MachineTicket, task: BoardTask) -> String {
        let n = ticket.criteriaTotal
        return "Brief" + (n > 0 ? " · \(n) criteri\(n == 1 ? "on" : "a")" : "")
    }

    // MARK: - The rail

    private var rail: some View {
        VStack(alignment: .leading, spacing: 14) {
            railCard("Properties") { properties }
            if workspace != nil { railCard("Activity") { activity } }
        }
    }

    private func railCard<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            content()
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(WindowChrome.raised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.07)))
    }

    @ViewBuilder private var properties: some View {
        if let task, let ticket = workspace?.ticket {
            property("Stage", TaskPropertiesRail.stage(task, ticket))
            property("Priority", TaskWords.priorityLine(task))
            if let m = task.estimateMinutes { property("Estimate", BoardLogic.duration(minutes: m)) }
            if !task.labels.isEmpty { property("Labels", task.labels.joined(separator: ", ")) }
            property("Kind", TaskChipsRow.kind(task, ticket) ?? "Task")
            if let type = TaskChipsRow.type(ticket) { property("Type", type) }
        } else if let pull {
            property("Repository", pull.pr.repository)
            property("Author", pull.pr.author)
            if !pull.pr.branch.isEmpty { property("Branch", pull.pr.branch) }
            if !pull.pr.base.isEmpty { property("Into", pull.pr.base) }
        } else if case .machine(let item) = row {
            property("Kind", InboxMachine.pill(item.split))
            if let at = item.since { property("Since", at.formatted(date: .abbreviated, time: .shortened)) }
        } else if case .local(let item) = row {
            property("Ticket", item.ticket)
        }
        Button("Open", action: onOpenTicket).buttonStyle(.plain).font(.system(size: 11.5)).foregroundStyle(SettingsTheme.accent)
            .help("Open it where it is handled").hidden(task == nil && pull == nil)
    }

    private func property(_ key: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(key).font(.system(size: 11.5)).foregroundStyle(.secondary).frame(width: 78, alignment: .leading)
            Text(value).font(.system(size: 12)).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Three lines; a read that failed or came back empty is one small line of its own, never the error's text.
    @ViewBuilder private var activity: some View {
        if let timeline = workspace?.journey, workspace?.timelineProblem == nil {
            let entries = Array(TaskActivityList.entries(timeline).prefix(3))
            if entries.isEmpty { quiet("No activity yet.") } else {
                ForEach(entries) { e in
                    HStack(alignment: .top, spacing: 8) {
                        TaskAvatar(actor: e.actor, size: 16)
                        Text(e.text).font(.system(size: 11.5)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        Text(TaskTimes.hour(e.at) ?? "").font(.system(size: 10.5)).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
            }
        } else if workspace?.timelineProblem != nil {
            quiet("Activity isn't available right now.")
        } else {
            quiet("Reading…")
        }
    }

    private func quiet(_ text: String) -> some View { Text(text).font(.system(size: 11.5)).foregroundStyle(.tertiary) }
}

private extension View {
    func hidden(_ yes: Bool) -> some View { opacity(yes ? 0 : 1).allowsHitTesting(!yes) }
}
