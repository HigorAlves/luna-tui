import SwiftUI
import LunaDesign
import LunaMachine

/// The two things Jira's window writes to Jira, each from its sheet's own
/// button: a new issue in a set-up project, and a comment on an issue.
/// Nothing is sent until that button; a failure stays in the sheet, in
/// Jira's words; nothing is sent from the test host.

/// Git's sheet, as wide as what Jira's sheets hold.
struct JiraSheetFrame<Body: View>: View {
    let title: String
    let width: CGFloat
    @ViewBuilder let content: () -> Body

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 12.5, weight: .bold))
            content()
        }
        .font(.system(size: 12))
        .padding(16)
        .frame(width: width, alignment: .leading)
    }
}

/// "New issue": the project, the type, a summary and a description (markdown).
struct JiraNewIssueSheet: View {
    let projects: [JiraWindowProject]
    let onDone: () -> Void
    @State private var project: String
    @State private var type = JiraNewIssueSheet.types[0]
    @State private var summary = ""
    @State private var details = ""
    @State private var picking = false
    @State private var working = false
    @State private var failure: String?
    @State private var mayHaveGone = false
    @State private var sendKey = JiraSendKey()
    /// The machine's project's own types, once read.
    @State private var types: [String] = []
    @Environment(JiraStore.self) private var jira
    @Environment(JiraWindow.self) private var window

    /// The study's three types, by the names Jira's default schemes use.
    nonisolated static let types = ["Task", "Bug", "Story"]

    init(projects: [JiraWindowProject], onDone: @escaping () -> Void) {
        self.projects = projects
        self.onDone = onDone
        _project = State(initialValue: projects.first?.id ?? "")
    }

    private var picked: JiraWindowProject? { projects.first { $0.id == project } }
    private var shownTypes: [String] { types.isEmpty ? Self.types : types }

    /// Why Create is off beyond an empty form; nil when nothing else stands in the way.
    nonisolated static func off(_ project: JiraWindowProject?, offline: String?) -> String? {
        if let offline { return JiraMachineWords.off(offline) }
        // There is no default site: one the mapping doesn't name is never guessed.
        return project != nil && project?.site == nil ? "Off: \(project?.key ?? "") has no site in Settings → Harness → Projects" : nil
    }

    /// Create waits for a project and a summary.
    nonisolated static func canCreate(project: String, summary: String) -> Bool {
        !project.isEmpty && !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        JiraSheetFrame(title: "New issue", width: 420) {
            HStack(spacing: 8) {
                Text("Project").foregroundStyle(.secondary).frame(width: 64, alignment: .leading)
                ComposerChip(open: picking, help: "The Jira project the issue is made in", action: { picking.toggle() }) {
                    Text(picked.map(Self.title) ?? "Pick a project")
                }
                .popover(isPresented: $picking, arrowEdge: .bottom) {
                    PopoverList(title: "Jira project",
                                rows: projects.map { PopoverListRow(id: $0.id, title: Self.title($0), detail: "For the board's \($0.project)" + ($0.site.map { " · \($0)" } ?? "")) },
                                chosen: project, width: 280, onPick: { project = $0; picking = false }) { EmptyView() }
                }
                Spacer()
            }
            HStack(spacing: 8) {
                Text("Type").foregroundStyle(.secondary).frame(width: 64, alignment: .leading)
                if shownTypes.count <= 3 {
                    ThemedSegments(segments: shownTypes.map { ThemedSegment(id: $0, label: $0) }, selection: $type)
                        .frame(width: 200)
                    Spacer()
                } else {
                    ThemedMenuField(options: shownTypes.map { ($0, $0) }, value: $type, prompt: "Type")
                }
            }
            JiraSendFacts(site: picked?.site ?? "none", account: jira.machineReads?.site(picked?.site)?.account?.displayName)
            TextField("Summary", text: $summary).textFieldStyle(.roundedBorder)
            TextEditor(text: $details)
                .font(.system(size: 12))
                .scrollContentBackground(.hidden)
                .padding(4)
                .frame(height: 110)
                .background(Color.primary.opacity(0.04), in: .rect(cornerRadius: 7, style: .continuous))
                .overlay(alignment: .topLeading) {
                    if details.isEmpty {
                        Text("Description, in markdown; - [ ] lines are its criteria").foregroundStyle(.tertiary)
                            .padding(.horizontal, 9).padding(.vertical, 4).allowsHitTesting(false)
                    }
                }
            if let failure { JiraSendFailure(words: failure, mayHaveGone: mayHaveGone) { sendKey.again(); create() } }
            HStack(spacing: 6) {
                if let off { Text(off).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2) }
                Spacer()
                Button("Cancel", action: onDone).buttonStyle(InspectorButtonStyle(tone: .grey)).keyboardShortcut(.cancelAction)
                Button(working ? "Creating…" : "Create") { create() }
                    .buttonStyle(InspectorButtonStyle(tone: .primary))
                    .keyboardShortcut(.defaultAction)
                    .disabled(!Self.canCreate(project: project, summary: summary) || working || off != nil)
            }
            .padding(.top, 4)
        }
        .task(id: project) { await loadTypes() }
    }

    private var off: String? { Self.off(picked, offline: jira.machine.map(\.offline) ?? nil) }

    nonisolated static func title(_ p: JiraWindowProject) -> String { p.name == p.key ? p.key : "\(p.key) · \(p.name)" }

    /// The project's own types, from the machine; the usual three until they are read.
    private func loadTypes() async {
        guard let machine = jira.machine, let picked, let site = picked.site else { return }
        guard let read = try? await machine.issueTypes(site: site, project: picked.key), !read.isEmpty else { return }
        types = read
        if !read.contains(type) { type = read[0] }
    }

    private func create() {
        guard Self.canCreate(project: project, summary: summary), !working, off == nil, !HookServer.isTestHost, let picked else { return }
        working = true; failure = nil; mayHaveGone = false
        guard let site = picked.site else { return }
        let issue = MachineJiraNewIssue(site: site, project: picked.key, issueType: type, summary: summary.trimmingCharacters(in: .whitespacesAndNewlines), description: details)
        let key = sendKey.of([site, picked.key, type, summary, details].joined(separator: "\n"))
        Task {
            do {
                try await window.create(issue, key: key)
                onDone()
            } catch { failure = JiraMachineWords.words(error); mayHaveGone = JiraMachineWords.mayHaveGone(error) }
            working = false
        }
    }
}

/// "Comment in Jira": markdown, posted on the issue as one comment.
struct JiraCommentSheet: View {
    let issue: JiraIssue
    let onDone: () -> Void
    @State private var text = ""
    @State private var working = false
    @State private var failure: String?
    @State private var mayHaveGone = false
    @State private var sendKey = JiraSendKey()
    @Environment(JiraStore.self) private var jira
    @Environment(JiraWindow.self) private var window

    /// Why nothing can be posted; nil when it can.
    private var off: String? {
        JiraMachineWords.commentOff(machine: jira.machine, issue: issue.off["comment"])
    }

    var body: some View {
        JiraSheetFrame(title: "Comment in Jira", width: 380) {
            Text("On \(Text(issue.key).font(.system(size: 12, design: .monospaced))) · \(issue.summary)")
                .foregroundStyle(GitInk.strong).lineLimit(2)
            TextEditor(text: $text)
                .font(.system(size: 12))
                .scrollContentBackground(.hidden)
                .padding(4)
                .frame(height: 110)
                .background(Color.primary.opacity(0.04), in: .rect(cornerRadius: 7, style: .continuous))
            if let site = issue.site { JiraSendFacts(site: site, account: jira.machineReads?.site(site)?.account?.displayName) }
            if let failure { JiraSendFailure(words: failure, mayHaveGone: mayHaveGone) { sendKey.again(); post() } }
            HStack(spacing: 6) {
                if let off { Text(off).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2) }
                Spacer()
                Button("Cancel", action: onDone).buttonStyle(InspectorButtonStyle(tone: .grey)).keyboardShortcut(.cancelAction)
                Button(working ? "Posting…" : "Comment") { post() }
                    .buttonStyle(InspectorButtonStyle(tone: .primary))
                    .keyboardShortcut(.defaultAction)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || working || off != nil)
            }
            .padding(.top, 4)
        }
    }

    private func post() {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty, !working, off == nil, !HookServer.isTestHost else { return }
        working = true; failure = nil; mayHaveGone = false
        Task {
            do {
                guard let machine = jira.machine, let ref = issue.ref else { throw JiraMachineRefusal(words: JiraMachineWords.unreachable) }
                try await machine.comment(body, on: ref, key: sendKey.of(body))
                onDone()
                await window.reread(issue.id)
            } catch { failure = JiraMachineWords.words(error); mayHaveGone = JiraMachineWords.mayHaveGone(error) }
            working = false
        }
    }
}
