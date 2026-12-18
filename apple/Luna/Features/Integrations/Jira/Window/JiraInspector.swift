import SwiftUI
import LunaDesign
import AppKit

/// The picked issue beside the list, 400 pt as the study draws it: its type
/// and key, Open in Jira, the title, the status with priority and due (23:59
/// in the account's zone); the ticket that carries it (its stage, what Luna
/// the next move the mapping will make, the branch); the description with its
/// acceptance criteria; and
/// Unlink (or Import… and Link to a ticket…) with Comment in Jira at the foot.
struct JiraInspector: View {
    let row: JiraIssueItem
    let now: Date
    var onOpenTicket: (UUID) -> Void = { _ in }
    @Environment(JiraWindow.self) private var window
    @Environment(JiraStore.self) private var jira
    @Environment(BoardStore.self) private var boardStore
    @State private var linking = false
    @State private var linkQuery = ""
    @State private var failure: String?
    /// "Show earlier" was pressed for this pick.
    @State private var allComments = false

    static let width: CGFloat = 400

    var body: some View {
        let issue = window.issue(for: row)
        let task = row.ticket.flatMap { boardStore.task($0.id) }
        let projectId = task?.projectId ?? jira.project(forJiraKey: issue.projectKey)
        let settings = projectId.map { jira.settings(for: $0) } ?? JiraProjectSettings()
        VStack(alignment: .leading, spacing: 10) {
            header(issue)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if let task, let tag = row.ticket { ticketCard(task, tag: tag, issue: issue, settings: settings) }
                    description(issue)
                    comments(issue)
                }
            }
            .scrollIndicators(.never)
            buttons(issue, task: task)
        }
        .padding(.horizontal, 14).padding(.vertical, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: row.id) {
            allComments = false
            await window.loadDetail(row.id)
        }
        .alert("Jira", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK") { failure = nil }
        } message: { Text(failure ?? "") }
    }

    // MARK: Header

    private func header(_ issue: JiraIssue) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                JiraTypeTile(type: issue.issueType, size: 14)
                Text((issue.issueType ?? "Issue") + " ·")
                Text(issue.key).font(.system(size: 11.5, design: .monospaced)).textSelection(.enabled)
                if let site = window.siteTag(of: issue) { JiraSiteTag(name: site) }
                Spacer(minLength: 4)
                Button { open(issue.url) } label: {
                    HStack(spacing: 3) {
                        Text("Open in Jira")
                        Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .semibold))
                    }
                    .foregroundStyle(SettingsTheme.accent)
                }
                .buttonStyle(.plain)
                .help(issue.url)
            }
            .font(.system(size: 11.5)).foregroundStyle(.secondary)
            Text(issue.summary).font(.system(size: 15, weight: .semibold)).lineSpacing(1)
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                .padding(.top, 2)
            HStack(spacing: 6) {
                Button { window.moving = issue } label: {
                    HStack(spacing: 3) {
                        JiraLozengeView(status: issue.status, category: issue.statusCategory)
                        Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
                .disabled((sendOff ?? issue.off["transition"]) != nil)
                .help((sendOff ?? issue.off["transition"]).map(JiraMachineWords.off) ?? "Move it in Jira…")
                .accessibilityLabel("Move in Jira, from \(issue.status ?? "no status")")
                Text(JiraInbox.dueLine(priority: issue.priority, dueAt: issue.dueAt, now: now, timeZone: window.timeZone(of: issue),
                                       city: JiraInbox.city(window.account(of: issue)?.timeZone)))
                    .font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(.top, 4)
        }
    }

    // MARK: The ticket

    private func ticketCard(_ task: BoardTask, tag: JiraTicketTag, issue: JiraIssue, settings: JiraProjectSettings) -> some View {
        let next = JiraInbox.nextStep(stage: tag.stage, issueStatus: issue.status, settings: settings)
        let branch = JiraInbox.branch(ticket: task, issue: issue, settings: settings)
        return VStack(alignment: .leading, spacing: 6) {
            Button { onOpenTicket(tag.id) } label: {
                HStack(spacing: 8) {
                    Image(systemName: "rectangle.split.3x1").font(.system(size: 12.5)).foregroundStyle(SettingsTheme.accent).frame(width: 14)
                    Text(tag.label + " · " + tag.stage.name).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                    Spacer(minLength: 4)
                    Text("Open ticket").font(.system(size: 11.5)).foregroundStyle(SettingsTheme.accent)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help("The board's ticket for this issue: \(task.title)")
            if let next {
                HStack(spacing: 6) {
                    Image(systemName: "circle").font(.system(size: 8, weight: .semibold)).frame(width: 10)
                    Text(next).lineLimit(1).truncationMode(.tail)
                }
                .font(.system(size: 11.5)).foregroundStyle(GitInk.faint)
                .padding(.leading, 22)
                .help("The next move the project's mapping makes in Jira")
            }
            if let branch {
                HStack(spacing: 4) {
                    Text("Branch")
                    Text(branch).font(.system(size: 11, design: .monospaced)).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    if branch.contains(issue.key) { Text("· Jira files the PR under the issue").lineLimit(1) }
                }
                .font(.system(size: 11)).foregroundStyle(.secondary)
                .padding(.leading, 22)
                .help(task.branch == nil ? "The branch the project's pattern names for it, once a run makes one" : "The branch the ticket works on")
            }
        }
        .inspectorCard()
    }

    // MARK: Description

    @ViewBuilder private func description(_ issue: JiraIssue) -> some View {
        let criteria = JiraInbox.criteria(issue.description)
        if !criteria.body.isEmpty || !criteria.checks.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Description").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                if !criteria.body.isEmpty {
                    // Parsed for this pass, never cached: issue text is held only while shown.
                    MarkdownView(text: criteria.body, baseSize: 12, tint: .primary, lineSpacing: 2,
                                 codeFill: Color.primary.opacity(0.07), streaming: true)
                        .textSelection(.enabled)
                }
                if let line = criteria.line {
                    Text(line).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).padding(.top, 2)
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(criteria.checks.enumerated()), id: \.offset) { _, c in
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Image(systemName: c.done ? "checkmark.square.fill" : "square")
                                    .font(.system(size: 11))
                                    .foregroundStyle(c.done ? InspectorInk.added : Color.secondary)
                                Text(c.text).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .font(.system(size: 12)).foregroundStyle(GitInk.strong)
                }
            }
            .inspectorCard()
        } else if let failure = window.detailFailure, failure.id == row.id {
            Text("Couldn't read the issue: \(failure.words)").font(.system(size: 11.5)).foregroundStyle(.secondary).padding(.horizontal, 2)
        } else if row.ticket != nil, window.detail?.id != row.id {
            Text("Reading the issue from Jira…").font(.system(size: 11.5)).foregroundStyle(.secondary).padding(.horizontal, 2)
        }
    }

    // MARK: Comments

    /// The issue's comments as Jira holds them, the latest few first shown;
    /// read with the issue when it is picked, never kept.
    @ViewBuilder private func comments(_ issue: JiraIssue) -> some View {
        if let title = JiraInbox.commentsTitle(issue.comments.count) {
            let list = JiraInbox.comments(issue.comments, showAll: allComments)
            let me = window.account(of: issue)?.accountId
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                    Spacer()
                    if list.earlier > 0 {
                        Button("Show \(list.earlier) earlier") { allComments = true }
                            .buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(SettingsTheme.accent)
                    }
                }
                .padding(.horizontal, 2).padding(.top, 4)
                ForEach(Array(list.shown.enumerated()), id: \.offset) { _, c in
                    JiraCommentCard(comment: c, mine: JiraInbox.isMine(c, accountId: me))
                }
            }
        }
    }

    // MARK: Buttons

    /// Why it isn't imported from here: what the machine says of it.
    private func importOff(_ issue: JiraIssue) -> String? { (sendOff ?? issue.off["import"]).map(JiraMachineWords.off) }

    private func buttons(_ issue: JiraIssue, task: BoardTask?) -> some View {
        let unlink = JiraUnlink.of(task)
        return HStack(spacing: 6) {
            switch unlink {
            case .none:
                Button(JiraImportWords.button) { Task { await window.startImport(issue) } }
                    .buttonStyle(InspectorButtonStyle(tone: .primary, height: 30))
                    .fixedSize()
                    .disabled(importOff(issue) != nil)
                    .help(importOff(issue) ?? JiraImportWords.help)
                Button { linking = true } label: { Text(unlink.title).lineLimit(1) }
                    .buttonStyle(InspectorButtonStyle(tone: .grey, height: 30, fullWidth: true))
                    .disabled(sendOff != nil)
                    .help(sendOff.map(JiraMachineWords.off) ?? unlink.help)
                    .popover(isPresented: $linking, arrowEdge: .top) { linkList(issue) }
            case .unlink:
                Button(unlink.title) {
                    guard let task else { return }
                    runMachine { try await $0.unlink(ticket: task.id) }
                }
                    .disabled(sendOff != nil)
                    .buttonStyle(InspectorButtonStyle(tone: .grey, height: 30, fullWidth: true))
                    .help(unlink.help)
            case .branchMade:
                Button(unlink.title) {}
                    .buttonStyle(InspectorButtonStyle(tone: .plain, height: 30, fullWidth: true, ink: GitInk.faint))
                    .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .allowsHitTesting(true)
                    .help(unlink.help)
                    .accessibilityHint(unlink.help)
            }
            Button { window.commenting = issue } label: { Text("Comment in Jira…").lineLimit(1) }
                .buttonStyle(InspectorButtonStyle(tone: .grey, height: 30, fullWidth: true))
                .disabled(!jira.isSetUp || (sendOff ?? issue.off["comment"]) != nil)
                .help((sendOff ?? issue.off["comment"]).map(JiraMachineWords.off) ?? "Write on the issue in Jira; sent only when you press Comment")
        }
    }

    /// Why nothing can be sent now; nil when it can.
    private var sendOff: String? { window.offline }

    /// The open tickets with no issue yet, to link this one to.
    private func linkList(_ issue: JiraIssue) -> some View {
        let board = boardStore.board
        let q = linkQuery.trimmingCharacters(in: .whitespaces)
        let open = board.tasks.filter { !$0.isDone && $0.jira == nil }
            .filter { q.isEmpty || $0.title.localizedCaseInsensitiveContains(q) || (board.displayId(of: $0) ?? "").localizedCaseInsensitiveContains(q) }
            .prefix(40)
        return PopoverList(title: "Link \(issue.key) to a ticket",
                           rows: open.map { t in PopoverListRow(id: t.id.uuidString, title: t.title,
                                                                detail: [board.displayId(of: t), BoardLogic.stage(of: t).name]
                                                                    .compactMap { $0 }.joined(separator: " · ")) },
                           chosen: nil, search: $linkQuery, searchPrompt: "Find a ticket", empty: "No open ticket without an issue.",
                           width: 320,
                           onPick: { id in
                               linking = false
                               guard let uuid = UUID(uuidString: id) else { return }
                               if let ref = issue.ref { runMachine { try await $0.link(ref, ticket: uuid) } }
                           }) { EmptyView() }
    }

    /// A link or unlink on the machine; the board hears of it from there.
    private func runMachine(_ action: @escaping (any JiraMachine) async throws -> Void) {
        guard let machine = jira.machine, !HookServer.isTestHost else { return }
        Task { do { try await action(machine) } catch { failure = JiraMachineWords.words(error) } }
    }

    private func open(_ url: String) {
        guard let u = URL(string: url), !HookServer.isTestHost else { return }
        NSWorkspace.shared.open(u)
    }
}

/// One comment as its own card: the author's initials, name and
/// when, then the text as markdown, parsed for this pass and never cached.
struct JiraCommentCard: View {
    let comment: JiraComment
    var mine = false

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            GitAvatar(login: comment.author, mine: mine, size: 24)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(comment.author).font(.system(size: 12, weight: .semibold))
                    if let when = JiraInbox.commentDate(comment.created) {
                        Text(JiraInbox.when(when, now: Date())).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
                MarkdownView(text: comment.text, baseSize: 12, tint: .primary, lineSpacing: 2,
                             codeFill: Color.primary.opacity(0.07), streaming: true)
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .inspectorCard()
    }
}
