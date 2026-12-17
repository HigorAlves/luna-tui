import SwiftUI
import LunaDesign
import LunaMachine

/// Settings → Machine → Projects: every repository the machine knows (its repo map, its clones, any with
/// settings), each with its prefix and colour, where its settings came from and what stops it. Add links or
/// clones one; a row opens its modal. Keys on the registry: j/k, o or ↩, n.
struct ProjectsPane: View {
    let desk: ProjectDesk
    let budgets: BudgetDesk
    /// Why nothing can be changed now; nil while the machine is there.
    var off: String? = nil
    /// A snapshot's pick.
    @State var picked: String?
    @State private var adding = false
    @State private var opened: MachineProject?
    /// The project being switched, and why the last switch was refused.
    @State private var switching: String?
    @State private var switchRefused: (id: String, why: String)?
    @State private var keys = KeyDesk()

    private var list: [MachineProject] { desk.projects ?? [] }
    private var one: MachineProject? { list.first { $0.id == picked } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                MachinePaneLead(text: "Every repository the Harness knows. Its settings live on the Harness; a repository's luna.yaml is read once, when it is first seen.")
                Spacer(minLength: 12)
                Button { adding = true } label: { HStack(spacing: 6) { Text("Add a project…"); InspectorKeycap(keys: ProjectListKeys.keycap(.add), onAccent: off == nil) } }
                    .buttonStyle(InspectorButtonStyle(tone: off == nil ? .primary : .grey)).disabled(off != nil)
                    .help(off ?? "Link a repository the Harness has, or clone one")
            }
            if let problem = desk.problem {
                MachineAwayStrip(off: "The projects can't be read", detail: problem)
            }
            SettingsCard {
                if desk.projects == nil {
                    note(desk.problem == nil ? "Reading…" : "Nothing was read yet.")
                } else if list.isEmpty {
                    note("No project yet. Add one by its GitHub link.")
                } else {
                    ForEach(list) { row($0) }
                }
            }
            KeyFooter(desk: keys)
        }
        .surfaceKeys(keys, source, enabled: !adding && opened == nil)
        .task { await desk.load() }
        .onChange(of: list.map(\.id)) { _, ids in if picked.map({ !ids.contains($0) }) ?? true { picked = ids.first } }
        .onAppear { if picked == nil { picked = list.first?.id } }
        .sheet(isPresented: $adding) { ProjectAddSheet(desk: desk, close: { adding = false }, off: off) }
        .sheet(item: $opened) { p in
            ProjectSettingsSheet(desk: desk.opening(p), close: { opened = nil; desk.closed() }, away: off)
        }
    }

    private var source: KeySource {
        KeySource([.surface(ProjectListKeys.self, facts: { ProjectListKeys.Facts(picked: one != nil, hasRows: !list.isEmpty, off: off) },
                            run: { action, _ in run(action) })])
    }

    private func run(_ action: ProjectListKeys.Action) {
        switch action {
        case .add: adding = true
        case .open: opened = one
        case .up: step(-1)
        case .down: step(1)
        }
    }

    private func step(_ by: Int) {
        guard !list.isEmpty else { return }
        let at = list.firstIndex { $0.id == picked } ?? (by > 0 ? -1 : list.count)
        picked = list[min(max(at + by, 0), list.count - 1)].id
    }

    /// A project's row and its switch: on, the Harness works on it; off, it starts nothing new there and its tickets leave
    /// the board until picked in the Filter. Sent on the project's rev, only from this click.
    private func row(_ p: MachineProject) -> some View {
        HStack(alignment: .top, spacing: 0) {
            opener(p)
            Toggle(isOn: Binding(get: { p.active }, set: { on in toggle(p, on) })) { EmptyView() }
                .toggleStyle(.switch).controlSize(.mini).labelsHidden()
                .disabled(off != nil || switching == p.id)
                .help(off ?? (p.active ? "On: the Harness works on it. Switch off to stop new work and hide its tickets." : "Off: no intake, no automatic runs, no PR watch. Its tickets stay."))
                .accessibilityLabel("\(p.slug) active")
                .padding(.top, 9).padding(.trailing, 12)
        }
        .opacity(p.active ? 1 : 0.6)
    }

    private func toggle(_ p: MachineProject, _ on: Bool) {
        switching = p.id
        switchRefused = nil
        Task {
            if let why = await desk.setActive(p, on) { switchRefused = (p.id, why) }
            switching = nil
        }
    }

    private func opener(_ p: MachineProject) -> some View {
        Button { picked = p.id; opened = p } label: {
            HStack(alignment: .top, spacing: 10) {
                Circle().fill(Color(hex: BoardPalette.hex(Int(p.hue ?? 0)))).frame(width: 10, height: 10).padding(.top, 4)
                    .opacity(p.hue == nil ? 0.35 : 1).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(p.slug).font(.system(size: 12.5, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                        if let prefix = p.prefix { GitTag(text: prefix, hex: nil) }
                    }
                    Text(p.active ? Self.facts(p) : "Switched off · " + Self.facts(p)).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    if let refused = switchRefused, refused.id == p.id {
                        Text(refused.why).font(.system(size: 11)).foregroundStyle(InspectorInk.removed).fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(p.problems, id: \.code) { problem in
                        HStack(alignment: .firstTextBaseline, spacing: 5) {
                            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 9.5)).foregroundStyle(InspectorInk.approval).accessibilityHidden(true)
                            Text(problem.message).font(.system(size: 11)).foregroundStyle(GitInk.strong).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(.tertiary).padding(.top, 4).accessibilityHidden(true)
            }
            .padding(.horizontal, 14).padding(.vertical, 9)
            .background(picked == p.id ? SettingsTheme.accent.opacity(0.12) : .clear)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(p.slug), \(Self.facts(p))")
        .accessibilityHint("Opens its settings")
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 12)).foregroundStyle(.secondary).padding(.horizontal, 14).padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// "Imported from luna.yaml Nov 30 · linked on the Harness".
    nonisolated static func facts(_ p: MachineProject) -> String {
        [source(p.settings), checkout(p.checkout)].joined(separator: " · ")
    }

    nonisolated static func source(_ s: MachineProject.SettingsFacts) -> String {
        switch s.source {
        case .imported: "Imported from luna.yaml" + (s.importedAt.flatMap(Self.day).map { " " + $0 } ?? "")
        case .setup: "Proposed by setup"
        case .person: "Set here"
        case .none, .unknown: "No settings yet: the Harness's defaults apply"
        }
    }

    nonisolated static func checkout(_ c: MachineProject.Checkout) -> String {
        c.cloned ? "cloned on the Harness" : c.linked ? "linked on the Harness" : "not on the Harness"
    }

    /// "Nov 30".
    nonisolated static func day(_ iso: String) -> String? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let date = f.date(from: iso) ?? ISO8601DateFormatter().date(from: iso)
        guard let date else { return nil }
        let out = DateFormatter()
        out.locale = Locale(identifier: "en_GB")
        out.dateFormat = "MMM d"
        return out.string(from: date)
    }
}

/// Add a project, as Sessions' Open project lists repositories (`NewProjectSheet`): the ones found on this Mac
/// (`RepoDiscovery`, read as the sheet opens, under the folder you look in), grouped, searchable, each by its GitHub
/// remote, the ones already a project marked; or one typed by its link. Linked (the Harness has it) or cloned there.
/// Nothing is sent until Add.
struct ProjectAddSheet: View {
    let desk: ProjectDesk
    let close: () -> Void
    /// Why nothing can be added now (the machine can't be reached); nil while it can.
    var off: String? = nil
    @State private var root = RepoDiscovery.root(defaults: HookServer.isTestHost ? nil : .standard)
    @State private var repos: [RepoDiscovery.Repo]? = nil
    @State private var query = ""
    @State private var picked: String?
    @State private var typed = ""
    @State private var clone = false
    @State private var refused: String?

    /// What a folder on this Mac can be: added by its GitHub remote, already a project, or none (no GitHub remote).
    enum Pick: Equatable, Sendable { case add(String), project(String), noRemote }

    nonisolated static func pick(_ r: RepoDiscovery.Repo, projects: [String]) -> Pick {
        guard let remote = r.remote else { return .noRemote }
        return projects.contains { $0.caseInsensitiveCompare(remote) == .orderedSame } ? .project(remote) : .add(remote)
    }

    /// The repository Add sends: the one typed, else the folder picked.
    nonisolated static func repository(typed: String, picked: String?) -> String? {
        typed.trimmingCharacters(in: .whitespaces).isEmpty ? picked : ProjectDesk.repo(typed)
    }

    private var known: [String] { (desk.projects ?? []).map(\.repo) }
    private var pickedRemote: String? {
        guard let r = repos?.first(where: { $0.path == picked }), case .add(let remote) = Self.pick(r, projects: known) else { return nil }
        return remote
    }
    private var chosen: String? { Self.repository(typed: typed, picked: pickedRemote) }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Text("Add a project").font(.system(size: 14, weight: .bold))
                    Spacer()
                    Text("Looking in").font(.system(size: 11.5)).foregroundStyle(.secondary)
                    Text((root.path as NSString).abbreviatingWithTildeInPath).font(.system(size: 11.5, design: .monospaced))
                    Button("Change") { changeRoot() }.buttonStyle(.plain).font(.system(size: 11.5)).foregroundStyle(SettingsTheme.accent)
                }
                SidebarSearchField(text: $query, prompt: "Find a repository")
            }
            .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 10)
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    if let repos {
                        if repos.isEmpty {
                            Text("No repositories in \((root.path as NSString).abbreviatingWithTildeInPath). Change where to look, or type its GitHub link below.")
                                .font(.system(size: 12)).foregroundStyle(.secondary).padding(10)
                        }
                        ForEach(Array(NewProjectSheet.groups(repos, query: query).enumerated()), id: \.offset) { _, g in
                            if let group = g.group {
                                Text("\(group)/").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                                    .padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 4)
                            }
                            ForEach(g.repos) { r in row(r) }
                        }
                    } else {
                        HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Looking…").foregroundStyle(.secondary) }
                            .font(.system(size: 12)).padding(10)
                    }
                }
                .padding(.horizontal, 6).padding(.bottom, 6)
            }
            .frame(minHeight: 220, maxHeight: 360)
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Text("Or by its link").font(.system(size: 12)).foregroundStyle(.secondary).frame(width: 92, alignment: .leading)
                    TextField("owner/name or its github.com link", text: $typed).textFieldStyle(.roundedBorder).font(.system(size: 12.5))
                        .onSubmit(add).accessibilityLabel("Repository")
                }
                VStack(alignment: .leading, spacing: 0) {
                    choice(false, "The Harness has it", "Link a repository already in its repo map or under its folder.")
                    choice(true, "Clone it on the Harness", "The Harness clones it from GitHub with the account chosen for it.")
                }
                .background(SettingsTheme.tile, in: .rect(cornerRadius: 10, style: .continuous))
                if let off { Text(off).font(.system(size: 11.5)).foregroundStyle(InspectorInk.approval) }
                if let refused {
                    Text(refused).font(.system(size: 11.5)).foregroundStyle(InspectorInk.removed).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .overlay(alignment: .top) { Rectangle().fill(WindowChrome.hairline).frame(height: 1) }
            HStack(spacing: 8) {
                Text(chosen.map { "Adds github.com/\($0)" } ?? "Nothing is added until you press it.").font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", action: close).buttonStyle(InspectorButtonStyle(tone: .grey)).keyboardShortcut(.cancelAction)
                Button(desk.isAdding ? "Adding…" : clone ? "Clone and add" : "Add", action: add)
                    .buttonStyle(InspectorButtonStyle(tone: off == nil ? .primary : .grey))
                    .disabled(chosen == nil || desk.isAdding || off != nil)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .overlay(alignment: .top) { Rectangle().fill(WindowChrome.hairline).frame(height: 1) }
        }
        .frame(width: 600)
        .background(SettingsTheme.page)
        .task(id: root) { await scan() }
    }

    /// One folder found: its name and GitHub remote; already a project, or no remote, can't be picked.
    private func row(_ r: RepoDiscovery.Repo) -> some View {
        let pick = Self.pick(r, projects: known)
        let on = picked == r.path && typed.trimmingCharacters(in: .whitespaces).isEmpty
        let detail: String = switch pick {
        case .add(let remote): "\(remote) · \(RepoDiscovery.line(r))"
        case .project(let remote): "\(remote) · already a project"
        case .noRemote: "no GitHub remote"
        }
        let can = if case .add = pick { true } else { false }
        return Button { picked = r.path; typed = "" } label: {
            HStack(spacing: 10) {
                Image(systemName: can ? "folder" : pick == .noRemote ? "folder.badge.questionmark" : "checkmark.circle")
                    .font(.system(size: 13)).foregroundStyle(on ? SettingsTheme.accent : Color.secondary)
                Text(r.name).font(.system(size: 12.5, weight: on ? .semibold : .regular))
                Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 6)
                if on { Image(systemName: "checkmark").font(.system(size: 12, weight: .semibold)).foregroundStyle(SettingsTheme.accent) }
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(on ? SettingsTheme.accentWash : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!can)
        .opacity(can ? 1 : 0.55)
        .help(r.path)
    }

    private func scan() async {
        repos = nil
        let at = root
        let found = await Task.detached(priority: .userInitiated) { RepoDiscovery.scan(at) }.value
        repos = found
        if picked == nil { picked = found.first { if case .add = Self.pick($0, projects: known) { true } else { false } }?.path }
    }

    private func changeRoot() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = false
        panel.message = "Where your repositories live: directly in it, or one or two folders down"
        panel.prompt = "Look here"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if !HookServer.isTestHost { RepoDiscovery.setRoot(url) }
        picked = nil
        root = url
    }

    private func choice(_ value: Bool, _ title: String, _ detail: String) -> some View {
        Button { clone = value } label: {
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                Image(systemName: clone == value ? "largecircle.fill.circle" : "circle").font(.system(size: 12))
                    .foregroundStyle(clone == value ? SettingsTheme.accent : Color.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: 12.5))
                    Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12).padding(.vertical, 8).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(clone == value ? .isSelected : [])
    }

    private func add() {
        guard let repo = chosen, !desk.isAdding, off == nil else { return }
        refused = nil
        Task {
            if let why = await desk.add(repo, clone: clone) { refused = why } else { close() }
        }
    }
}
