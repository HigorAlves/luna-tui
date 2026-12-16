import SwiftUI
import LunaDesign
import LunaMachine

/// One project's settings on the machine, in tabs (General, Checks, Engines, Jira, Clocks, Ship & review,
/// QA & evidence, Compliance, Advanced). Edits wait here until Save, which sends only what changed on the rev
/// they were read at; the machine's refusal is shown by path, and a version it changed meanwhile is taken
/// and said. Import from luna.yaml and Reset to defaults ask first and take y alone.
struct ProjectSettingsSheet: View {
    let desk: ProjectSettingsDesk
    let close: () -> Void
    /// Why nothing can be changed now (the machine can't be reached); nil while it can.
    var away: String? = nil
    /// A snapshot's tab.
    @State var tab: ProjectTab = .general
    /// The Advanced text while it is edited; nil shows the machine's.
    @State private var advancedText: String?
    /// What the machine said of the Advanced text last checked: true accepted it.
    @State private var checked: Bool?
    @State private var keys = KeyDesk()
    @Namespace private var underline

    private var p: MachineProject { desk.project }
    private var off: String? {
        if let away { return away }
        if !desk.isRead { return desk.problem == nil ? "Off: the settings weren't read yet" : "Off: the settings can't be read" }
        if desk.isSaving { return "Off: saving" }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            head.padding(.horizontal, 22).padding(.top, 18)
            tabs.padding(.horizontal, 22)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let away { MachineAwayStrip(off: away, detail: nil) }
                    if let problem = desk.problem, !desk.isRead { MachineAwayStrip(off: "The settings can't be read", detail: problem) }
                    if desk.changedThere {
                        SettingsFootnote(text: "This project changed on the Harness while you edit. Saving meets its new version: the Harness's is then shown, and yours isn't saved.")
                    }
                    MachineIssues(issues: desk.issues)
                    content.disabled(!desk.isRead)
                }
                .padding(.horizontal, 22).padding(.vertical, 16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            foot.padding(.horizontal, 22).padding(.vertical, 12)
        }
        .frame(width: 760, height: 680)
        .background(SettingsTheme.page)
        .surfaceKeys(keys, source)
        .task { if !desk.isRead { await desk.load() } }
    }

    // MARK: Head and tabs

    private var head: some View {
        HStack(alignment: .top, spacing: 10) {
            Circle().fill(Color(hex: BoardPalette.hex(Int(desk.fields.hue ?? 0)))).frame(width: 12, height: 12).padding(.top, 5).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(p.slug).font(.system(size: 20, weight: .bold))
                Text(([p.repo, ProjectsPane.checkout(p.checkout)] + [desk.read.map { ProjectsPane.source(.init(rev: $0.rev, source: $0.source, importedAt: $0.importedAt)) }].compactMap { $0 })
                        .joined(separator: " · "))
                    .font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)
            Button(action: attemptClose) { Image(systemName: "xmark").font(.system(size: 12, weight: .semibold)).frame(width: 22, height: 22) }
                .buttonStyle(.plain).foregroundStyle(.secondary).keyboardShortcut(Self.closesOnEscape(promptOpen: keys.prompt != nil) ? .cancelAction : nil)
                .accessibilityLabel("Close").help(desk.isDirty ? "Close; asks first, your change isn't saved" : "Close")
        }
        .padding(.bottom, 8)
    }

    private var tabs: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 10) {
                ForEach(ProjectTab.allCases) { t in
                    Button { tab = t } label: {
                        InspectorTabLabel(title: t.title, count: count(t), dot: issueTabs.contains(t) ? InspectorInk.removed : nil, on: tab == t, underline: underline)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(tab == t ? .isSelected : [])
                }
            }
            .padding(.trailing, 10)
        }
        .scrollIndicators(.never)
        // Scrolls under a fade at its end, so the last tab and its dot are never cut by the edge.
        .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.97), .init(color: .clear, location: 1)], startPoint: .leading, endPoint: .trailing))
    }

    private func count(_ t: ProjectTab) -> Int? {
        let s = desk.shown
        switch t {
        case .checks: let n = s.checks.count; return n == 0 ? nil : n
        case .qa: let n = s.qaTargets.count; return n == 0 ? nil : n
        case .compliance: let n = s.strings("compliance")?.count ?? 0; return n == 0 ? nil : n
        default: return nil
        }
    }

    /// The tabs the machine's refusal is about, by the first key of each issue's path.
    private var issueTabs: Set<ProjectTab> { Set(desk.issues.compactMap { $0.path.first.map(ProjectTab.owning) }) }

    @ViewBuilder private var content: some View {
        switch tab {
        case .general: ProjectGeneralTab(desk: desk)
        case .checks: ProjectChecksTab(desk: desk, keys: keys)
        case .engines: ProjectEnginesTab(desk: desk)
        case .jira: ProjectJiraTab(desk: desk)
        case .clocks: ProjectClocksTab(desk: desk)
        case .ship: ProjectShipTab(desk: desk)
        case .qa: ProjectQaTab(desk: desk)
        case .compliance: ProjectComplianceTab(desk: desk)
        case .advanced: ProjectAdvancedTab(desk: desk, text: Binding(get: { advancedText ?? ProjectSettings.text(desk.shown.advanced) }, set: { advancedText = $0 }))
        }
    }

    /// Esc closes the modal, but not while a question is up: it puts the question away, and only that.
    nonisolated static func closesOnEscape(promptOpen: Bool) -> Bool { !promptOpen }

    // MARK: Foot

    @ViewBuilder private var foot: some View {
        HStack(alignment: .bottom, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Button { ask(.importFile) } label: { HStack(spacing: 6) { Text("Import from luna.yaml…"); InspectorKeycap(keys: ProjectSheetKeys.keycap(.importFile)) } }
                        .buttonStyle(InspectorButtonStyle(tone: .grey)).disabled(replaceOff != nil).fixedSize()
                        .help(replaceOff ?? "Reads the repository's luna.yaml again, over these settings")
                    Button { ask(.reset) } label: { HStack(spacing: 6) { Text("Reset to defaults…"); InspectorKeycap(keys: ProjectSheetKeys.keycap(.reset), ink: InspectorInk.removed) } }
                        .buttonStyle(InspectorButtonStyle(tone: .grey, ink: InspectorInk.removed)).disabled(replaceOff != nil).fixedSize()
                        .help(replaceOff ?? "Every setting goes; the Harness's defaults apply")
                }
                if let why = replaceOff { Text(why).font(.system(size: 11)).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 12)
            if tab == .advanced {
                advancedFoot
            } else {
                MachineSaveBar(isDirty: desk.isDirty, isSaving: desk.isSaving, notice: desk.notice, problem: desk.isRead ? desk.problem : nil,
                               off: desk.isRead ? nil : off, discard: desk.discard, save: { Task { await desk.save() } })
                    .frame(maxWidth: 380)
            }
        }
    }

    /// Why Check and save can't be pressed: the other tabs' edit waits for its own Save.
    private var advancedOff: String? {
        if let off { return off }
        return desk.isDirty ? "Off: save or discard the other tabs' change first" : nil
    }

    private var advancedFoot: some View {
        VStack(alignment: .trailing, spacing: 6) {
            if let notice = desk.notice { Text(notice).font(.system(size: 11.5)).foregroundStyle(.secondary) }
            if checked == true, desk.issues.isEmpty { Text("The Harness accepts this.").font(.system(size: 11.5)).foregroundStyle(InspectorInk.added) }
            if let why = advancedOff, advancedText != nil { Text(why).font(.system(size: 11)).foregroundStyle(.secondary) }
            HStack(spacing: 6) {
                Text("Saves only this text, after the Harness checks it.").font(.system(size: 11)).foregroundStyle(.secondary)
                if advancedText != nil { Button("Discard") { advancedText = nil; checked = nil; desk.discard() }.buttonStyle(InspectorButtonStyle(tone: .grey)) }
                Button("Check") {
                    guard let text = advancedText else { return }
                    Task { checked = await desk.checkAdvanced(text) }
                }
                .buttonStyle(InspectorButtonStyle(tone: .grey)).disabled(advancedText == nil || off != nil)
                Button(desk.isSaving ? "Saving…" : "Check and save") {
                    guard let text = advancedText else { return }
                    Task { if await desk.saveAdvanced(text) { advancedText = nil; checked = nil } }
                }
                .buttonStyle(InspectorButtonStyle(tone: advancedText == nil || advancedOff != nil ? .grey : .primary)).disabled(advancedText == nil || advancedOff != nil)
                .keyboardShortcut(.return, modifiers: .command)
            }
        }
    }

    /// Why Import and Reset can't be pressed: they would drop an edit that waits.
    private var replaceOff: String? {
        if let off { return off }
        return desk.isDirty || advancedText != nil ? "Off: save or discard your change first" : nil
    }

    // MARK: Keys and prompts

    private var source: KeySource {
        KeySource([.surface(ProjectSheetKeys.self, facts: { ProjectSheetKeys.Facts(off: off, isDirty: desk.isDirty) }, run: { action, stroke in
            switch action {
            case .tab: if let n = stroke.digit, ProjectTab.allCases.indices.contains(n - 1) { tab = ProjectTab.allCases[n - 1] }
            case .importFile, .reset: break
            }
        }, prompt: { action in
            switch action {
            case .importFile: importPrompt
            case .reset: resetPrompt
            case .tab: nil
            }
        })])
    }

    private func ask(_ action: ProjectSheetKeys.Action) {
        guard let prompt = action == .reset ? resetPrompt : importPrompt else { return }
        _ = keys.ask(prompt)
    }

    private var target: ProjectTarget { ProjectTarget(id: p.id, name: p.slug) }

    private var importPrompt: KeyPrompt? {
        KeyPrompt.destroy(target, question: "Import \(p.slug)'s luna.yaml again?", facts: [.init(label: "These settings", value: "Replaced by the file's"), .init(label: "Secrets", value: "Kept")],
                          verb: "Import", as: nil, tone: .plain, stillValid: { $0.id == desk.project.id && !desk.isDirty && advancedText == nil }) { _ in Task { await desk.importFile(); advancedText = nil; checked = nil } }
    }

    private var resetPrompt: KeyPrompt? {
        KeyPrompt.destroy(target, question: "Reset \(p.slug) to the Harness's defaults?", facts: [.init(label: "Every setting here", value: "Goes"), .init(label: "Secrets", value: "Kept")],
                          verb: "Reset", as: nil, stillValid: { $0.id == desk.project.id && !desk.isDirty && advancedText == nil }) { _ in Task { await desk.reset(); advancedText = nil; checked = nil } }
    }

    private func attemptClose() {
        guard desk.isDirty || advancedText != nil else { close(); return }
        _ = keys.ask(KeyPrompt.destroy(target, question: "Close without saving your change to \(p.slug)?", facts: [.init(label: "Your change", value: "Not saved")],
                                       verb: "Close", as: nil, stillValid: { _ in true }) { _ in desk.discard(); advancedText = nil; close() })
    }
}

/// The modal's tabs, in their order; 1–9 pick them.
enum ProjectTab: String, CaseIterable, Identifiable, Hashable {
    case general, checks, engines, jira, clocks, ship, qa, compliance, advanced
    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: "General"
        case .checks: "Checks"
        case .engines: "Engines"
        case .jira: "Jira"
        case .clocks: "Clocks"
        case .ship: "Ship & review"
        case .qa: "QA & evidence"
        case .compliance: "Compliance"
        case .advanced: "Advanced"
        }
    }

    /// The tab a settings key is edited in: an issue's dot goes there.
    static func owning(_ key: String) -> ProjectTab {
        switch key {
        case "policy": .general
        case "checks", "services", "toolchains": .checks
        case "engines", "effort", "limits", "budget": .engines
        case "jira": .jira
        case "sla", "freeze": .clocks
        case "ship", "review": .ship
        case "qa_targets", "evidence", "design": .qa
        case "compliance": .compliance
        default: .advanced
        }
    }
}
