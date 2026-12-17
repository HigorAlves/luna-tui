import SwiftUI
import LunaDesign
import AppKit
import LunaMachine

// A project's modal, tab by tab: real controls over luna.yaml's keys (the
// machine's names and values), each showing what applies when nothing is set
// here ("Default 4h", from the machine's effective settings). A field emptied
// takes its key away. Nothing here is a rule of Luna's: the machine's check
// answers on Save.

@MainActor
protocol ProjectTabParts {
    var desk: ProjectSettingsDesk { get }
}

extension ProjectTabParts {
    var s: ProjectSettings { desk.shown }
    func edit(_ change: (inout ProjectSettings) -> Void) { desk.edit(change) }

    /// "Default 4h": what the machine applies with nothing set; nil when it says nothing.
    func fallback(_ path: String...) -> String? {
        guard s[path] == nil, let v = desk.effective[path] else { return nil }
        let text = v.string ?? v.number.map(MachineNumberField.text) ?? v.bool.map { $0 ? "on" : "off" }
        return text.map { "Default " + $0 }
    }
}

// MARK: General

struct ProjectGeneralTab: View, ProjectTabParts {
    @Bindable var desk: ProjectSettingsDesk
    var folders: ProjectFolders = .shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsSectionHeader(title: "Project", symbol: "folder")
            SettingsCard {
                ChatSettingsRow("Name") { TextField("Name", text: $desk.fields.name).textFieldStyle(.roundedBorder).font(.system(size: 12.5)).frame(width: 220) }
                ChatSettingsRow("Ticket prefix", hint: "1 to 10 letters or digits, a letter first") {
                    TextField("APP", text: $desk.fields.prefix)
                        .textFieldStyle(.roundedBorder).font(.system(size: 12, design: .monospaced)).frame(width: 90)
                        .accessibilityLabel("Ticket prefix")
                }
                ChatSettingsRow("Colour") { swatches }
            }
            ProjectSessionChoices(desk: desk)
            SettingsSectionHeader(title: "How it runs", symbol: "gearshape.2").padding(.top, 6)
            SettingsCard {
                ChatSettingsRow("Pipeline ceiling a month", hint: "The most this repository's pipeline runs may cost in a month") {
                    MachineNumberField(label: "Pipeline ceiling a month", value: s.number("policy", "monthly_budget_usd"), unit: "USD", fallback: fallback("policy", "monthly_budget_usd") ?? "No limit") { n in
                        edit { $0.setNumber(n, "policy", "monthly_budget_usd") }
                    }
                }
                ChatSettingsRow("At once", hint: "Its tickets running together") {
                    MachineNumberField(label: "At once", value: s.number("policy", "max_concurrent"), unit: "tickets", fallback: fallback("policy", "max_concurrent")) { n in
                        edit { $0.setInt(n.map { Int($0) }, "policy", "max_concurrent") }
                    }
                }
                ChatSettingsRow("Approve plans", hint: "By the Harness's rule, after") {
                    MachineNumberField(label: "Approve plans after", value: s.number("policy", "auto_approve_plan_minutes"), unit: "min", fallback: fallback("policy", "auto_approve_plan_minutes") ?? "Off: only your click") { n in
                        edit { $0.setInt(n.map { Int($0) }, "policy", "auto_approve_plan_minutes") }
                    }
                }
                ChatSettingsRow("QA") {
                    MachineChoice(label: "QA", value: s.string("policy", "qa"), choices: [(fallback("policy", "qa") ?? "Default", nil), ("Web", "web"), ("None", "none")]) { v in
                        edit { $0.setString(v, "policy", "qa") }
                    }
                }
                ChatSettingsRow("Code graph", hint: "Kept for its stages") {
                    MachineChoice(label: "Code graph", value: s.string("policy", "graph"), choices: [(fallback("policy", "graph") ?? "Default", nil), ("On", "on"), ("Off", "off")]) { v in
                        edit { $0.setString(v, "policy", "graph") }
                    }
                }
                ChatSettingsRow("Holdout cases") {
                    MachineChoice(label: "Holdout cases", value: s.bool("policy", "holdout_cases"), choices: [(fallback("policy", "holdout_cases") ?? "Default", nil), ("On", true), ("Off", false)]) { v in
                        edit { $0.setBool(v, "policy", "holdout_cases") }
                    }
                }
            }
            SettingsCard {
                ChatSettingsRow("On the Harness") {
                    Text(ProjectsPane.checkout(desk.project.checkout).prefix(1).uppercased() + ProjectsPane.checkout(desk.project.checkout).dropFirst())
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
                ChatSettingsRow("GitHub account", hint: "Read and act as") {
                    Text("Chosen in Integrations → GitHub").font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
            folder
        }
    }

    private var swatches: some View {
        HStack(spacing: 6) {
            ForEach(BoardPalette.hexes.indices, id: \.self) { i in
                let on = Int(desk.fields.hue ?? -1) == i
                Button { desk.fields.hue = Double(i) } label: {
                    Circle().fill(Color(hex: BoardPalette.hexes[i])).frame(width: 16, height: 16)
                        .overlay(Circle().strokeBorder(on ? Color.primary.opacity(0.7) : .clear, lineWidth: 2).padding(-3))
                }
                .buttonStyle(.plain).accessibilityLabel(BoardPalette.names[i]).accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }

    @ViewBuilder private var folder: some View {
        let id = UUID(uuidString: desk.project.id)
        VStack(alignment: .leading, spacing: 8) {
            OnThisMacHeader(title: "Folder", symbol: "folder.badge.gearshape").padding(.top, 6)
            SettingsCard {
                ChatSettingsRow("Folder", hint: "Where sessions on this Mac open it") {
                    let path = id.flatMap { folders.folder(of: $0) }
                    Text(path.map { ($0.path as NSString).abbreviatingWithTildeInPath } ?? "None on this Mac")
                        .font(.system(size: 12)).foregroundStyle(path == nil ? .secondary : .primary).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 6)
                    Button(path == nil ? "Choose…" : "Change…") { if let id { choose(id) } }.buttonStyle(InspectorButtonStyle(tone: .grey)).disabled(id == nil)
                    if path != nil, let id { Button("Clear") { folders.set(nil, for: id) }.buttonStyle(InspectorButtonStyle(tone: .grey)) }
                }
            }
            SettingsFootnote(text: "Kept on this Mac only; the Harness never sees a path.")
        }
    }

    private func choose(_ id: UUID) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = false
        panel.message = "Choose \(desk.project.slug)'s folder on this Mac"
        if panel.runModal() == .OK, let url = panel.url { folders.set(url, for: id) }
    }
}

/// Settings → Board's project sheet's own part over the machine's planner project: its recipe, and what a
/// session Luna starts for it runs with (engine, model, mode, effort, how many at once, its own worktree: the
/// planner project's `client`), and the board's budget for its month. Edited with the rest of the modal and sent
/// by its one Save. It never shows nothing: while the planner's part is unread it says why.
struct ProjectSessionChoices: View {
    /// A recipe as the menu names it.
    nonisolated static func label(_ r: HarnessRecipe) -> String {
        switch r.source {
        case .builtIn: r.name
        case .plugin(let p): "\(r.name) · from \(p)"
        case .user: "\(r.name) · yours"
        }
    }

    @Bindable var desk: ProjectSettingsDesk
    @Environment(HarnessCatalog.self) private var catalog
    @Environment(AgentCatalog.self) private var agents
    @Environment(FeatureFlags.self) private var flags

    /// A recipe as the menu picks it: one of Luna's own, or one the machine keeps.
    enum Pick: Hashable { case luna(String), machine(String) }

    private var pick: Pick {
        if let id = desk.fields.recipeId { return .machine(id) }
        return .luna(desk.fields.session.recipe ?? HarnessRecipe.claudeCodeId)
    }

    private var recipe: HarnessRecipe { catalog.recipe(desk.fields.session.recipe, user: []) }

    private var recipeName: String {
        if case .machine(let id) = pick { return desk.recipes.first { $0.id == id }?.name ?? "A recipe of the Harness's" }
        return ProjectSessionChoices.label(recipe)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SettingsSectionHeader(title: "Sessions Luna starts for it", symbol: "sparkles.rectangle.stack").padding(.top, 6)
            if desk.hasExtras { rows } else {
                SettingsCard {
                    Text(desk.extrasProblem.map { "Can't be read: \($0)" } ?? "Reading…")
                        .font(.system(size: 12)).foregroundStyle(.secondary).padding(.horizontal, 14).padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            SettingsFootnote(text: "Saved with the rest, by Save: the recipe on the Harness's project, the choices as the project's own data there, which the Harness never reads.")
        }
    }

    private var rows: some View {
        let kind = recipe.agent.kind
        return SettingsCard {
            ChatSettingsRow("Recipe") {
                ChatValueMenu(label: "Recipe", value: recipeName, choices: catalog.all(user: []).map { (ProjectSessionChoices.label($0), Pick.luna($0.id)) }
                              + desk.recipes.map { ($0.name + " · the Harness's", Pick.machine($0.id)) }, boxed: true) { chosen in
                    switch chosen {
                    case .machine(let id): desk.fields.recipeId = id; desk.fields.session.recipe = nil
                    case .luna(let id): desk.fields.recipeId = nil; desk.fields.session.recipe = id == HarnessRecipe.claudeCodeId ? nil : id
                    }
                }
                .font(.system(size: 12))
            }
            ChatSettingsRow("Engine") {
                ChatValueMenu(label: "Engine", value: desk.fields.session.engine.flatMap(HarnessChoice.init(rawValue:))?.name ?? "The recipe's",
                              choices: [("The recipe's", "")] + HarnessChoice.allCases.map { ($0.name, $0.rawValue) }, boxed: true) { v in desk.fields.session.engine = v.isEmpty ? nil : v }
                    .font(.system(size: 12))
            }
            ChatSettingsRow("Model") {
                ChatValueMenu(label: "Model", value: desk.fields.session.model ?? "The recipe's",
                              choices: [("The recipe's", "")] + agents.models(for: kind).filter { $0.id != "default" }.map { ($0.label, $0.id) }, boxed: true) { v in
                    desk.fields.session.model = v.isEmpty ? nil : v
                }
                .font(.system(size: 12))
            }
            ChatSettingsRow("Mode") {
                ChatValueMenu(label: "Mode", value: AgentComposer.modes(kind).first { $0.id == desk.fields.session.mode }?.label ?? "The recipe's",
                              choices: [("The recipe's", "")] + AgentComposer.modes(kind).map { ($0.label, $0.id) }, boxed: true) { v in
                    desk.fields.session.mode = v.isEmpty ? nil : v
                }
                .font(.system(size: 12))
            }
            ChatSettingsRow("Effort") {
                ChatValueMenu(label: "Effort", value: desk.fields.session.effort?.capitalized ?? "The recipe's",
                              choices: [("The recipe's", "")] + ProjectChoices.efforts.map { ($0.capitalized, $0) }, boxed: true) { v in
                    desk.fields.session.effort = v.isEmpty ? nil : v
                }
                .font(.system(size: 12))
            }
            ChatSettingsRow("At once", hint: "Sessions on this project") {
                let runs = desk.fields.session.maxRuns ?? 2
                SettingsStepper(label: "At once", value: "\(runs) run\(runs == 1 ? "" : "s")", canDecrement: runs > 1, canIncrement: runs < 6,
                                decrement: { desk.fields.session.maxRuns = runs - 1 }, increment: { desk.fields.session.maxRuns = runs + 1 })
            }
            if flags.isOn(.sessionsPro) {
                ChatSettingsRow("Own worktree") {
                    ChatValueMenu(label: "Own worktree", value: desk.fields.session.worktree.flatMap(RunWorktree.init(rawValue:))?.label ?? RunWorktree.default.label,
                                  choices: RunWorktree.allCases.map { ($0.label, $0.rawValue) }, boxed: true) { v in desk.fields.session.worktree = v }
                        .font(.system(size: 12))
                }
            }
            ChatSettingsRow("Board budget a month", hint: "What the board holds new work at, apart from the pipeline's ceiling above") {
                MachineNumberField(label: "Board budget a month", value: desk.fields.budget, unit: "USD", fallback: "No limit") { desk.fields.budget = $0 }
            }
        }
    }
}

// MARK: Checks

struct ProjectChecksTab: View, ProjectTabParts {
    let desk: ProjectSettingsDesk
    let keys: KeyDesk
    @State private var setting: SecretName?
    @State private var said: [String: String] = [:]
    @State private var proving: Task<Void, Never>?

    private struct SecretName: Identifiable { let id: String }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                SettingsSectionHeader(title: "Checks", symbol: "checkmark.seal")
                Spacer()
                Button(desk.proof?.isRunning == true ? "Proving…" : "Prove checks") { proving = Task { await desk.prove() } }
                    .buttonStyle(InspectorButtonStyle(tone: .grey)).disabled(desk.proof?.isRunning == true || desk.isDirty)
                    .help(desk.isDirty ? "Off: save your change first; the Harness proves what it keeps" : "Runs the checks in a throwaway clone on the Harness")
            }
            if let proof = desk.proof { proofCard(proof) }
            if let why = desk.proveProblem { Text(why).font(.system(size: 11.5)).foregroundStyle(InspectorInk.removed) }
            ForEach(Array(s.checks.enumerated()), id: \.offset) { i, check in checkCard(i, check) }
            Button("Add a check") { edit { $0.checks = $0.checks + [ProjectCheck(name: "check \($0.checks.count + 1)", run: "")] } }
                .buttonStyle(InspectorButtonStyle(tone: .grey))
            SettingsSectionHeader(title: "Toolchains", symbol: "wrench.and.screwdriver").padding(.top, 6)
            SettingsCard {
                ProjectMapRows(map: s.texts("toolchains"), keyPlaceholder: "node", valuePlaceholder: "24") { map in edit { $0.setTexts(map, "toolchains") } }
            }
            SettingsSectionHeader(title: "Services", symbol: "shippingbox").padding(.top, 6)
            ForEach(s.services.keys.sorted(), id: \.self) { name in serviceCard(name, s.services[name] ?? ProjectService()) }
            ProjectAddName(placeholder: "postgres", verb: "Add a service") { name in edit { var all = $0.services; all[name] = ProjectService(image: ""); $0.services = all } }
            secrets
        }
        .onDisappear { proving?.cancel() }
        .sheet(item: $setting) { name in
            ProjectSecretSheet(project: desk.project.slug, name: name.id, isSet: desk.read?.secrets.first { $0.name == name.id }?.isSet ?? false,
                               close: { setting = nil }) { value in
                let why = await desk.setSecret(name.id, value: value)
                if why == nil { setting = nil; said[name.id] = nil }
                return why
            }
        }
    }

    private func checkCard(_ i: Int, _ c: ProjectCheck) -> some View {
        func change(_ update: @escaping (inout ProjectCheck) -> Void) {
            edit { var list = $0.checks; guard list.indices.contains(i) else { return }; update(&list[i]); $0.checks = list }
        }
        return SettingsCard {
            ChatSettingsRow("Name") {
                MachineField(label: "Check name", placeholder: "unit", value: c.name, width: 180) { t in change { $0.name = t } }
                Spacer()
                Button { edit { var list = $0.checks; list.remove(at: i); $0.checks = list } } label: { Image(systemName: "trash").font(.system(size: 11)) }
                    .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Remove \(c.name)").help("Remove this check (saved with Save)")
            }
            ChatSettingsRow("Run", hint: "A shell line, in the Harness's sandbox") { MachineField(label: "Run", placeholder: "pnpm test", value: c.run, mono: true) { t in change { $0.run = t } } }
            ChatSettingsRow("Folder", hint: "In the repository") { MachineField(label: "Folder", placeholder: "The root", value: c.cwd ?? "", mono: true, width: 200) { t in change { $0.cwd = t } } }
            ChatSettingsRow("Only for", hint: "Paths that start it", top: true) { MachineTokensField(label: "\(c.name) paths", values: c.paths, placeholder: "Add a path", mono: true) { l in change { $0.paths = l } } }
            ChatSettingsRow("Coverage", hint: "Its lcov report") { MachineField(label: "Coverage", placeholder: "coverage/lcov.info", value: c.coverage ?? "", mono: true, width: 220) { t in change { $0.coverage = t } } }
            ChatSettingsRow("Takes") { MachineNumberField(label: "\(c.name) takes", value: c.minutes, unit: "min") { n in change { $0.minutes = n } } }
            ChatSettingsRow("Secrets", hint: "Names only", top: true) { MachineTokensField(label: "\(c.name) secrets", values: c.secrets, placeholder: "Add a name", mono: true) { l in change { $0.secrets = l } } }
        }
    }

    private func serviceCard(_ name: String, _ svc: ProjectService) -> some View {
        func change(_ update: @escaping (inout ProjectService) -> Void) {
            edit { var all = $0.services; var one = all[name] ?? ProjectService(); update(&one); all[name] = one; $0.services = all }
        }
        return SettingsCard {
            ChatSettingsRow(name) {
                MachineField(label: "\(name) image", placeholder: "postgres:16", value: svc.image, mono: true, width: 220) { t in change { $0.image = t } }
                Spacer()
                Button { edit { var all = $0.services; all[name] = nil; $0.services = all } } label: { Image(systemName: "trash").font(.system(size: 11)) }
                    .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Remove \(name)")
            }
            ChatSettingsRow("Ready when", hint: "Run inside it until it exits 0") { MachineField(label: "Ready when", placeholder: "pg_isready", value: svc.ready ?? "", mono: true) { t in change { $0.ready = t } } }
            ChatSettingsRow("Its env", hint: "KEY=value, a line each", top: true) { ProjectLinesField(text: ProjectService.lines(svc.env)) { t in change { $0.env = ProjectService.map(t) } } }
            ChatSettingsRow("Exports", hint: "What the code gets", top: true) { ProjectLinesField(text: ProjectService.lines(svc.exports)) { t in change { $0.exports = ProjectService.map(t) } } }
        }
    }

    /// Every secret the checks name or the machine keeps: set or not, written here, never shown.
    private var secrets: some View {
        let kept = desk.read?.secrets ?? []
        let named = Set(s.checks.flatMap(\.secrets)).union(kept.map(\.name)).sorted()
        return VStack(alignment: .leading, spacing: 8) {
            SettingsSectionHeader(title: "Secret values", symbol: "key").padding(.top, 6)
            SettingsCard {
                if named.isEmpty {
                    Text("No check names a secret.").font(.system(size: 12)).foregroundStyle(.secondary).padding(.horizontal, 14).padding(.vertical, 10)
                }
                ForEach(named, id: \.self) { name in
                    let isSet = kept.first { $0.name == name }?.isSet ?? false
                    HStack(spacing: 10) {
                        Text(name).font(.system(size: 12, design: .monospaced))
                        MachineCredentialPill(pill: .init(text: isSet ? "Set" : "Not set", tone: isSet ? .ok : .warn))
                        Spacer(minLength: 8)
                        if let why = said[name] { Text(why).font(.system(size: 11)).foregroundStyle(InspectorInk.removed).lineLimit(2) }
                        if isSet {
                            Button("Remove…") { askRemove(name) }.buttonStyle(InspectorButtonStyle(tone: .grey, ink: InspectorInk.removed))
                        }
                        Button(isSet ? "Replace…" : "Set…") { setting = SecretName(id: name) }.buttonStyle(InspectorButtonStyle(tone: .grey))
                    }
                    .padding(.horizontal, 14).padding(.vertical, 8)
                }
            }
            SettingsFootnote(text: "A value goes to the Harness's credential store and is never shown again, here or anywhere. A check gets only the names it lists.")
        }
    }

    private func askRemove(_ name: String) {
        let target = ProjectSecretTarget(project: desk.project.id, name: name)
        _ = keys.ask(KeyPrompt.destroy(target, question: "Remove \(name) from \(desk.project.slug)?", facts: [.init(label: "Checks that name it", value: "Run without it")],
                                       verb: "Remove", as: nil, stillValid: { t in desk.read?.secrets.contains { $0.name == t.name && $0.isSet } ?? false }) { t in
            Task { said[t.name] = await desk.removeSecret(t.name) }
        })
    }

    private func proofCard(_ proof: ConfigProof) -> some View {
        SettingsCard {
            HStack(spacing: 8) {
                if proof.isRunning { ProgressView().controlSize(.small) }
                Text(proof.summary).font(.system(size: 12.5, weight: .semibold))
                Spacer()
            }
            .padding(.horizontal, 14).padding(.vertical, 9)
            ForEach(proof.checks) { c in
                HStack(spacing: 8) {
                    GitCheckGlyph(state: c.ok ? .success : .failure)
                    Text(c.name).font(.system(size: 12))
                    Text(c.cmd).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    Spacer()
                }
                .padding(.horizontal, 14).padding(.vertical, 6)
            }
        }
    }
}

/// A map edited as rows of name and value, with one more to add.
struct ProjectMapRows: View {
    let map: [String: String]
    var keyPlaceholder = "name"
    var valuePlaceholder = "value"
    let commit: ([String: String]) -> Void
    @State private var newKey = ""
    @State private var newValue = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(map.keys.sorted(), id: \.self) { key in
                HStack(spacing: 8) {
                    Text(key).font(.system(size: 12, design: .monospaced)).frame(width: 128, alignment: .leading)
                    MachineField(label: "\(key) value", placeholder: valuePlaceholder, value: map[key] ?? "", mono: true, width: 160) { v in var m = map; m[key] = v; commit(m) }
                    Spacer()
                    Button { var m = map; m[key] = nil; commit(m) } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                        .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Remove \(key)")
                }
                .padding(.horizontal, 14).padding(.vertical, 6)
            }
            HStack(spacing: 8) {
                TextField(keyPlaceholder, text: $newKey).textFieldStyle(.roundedBorder).font(.system(size: 12, design: .monospaced)).frame(width: 128)
                TextField(valuePlaceholder, text: $newValue).textFieldStyle(.roundedBorder).font(.system(size: 12, design: .monospaced)).frame(width: 160).onSubmit(add)
                Button("Add", action: add).buttonStyle(InspectorButtonStyle(tone: .grey)).disabled(newKey.trimmingCharacters(in: .whitespaces).isEmpty)
                Spacer()
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
        }
    }

    private func add() {
        let k = newKey.trimmingCharacters(in: .whitespaces), v = newValue.trimmingCharacters(in: .whitespaces)
        guard !k.isEmpty, !v.isEmpty else { return }
        var m = map; m[k] = v; commit(m)
        newKey = ""; newValue = ""
    }
}

/// A name typed and added.
struct ProjectAddName: View {
    let placeholder: String
    let verb: String
    let add: (String) -> Void
    @State private var name = ""

    var body: some View {
        HStack(spacing: 6) {
            TextField(placeholder, text: $name).textFieldStyle(.roundedBorder).font(.system(size: 12, design: .monospaced)).frame(width: 160).onSubmit(go)
            Button(verb, action: go).buttonStyle(InspectorButtonStyle(tone: .grey)).disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
        }
    }

    private func go() {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return }
        add(n)
        name = ""
    }
}

/// Lines of text, kept as the field loses focus.
struct ProjectLinesField: View {
    let text: String
    let commit: (String) -> Void
    @State private var typed: String
    @FocusState private var focused: Bool

    init(text: String, commit: @escaping (String) -> Void) {
        self.text = text
        self.commit = commit
        _typed = State(initialValue: text)
    }

    var body: some View {
        TextEditor(text: $typed)
            .font(.system(size: 11.5, design: .monospaced)).frame(minHeight: 44, maxHeight: 90)
            .scrollContentBackground(.hidden).padding(4)
            .background(SettingsTheme.card, in: .rect(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.14)))
            .focused($focused)
            .onChange(of: focused) { _, now in if !now, typed != text { commit(typed) } }
            .onChange(of: text) { _, v in if !focused { typed = v } }
    }
}

/// A secret's value, typed once and sent; never shown again.
struct ProjectSecretSheet: View {
    let project: String
    let name: String
    let isSet: Bool
    let close: () -> Void
    let send: (String) async -> String?
    @State private var value = ""
    @State private var refused: String?
    @State private var sending = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("\(isSet ? "Replace" : "Set") \(name)").font(.system(size: 15, weight: .bold))
                Text("For \(project)'s checks that name it.").font(.system(size: 12)).foregroundStyle(.secondary)
            }
            SecureField("Its value", text: $value).textFieldStyle(.roundedBorder).onSubmit(go).accessibilityLabel("Value of \(name)")
            if let refused { Text(refused).font(.system(size: 11.5)).foregroundStyle(InspectorInk.removed).fixedSize(horizontal: false, vertical: true) }
            Text("It goes to the Harness's credential store and is never shown again.").font(.system(size: 11)).foregroundStyle(.secondary)
            HStack(spacing: 6) {
                Spacer()
                Button("Cancel", action: close).buttonStyle(InspectorButtonStyle(tone: .grey)).keyboardShortcut(.cancelAction)
                Button(sending ? "Sending…" : isSet ? "Replace" : "Set", action: go).buttonStyle(InspectorButtonStyle(tone: .primary))
                    .disabled(value.trimmingCharacters(in: .whitespaces).isEmpty || sending).keyboardShortcut(.return, modifiers: .command)
            }
        }
        .padding(.horizontal, 22).padding(.vertical, 20).frame(width: 440)
    }

    private func go() {
        guard !sending else { return }
        sending = true
        let typed = value
        Task {
            refused = await send(typed)
            sending = false
            if refused == nil { value = "" }
        }
    }
}

// MARK: Engines

struct ProjectEnginesTab: View, ProjectTabParts {
    let desk: ProjectSettingsDesk

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsSectionHeader(title: "Each pack's engine, effort and limits", symbol: "cpu")
            SettingsCard {
                ForEach(ProjectChoices.packs, id: \.self) { pack in
                    HStack(spacing: 8) {
                        Text(JiraMachineStage.name(pack)).font(.system(size: 12.5)).frame(width: 110, alignment: .leading)
                        MachineChoice(label: "\(pack) engine", value: s.string("engines", pack),
                                      choices: [(fallback("engines", pack) ?? "Default", nil)] + ProjectChoices.engines.map { ($0, $0) }) { v in edit { $0.setString(v, "engines", pack) } }
                        MachineChoice(label: "\(pack) effort", value: s.string("effort", pack),
                                      choices: [(fallback("effort", pack) ?? "Effort", nil)] + ProjectChoices.efforts.map { ($0.capitalized, $0) }) { v in edit { $0.setString(v, "effort", pack) } }
                        Spacer(minLength: 4)
                        MachineNumberField(label: "\(pack) turns", value: s.number("limits", pack, "max_turns"), unit: "turns", fallback: nil, width: 48) { n in
                            edit { $0.setInt(n.map { Int($0) }, "limits", pack, "max_turns") }
                        }
                        MachineNumberField(label: "\(pack) minutes", value: s.number("limits", pack, "minutes"), unit: "min", fallback: nil, width: 48) { n in
                            edit { $0.setInt(n.map { Int($0) }, "limits", pack, "minutes") }
                        }
                    }
                    .padding(.horizontal, 14).padding(.vertical, 6)
                }
            }
            SettingsFootnote(text: "Empty is the pack's own. The Harness refuses an engine a pack doesn't allow, or an effort its engine can't run.")
            SettingsSectionHeader(title: "Engine budgets", symbol: "dollarsign.circle").padding(.top, 6)
            SettingsCard {
                ProjectMapRows(map: s.numbers("budget", "engines").mapValues(MachineNumberField.text), keyPlaceholder: "openai:sol", valuePlaceholder: "USD a month") { map in
                    edit { $0.setNumbers(map.compactMapValues { Double($0) }, "budget", "engines") }
                }
            }
            SettingsFootnote(text: "A month, by engine or credential. Claude has none: its packs are capped by the project's budget.")
        }
    }
}

// MARK: Jira

struct ProjectJiraTab: View, ProjectTabParts {
    let desk: ProjectSettingsDesk
    var projectList: ProjectDesk = MachinePanes.projects
    @State private var picks = JiraPicks()

    private var site: String? { s.string("jira", "site") }
    private var project: String? { s.string("jira", "project") }
    private var alsoUsedBy: [String] {
        let names = Dictionary((projectList.projects ?? []).map { ($0.repo, $0.name) }, uniquingKeysWith: { first, _ in first })
        return JiraTabChoices.alsoUsedBy(picks.maps ?? [], repo: desk.project.repo, site: site, project: project, names: names)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsSectionHeader(title: "Jira", symbol: "diamond")
            SettingsCard {
                ChatSettingsRow("Site", hint: "One of the Harness's") {
                    if let sites = picks.sites, !sites.isEmpty {
                        MachineChoice(label: "Site", value: site, choices: [("None", nil)] + JiraTabChoices.sites(sites, saved: site).map { ($0.label, $0.value) }) { v in
                            edit { $0.setString(v, "jira", "site") }
                        }
                    } else {
                        MachineField(label: "Site", placeholder: "acme.atlassian.net", value: site ?? "", mono: true, width: 220) { t in edit { $0.setString(t, "jira", "site") } }
                    }
                }
                ChatSettingsRow("Project", hint: "Where its issues go") {
                    if let projects = picks.projects, !projects.isEmpty {
                        MachineChoice(label: "Project", value: project, choices: [("None", nil)] + JiraTabChoices.projects(projects, site: site, saved: project).map { ($0.label, $0.value) }) { v in
                            // One edit, so the pick and the JQL it fills go in the same save.
                            edit {
                                $0.setString(v, "jira", "project")
                                if let jql = JiraTabChoices.jql(afterPicking: v, current: $0.string("jira", "intake", "jql")) { $0.setString(jql, "jira", "intake", "jql") }
                            }
                        }
                    } else {
                        MachineField(label: "Project", placeholder: "PLAT", value: project ?? "", mono: true, width: 90) { t in edit { $0.setString(t, "jira", "project") } }
                    }
                }
                if !alsoUsedBy.isEmpty {
                    ChatSettingsRow("Also used by", hint: "The same Jira project") {
                        Text(alsoUsedBy.joined(separator: ", ")).font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                }
                ChatSettingsRow("Take in", hint: "Issues this JQL finds", top: true) {
                    MachineField(label: "Intake JQL", placeholder: "project = PLAT AND labels = luna", value: s.string("jira", "intake", "jql") ?? "", mono: true) { t in edit { $0.setString(t, "jira", "intake", "jql") } }
                }
                ChatSettingsRow("Every", hint: "30m, 4h, 3d") { MachineField(label: "Every", placeholder: fallback("jira", "intake", "every") ?? "15m", value: s.string("jira", "intake", "every") ?? "", mono: true, width: 70) { t in edit { $0.setString(t, "jira", "intake", "every") } } }
                ChatSettingsRow("Comments") {
                    MachineChoice(label: "Comments", value: s.string("jira", "comments"),
                                  choices: [(fallback("jira", "comments") ?? "Default", nil), ("None", "none"), ("Milestones", "milestones"), ("Every gate", "gates")]) { v in edit { $0.setString(v, "jira", "comments") } }
                }
                ChatSettingsRow("Branch", hint: "{type} {key} {slug} {route} {id}") { MachineField(label: "Branch", placeholder: "{type}/{key}-{slug}", value: s.string("jira", "branch") ?? "", mono: true, width: 220) { t in edit { $0.setString(t, "jira", "branch") } } }
            }
            SettingsSectionHeader(title: "Status when a ticket enters", symbol: "arrow.right.circle").padding(.top, 6)
            SettingsCard {
                ForEach(JiraMachineStage.known.filter { $0.state != "in_session" }) { cell in
                    ChatSettingsRow(cell.name, hint: cell.state) {
                        let saved = s.string("jira", "on", cell.state)
                        if let statuses = picks.statuses, !statuses.isEmpty {
                            MachineChoice(label: "\(cell.name) status", value: saved, choices: [("Leave it", nil)] + JiraTabChoices.statuses(statuses, saved: saved).map { ($0.label, $0.value) }) { v in
                                edit { $0.setString(v, "jira", "on", cell.state) }
                            }
                        } else {
                            MachineField(label: "\(cell.name) status", placeholder: "Leave it", value: saved ?? "", width: 200) { t in edit { $0.setString(t, "jira", "on", cell.state) } }
                        }
                    }
                }
            }
            let fields = s["jira", "fields"].flatMap { if case .object(let o) = $0 { o.count } else { nil } } ?? 0
            SettingsFootnote(text: fields == 0 ? "Fields set on a move are written in Advanced's JSON as jira.fields, by state." : "\(fields == 1 ? "1 state sets" : "\(fields) states set") fields on a move; they are kept as they are.")
        }
        .task { await picks.readSites() }
        .task(id: site) { await picks.readProjects(site: site) }
        .task(id: "\(site ?? "")/\(project ?? "")") { await picks.readStatuses(site: site, project: project) }
    }
}

// MARK: Clocks

struct ProjectClocksTab: View, ProjectTabParts {
    let desk: ProjectSettingsDesk

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsSectionHeader(title: "Clocks", symbol: "timer")
            SettingsCard {
                MachineClockRow(title: "Waiting on you", symbol: "hand.raised", subtitle: "How long a ticket may wait at a gate for your answer.",
                                value: s.string("sla", "gate"), fallback: fallback("sla", "gate") ?? "The Harness's") { d in edit { $0.setString(d, "sla", "gate") } }
                ForEach(ProjectChoices.runningStates, id: \.state) { st in
                    MachineClockRow(title: "In \(st.column) · \(st.state.replacingOccurrences(of: "_", with: " "))", symbol: "clock",
                                    value: s.string("sla", "stage", st.state), fallback: fallback("sla", "stage", st.state) ?? "No clock") { d in
                        edit { $0.setString(d, "sla", "stage", st.state) }
                    }
                }
                MachineClockRow(title: "Created → done", symbol: "calendar", value: s.string("sla", "cycle"), fallback: fallback("sla", "cycle") ?? "The Harness's") { d in
                    edit { $0.setString(d, "sla", "cycle") }
                }
                MachineClockRow(title: "Archive at intake after", symbol: "archivebox", subtitle: "A ticket left at setup or triage's questions.",
                                value: s.string("sla", "archive"), fallback: fallback("sla", "archive") ?? "Never") { d in edit { $0.setString(d, "sla", "archive") } }
            }
            SettingsFootnote(text: "Each running state keeps its own clock, shown in the board column it is in. A stage running long only says so.")
            SettingsSectionHeader(title: "Freeze windows", symbol: "snowflake").padding(.top, 6)
            SettingsCard {
                ForEach(Array(s.freeze.enumerated()), id: \.offset) { i, w in
                    HStack(spacing: 6) {
                        MachineField(label: "Freeze from", placeholder: "2026-12-20", value: w.from, mono: true, width: 110) { t in change(i) { $0.from = t } }
                        Text("to").font(.system(size: 11.5)).foregroundStyle(.secondary)
                        MachineField(label: "Freeze to", placeholder: "2027-01-04", value: w.to, mono: true, width: 110) { t in change(i) { $0.to = t } }
                        MachineField(label: "Freeze reason", placeholder: "Why", value: w.reason) { t in change(i) { $0.reason = t } }
                        Button { edit { var l = $0.freeze; l.remove(at: i); $0.freeze = l } } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                            .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Remove this window")
                    }
                    .padding(.horizontal, 14).padding(.vertical, 6)
                }
                Button("Add a window") { edit { $0.freeze = $0.freeze + [ProjectFreeze(from: "", to: "", reason: "")] } }
                    .buttonStyle(InspectorButtonStyle(tone: .grey)).padding(.horizontal, 14).padding(.vertical, 8)
            }
            SettingsFootnote(text: "Inside one the Harness merges nothing, whatever the rest says.")
        }
    }

    private func change(_ i: Int, _ update: @escaping (inout ProjectFreeze) -> Void) {
        edit { var l = $0.freeze; guard l.indices.contains(i) else { return }; update(&l[i]); $0.freeze = l }
    }
}

// MARK: Ship & review

struct ProjectShipTab: View, ProjectTabParts {
    let desk: ProjectSettingsDesk

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsSectionHeader(title: "Ship", symbol: "shippingbox")
            SettingsCard {
                ChatSettingsRow("Merge") {
                    MachineChoice(label: "Merge method", value: s.string("ship", "merge", "method"),
                                  choices: [(fallback("ship", "merge", "method") ?? "Default", nil)] + ProjectChoices.mergeMethods.map { ($0.capitalized, $0) }) { v in edit { $0.setString(v, "ship", "merge", "method") } }
                }
                ChatSettingsRow("Merges by itself", hint: "Once a shipped PR is ready") {
                    MachineChoice(label: "Auto merge", value: s.string("ship", "auto_merge"),
                                  choices: [(fallback("ship", "auto_merge") ?? "Default", nil), ("Never", "off"), ("Low risk", "low"), ("Medium, when review is required", "medium_when_review_required"), ("Low and medium", "medium")]) { v in
                        edit { $0.setString(v, "ship", "auto_merge") }
                    }
                }
                ChatSettingsRow("Merge queue") {
                    MachineChoice(label: "Merge queue", value: s.bool("ship", "merge", "queue"), choices: [(fallback("ship", "merge", "queue") ?? "Default", nil), ("On", true), ("Off", false)]) { v in
                        edit { $0.setBool(v, "ship", "merge", "queue") }
                    }
                }
                ChatSettingsRow("Release owners", hint: "GitHub logins", top: true) {
                    MachineTokensField(label: "Release owners", values: s.strings("ship", "release_owners") ?? [], placeholder: "Add a login") { l in edit { $0.setStrings(l, "ship", "release_owners") } }
                }
                ChatSettingsRow("Fix rounds", hint: "A PR's, before it asks you") {
                    MachineNumberField(label: "Fix rounds", value: s.number("ship", "max_fix_rounds"), unit: "rounds", fallback: fallback("ship", "max_fix_rounds")) { n in edit { $0.setInt(n.map { Int($0) }, "ship", "max_fix_rounds") } }
                }
            }
            SettingsSectionHeader(title: "Review", symbol: "text.magnifyingglass").padding(.top, 6)
            SettingsCard {
                ChatSettingsRow("A shard", hint: "Lines of diff a reviewer reads") {
                    MachineNumberField(label: "Shard lines", value: s.number("review", "shard_lines"), unit: "lines", fallback: fallback("review", "shard_lines"), width: 80) { n in edit { $0.setInt(n.map { Int($0) }, "review", "shard_lines") } }
                }
                ChatSettingsRow("Shards at most") {
                    MachineNumberField(label: "Shards at most", value: s.number("review", "max_shards"), unit: "shards", fallback: fallback("review", "max_shards")) { n in edit { $0.setInt(n.map { Int($0) }, "review", "max_shards") } }
                }
                ChatSettingsRow("Quiet for", hint: "Before a review loops back") {
                    MachineNumberField(label: "Quiet minutes", value: s.number("review", "quiet_minutes"), unit: "min", fallback: fallback("review", "quiet_minutes")) { n in edit { $0.setNumber(n, "review", "quiet_minutes") } }
                }
            }
        }
    }
}

// MARK: QA & evidence

struct ProjectQaTab: View, ProjectTabParts {
    let desk: ProjectSettingsDesk

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsSectionHeader(title: "QA targets", symbol: "safari")
            SettingsCard {
                ForEach(Array(s.qaTargets.enumerated()), id: \.offset) { i, t in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            MachineField(label: "QA target name", placeholder: "staging", value: t.name, width: 110) { v in change(i) { $0.name = v } }
                            MachineField(label: "QA target address", placeholder: "https://staging.example.com", value: t.url, mono: true) { v in change(i) { $0.url = v } }
                            Button { edit { var l = $0.qaTargets; l.remove(at: i); $0.qaTargets = l } } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                                .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Remove \(t.name)")
                        }
                        HStack(spacing: 6) {
                            MachineField(label: "QA target credential", placeholder: "env:QA_PASSWORD", value: t.credential ?? "", mono: true, width: 180) { v in change(i) { $0.credential = v.isEmpty ? nil : v } }
                            Text("a secret's name, never a value").font(.system(size: 11)).foregroundStyle(.secondary)
                            Spacer()
                            MachineChoice(label: "Driven twice", value: t.reentrant, choices: [("Driven twice: default", nil), ("Driven twice", true), ("Once only", false)]) { v in change(i) { $0.reentrant = v } }
                        }
                    }
                    .padding(.horizontal, 14).padding(.vertical, 8)
                }
                Button("Add a target") { edit { $0.qaTargets = $0.qaTargets + [ProjectQaTarget(name: "", url: "")] } }
                    .buttonStyle(InspectorButtonStyle(tone: .grey)).padding(.horizontal, 14).padding(.vertical, 8)
            }
            SettingsSectionHeader(title: "Evidence", symbol: "film").padding(.top, 6)
            SettingsCard {
                ChatSettingsRow("Kept for", hint: "0 never sweeps it") {
                    MachineNumberField(label: "Evidence kept", value: s.number("evidence", "retention_days"), unit: "days", fallback: fallback("evidence", "retention_days") ?? "The Harness's") { n in edit { $0.setInt(n.map { Int($0) }, "evidence", "retention_days") } }
                }
                ChatSettingsRow("Video up to") {
                    MachineNumberField(label: "Video budget", value: s.number("evidence", "video_budget_s"), unit: "s", fallback: fallback("evidence", "video_budget_s")) { n in edit { $0.setInt(n.map { Int($0) }, "evidence", "video_budget_s") } }
                }
                ChatSettingsRow("Stored") {
                    MachineChoice(label: "Evidence stored", value: s.string("evidence", "storage"), choices: [(fallback("evidence", "storage") ?? "Default", nil), ("On the release", "release_asset"), ("On the Harness", "local")]) { v in
                        edit { $0.setString(v, "evidence", "storage") }
                    }
                }
            }
            SettingsSectionHeader(title: "Design", symbol: "paintpalette").padding(.top, 6)
            SettingsCard {
                ChatSettingsRow("Designer agents") {
                    MachineChoice(label: "Designer agents", value: s.designOff ? "off" : s["design"] == nil ? nil : "on", choices: [("Default", nil), ("On", "on"), ("Off", "off")]) { v in
                        edit { $0["design"] = v == "off" ? .string("off") : v == "on" ? (s.designOff || s["design"] == nil ? .object([:]) : s["design"]) : nil }
                    }
                }
                if !s.designOff {
                    ChatSettingsRow("Accessibility", hint: "WCAG level and mode") {
                        MachineChoice(label: "WCAG level", value: s.string("design", "a11y", "level"), choices: [("AA", nil), ("AAA", "AAA")]) { v in edit { $0.setString(v, "design", "a11y", "level") } }
                        MachineChoice(label: "Audit", value: s.string("design", "a11y", "mode"), choices: [("Gates", nil), ("Advises", "advisory")]) { v in edit { $0.setString(v, "design", "a11y", "mode") } }
                    }
                }
            }
        }
    }

    private func change(_ i: Int, _ update: @escaping (inout ProjectQaTarget) -> Void) {
        edit { var l = $0.qaTargets; guard l.indices.contains(i) else { return }; update(&l[i]); $0.qaTargets = l }
    }
}

// MARK: Compliance

struct ProjectComplianceTab: View, ProjectTabParts {
    let desk: ProjectSettingsDesk

    nonisolated static func title(_ regime: String) -> String {
        switch regime {
        case "soc2": "SOC 2"
        case "hipaa": "HIPAA"
        case "gdpr": "GDPR"
        case "lgpd": "LGPD"
        case "us_privacy": "US privacy"
        default: regime
        }
    }

    var body: some View {
        let on = Set(s.strings("compliance") ?? [])
        VStack(alignment: .leading, spacing: 12) {
            SettingsSectionHeader(title: "Regimes it answers to", symbol: "checkmark.shield")
            SettingsCard {
                ForEach(ProjectChoices.regimes, id: \.self) { r in
                    SettingsToggleRow(title: Self.title(r), isOn: Binding(get: { on.contains(r) }, set: { yes in
                        edit { $0.setStrings(ProjectChoices.regimes.filter { $0 == r ? yes : on.contains($0) }, "compliance") }
                    }))
                }
            }
            SettingsFootnote(text: "Each makes the compliance review run that regime's reviewer.")
        }
    }
}

// MARK: Advanced

struct ProjectAdvancedTab: View, ProjectTabParts {
    let desk: ProjectSettingsDesk
    @Binding var text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SettingsSectionHeader(title: "The other sections", symbol: "curlybraces")
            Text("Tickets, conversation, dedup, triage, scoring, plan, size, build, sandbox, verify, learning, economy, gates and anything newer, as JSON with luna.yaml's keys. The Harness checks it before saving.")
                .font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $text)
                .font(.system(size: 11.5, design: .monospaced))
                .scrollContentBackground(.hidden).padding(8)
                .frame(minHeight: 340)
                .background(SettingsTheme.card, in: .rect(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.14)))
                .accessibilityLabel("Advanced settings, JSON")
        }
    }
}
