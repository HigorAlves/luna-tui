import Foundation
import Observation

// MARK: - ProjectDesk
// Every repository the machine knows, as Settings → Machine → Projects lists
// them, and Add (link or clone, from a click). `project.changed` reads the list
// again. Nothing is sent by itself.

@MainActor
@Observable
public final class ProjectDesk {
    public private(set) var projects: [MachineProject]?
    public private(set) var isLoading = false
    public private(set) var problem: String?
    public private(set) var isAdding = false
    /// The project whose settings are open, told of its changes.
    public private(set) var open: ProjectSettingsDesk?

    @ObservationIgnored private let client: @MainActor () -> MachineClient
    @ObservationIgnored private let newKey: () -> String
    @ObservationIgnored private var forgotten = 0

    public init(client: @escaping @MainActor () -> MachineClient, newKey: @escaping () -> String = { UUID().uuidString }) {
        self.client = client
        self.newKey = newKey
    }

    public func load() async {
        let asked = forgotten
        isLoading = true
        defer { if asked == forgotten { isLoading = false } }
        do {
            let read = try await client().projects()
            guard asked == forgotten else { return }
            projects = read.sorted { $0.slug.localizedCaseInsensitiveCompare($1.slug) == .orderedAscending }
            problem = nil
        } catch {
            guard asked == forgotten else { return }
            problem = SettingsAreaDesk.words(error)
        }
    }

    /// "owner/name", a github.com link, or "github.com/owner/name", as "owner/name"; nil for anything else.
    public nonisolated static func repo(_ typed: String) -> String? {
        var text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["https://", "http://", "git@github.com:", "ssh://git@"] where text.lowercased().hasPrefix(prefix) { text.removeFirst(prefix.count) }
        if text.lowercased().hasPrefix("github.com/") { text.removeFirst("github.com/".count) }
        if text.hasSuffix(".git") { text.removeLast(4) }
        while text.hasSuffix("/") { text.removeLast() }
        let parts = text.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        guard parts.count == 2, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && $0.unicodeScalars.allSatisfy(allowed.contains) }) else { return nil }
        return parts.joined(separator: "/")
    }

    /// Links or clones it; why not, in the machine's words, else nil.
    public func add(_ typed: String, clone: Bool) async -> String? {
        guard let repo = Self.repo(typed) else { return "Write it as owner/name, or paste its github.com link." }
        guard !isAdding else { return nil }
        isAdding = true
        defer { isAdding = false }
        do {
            let made = try await client().addProject(repo: repo, clone: clone, key: newKey())
            var list = projects ?? []
            list.removeAll { $0.id == made.id }
            list.append(made)
            projects = list.sorted { $0.slug.localizedCaseInsensitiveCompare($1.slug) == .orderedAscending }
            return nil
        } catch {
            return SettingsAreaDesk.words(error)
        }
    }

    /// Switches a project on or off on its rev; the machine's answer is kept. Why not, in the machine's words, else nil
    /// (a 409 reads the list again, so the switch shows what the machine has).
    public func setActive(_ project: MachineProject, _ on: Bool) async -> String? {
        do {
            let kept = try await client().patchProject(project.id, MachineProjectPatch(active: on), rev: project.rev)
            if var list = projects, let i = list.firstIndex(where: { $0.id == kept.id }) { list[i] = kept; projects = list }
            return nil
        } catch {
            if (error as? MachineError)?.code == "stale_rev" { await load() }
            return SettingsAreaDesk.words(error)
        }
    }

    /// The settings of one project, read when shown.
    public func opening(_ project: MachineProject) -> ProjectSettingsDesk {
        if let open, open.project.id == project.id { return open }
        let desk = ProjectSettingsDesk(project: project, client: client)
        open = desk
        return desk
    }

    public func closed() { open = nil }

    /// A project changed on the machine: the list again, and the open one's settings.
    public func heard(_ change: MachineChange) {
        guard change.area == .project else { return }
        Task { await load() }
        if let open, change.id == nil || change.id == open.project.id {
            Task { await open.heardChanged(projects?.first { $0.id == open.project.id }) }
        }
    }

    public func forget() {
        forgotten += 1
        projects = nil
        problem = nil
        // An answer for the open one, asked of the machine before, lands nowhere.
        open?.forget()
        open = nil
        isLoading = false
    }
}

// MARK: - ProjectSettingsDesk
// One project's modal: the settings (luna.yaml's keys), the project's own fields,
// Luna's session choices for it (the planner project's `client`) and its month's
// budget, all edited here and all sent from the one Save, each on its own rev, in
// that order; one the machine refuses stops the rest, shown, with the draft kept.
// The machine's 422 is shown by path; a 409 `stale_rev` adopts the machine's
// version and says so. The Advanced text is checked by the machine before it is
// saved. A secret is written and removed, never read.

@MainActor
@Observable
public final class ProjectSettingsDesk {
    public private(set) var project: MachineProject
    public private(set) var read: ProjectSettingsRead?
    public private(set) var draft: ProjectSettings?
    /// The project's own fields, its session choices and its budget as edited.
    public var fields: Fields
    /// What they were when read: `fields` against it is what Save sends.
    public private(set) var base: Fields
    /// The planner's project, its `client` and the machine's recipes, as read; nil until they were.
    public private(set) var planner: PlannerProject?
    public private(set) var recipes: [PlannerRecipe] = []
    private var budgetRow: MachineBudget?
    /// Why the planner's part (session choices, recipes, budget) couldn't be read.
    public private(set) var extrasProblem: String?
    public private(set) var isLoading = false
    public private(set) var isSaving = false
    public private(set) var issues: [ProjectSettingsIssue] = []
    public private(set) var problem: String?
    /// One line that says what just happened ("Imported from luna.yaml.", the machine's version taken).
    public private(set) var notice: String?
    /// The settings changed on the machine while an edit is open here.
    public private(set) var changedThere = false
    /// The last Prove checks (`POST /repos/config/prove`), as the machine says it now.
    public private(set) var proof: ConfigProof?
    public private(set) var proveProblem: String?

    /// What a session Luna starts for the project runs with: the planner project's `client`.
    public struct Session: Equatable, Sendable {
        public var engine, model, mode, effort, worktree: String?
        /// A built-in or plugin recipe's id (a machine recipe is the project's `recipeId`).
        public var recipe: String?
        /// Nil: the default.
        public var maxRuns: Int?
        public init() {}
        init(_ client: [String: WireValue]?) {
            guard let o = client else { return }
            (engine, model, mode, effort, worktree, recipe) = (o["engine"]?.string, o["model"]?.string, o["mode"]?.string, o["effort"]?.string, o["worktree"]?.string, o["recipe"]?.string)
            maxRuns = o["maxRuns"]?.int
        }

        /// `old` with these laid over it: a key Luna doesn't know stays, an empty one goes.
        func object(over old: [String: WireValue]?) -> WireValue {
            var o = old ?? [:]
            for (key, value) in [("engine", engine), ("model", model), ("mode", mode), ("effort", effort), ("worktree", worktree), ("recipe", recipe)] {
                o[key] = value.map(WireValue.string)
            }
            o["maxRuns"] = maxRuns.map(WireValue.int)
            return .object(o)
        }
    }

    public struct Fields: Equatable, Sendable {
        public var name: String
        public var prefix: String
        public var hue: Double?
        /// A machine recipe's uuid, or nil.
        public var recipeId: String?
        public var budget: Double?
        public var session: Session
        public init(_ p: MachineProject, planner: PlannerProject? = nil, budget: MachineBudget? = nil) {
            (name, prefix, hue, recipeId) = (p.name, p.prefix ?? "", p.hue, p.recipeId)
            self.budget = budget?.limitUsd
            session = Session(planner?.client)
        }
    }

    @ObservationIgnored private let client: @MainActor () -> MachineClient
    @ObservationIgnored private var forgotten = 0

    public init(project: MachineProject, client: @escaping @MainActor () -> MachineClient) {
        self.project = project
        self.client = client
        let start = Fields(project)
        base = start
        fields = start
    }

    public var shown: ProjectSettings { draft ?? read?.values ?? ProjectSettings() }
    public var effective: ProjectSettings { read?.effective ?? ProjectSettings() }
    public var isDirty: Bool { (draft != nil && draft != read?.values) || fields != base }
    public var isRead: Bool { read != nil }
    /// The planner's part was read, so its fields may be edited.
    public var hasExtras: Bool { planner != nil }

    public func load() async {
        let asked = forgotten
        isLoading = true
        defer { if asked == forgotten { isLoading = false } }
        do {
            let answer = try await client().projectSettings(project.id)
            guard asked == forgotten else { return }
            read = answer
            problem = nil
        } catch {
            guard asked == forgotten else { return }
            problem = SettingsAreaDesk.words(error)
        }
        await loadExtras(asked)
    }

    /// The planner's project (its client), the machine's recipes and the month's budget, read each on its own.
    private func loadExtras(_ asked: Int) async {
        do {
            let c = client()
            let projects: [PlannerProject] = try await c.planner(PlannerProject.self)
            let recipes: [PlannerRecipe] = try await c.planner(PlannerRecipe.self)
            let budgets = try await c.budgets()
            guard asked == forgotten else { return }
            planner = projects.first { $0.id == project.id }
            self.recipes = recipes.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            budgetRow = budgets.first { $0.scope == .project && $0.id == project.id } ?? MachineBudget.none(project: project.id)
            extrasProblem = planner == nil ? "The Harness's planner has no such project." : nil
            // Laid under what is typed only when nothing of it was.
            let fresh = Fields(project, planner: planner, budget: budgetRow)
            if fields == base { fields = fresh }
            else { fields.session = fields.session == base.session ? fresh.session : fields.session; if fields.budget == base.budget { fields.budget = fresh.budget } }
            base = fresh
        } catch {
            guard asked == forgotten else { return }
            extrasProblem = SettingsAreaDesk.words(error)
        }
    }

    public func edit(_ change: (inout ProjectSettings) -> Void) {
        guard read != nil else { return }
        var next = shown
        change(&next)
        draft = next == read?.values ? nil : next
        notice = nil
        issues = []
    }

    public func discard() {
        draft = nil
        fields = base
        issues = []
        problem = nil
        changedThere = false
    }

    /// What the save would send: a merge patch over the values read.
    public var patch: [String: WireValue] {
        guard let read, let draft else { return [:] }
        return MergePatch.diff(from: read.values.values, to: Self.sendable(draft).values)
    }

    /// The machine refuses `jira.intake` without a `jql`, and reads an empty one as taking nothing in: an intake
    /// left with no JQL (Take in cleared, or an Every typed first) is sent as no intake. The draft keeps what was typed.
    nonisolated static func sendable(_ settings: ProjectSettings) -> ProjectSettings {
        var out = settings
        let jql = settings.string("jira", "intake", "jql")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if settings["jira", "intake"] != nil, jql.isEmpty { out["jira", "intake"] = nil }
        return out
    }

    /// The parts of one Save, in the order they are sent.
    private enum Step: String, CaseIterable {
        case project = "the project's fields", settings = "settings", session = "session choices", budget = "budget"
    }

    /// How a step went: sent, nothing to send, or why it stopped the Save (the machine's refusal, or its newer version taken).
    private enum Result { case sent, nothing, refused(String), adopted(String) }

    /// The steps that have something to send.
    private var waiting: [Step] {
        var out: [Step] = []
        if fields.name.trimmingCharacters(in: .whitespaces) != base.name && !fields.name.trimmingCharacters(in: .whitespaces).isEmpty
            || fields.prefix != base.prefix || fields.hue != base.hue || fields.recipeId != base.recipeId { out.append(.project) }
        if !patch.isEmpty { out.append(.settings) }
        if fields.session != base.session, planner != nil { out.append(.session) }
        if fields.budget != base.budget { out.append(.budget) }
        return out
    }

    /// Sends the project's fields, the settings, the session choices and the budget, each on its own rev, in that
    /// order. True once all were kept; one refused or found changed stops the rest, keeps what was typed for them,
    /// and says what was saved and what wasn't.
    @discardableResult
    public func save() async -> Bool {
        guard let read, !isSaving else { return false }
        let asked = forgotten
        isSaving = true
        defer { if asked == forgotten { isSaving = false } }
        issues = []
        problem = nil
        notice = nil
        let c = client()
        let pending = waiting
        var kept: [Step] = []
        for step in Step.allCases where pending.contains(step) {
            let result: Result
            switch step {
            case .project: result = await saveProject(c, asked)
            case .settings: result = await saveSettings(c, read, asked)
            case .session: result = await saveClient(c, asked)
            case .budget: result = await saveBudget(c, asked)
            }
            guard asked == forgotten else { return false }
            switch result {
            case .sent, .nothing: kept.append(step)
            case .refused(let why):
                problem = why
                notice = Self.outcome(kept: kept, stopped: step, pending: pending, why: nil)
                return false
            case .adopted(let why):
                notice = Self.outcome(kept: kept, stopped: step, pending: pending, why: why)
                return false
            }
        }
        return true
    }

    /// "Saved: settings. Not saved: session choices, budget (it changed on the Harness meanwhile…)."
    nonisolated static func outcome(kept: [String], notSaved: [String], why: String?) -> String {
        var parts: [String] = []
        if !kept.isEmpty { parts.append("Saved: " + kept.joined(separator: ", ") + ".") }
        parts.append("Not saved: " + notSaved.joined(separator: ", ") + (why.map { " (\($0))" } ?? "") + ".")
        return parts.joined(separator: " ")
    }

    private nonisolated static func outcome(kept: [Step], stopped: Step, pending: [Step], why: String?) -> String {
        let after = pending.drop { $0 != stopped }.map(\.rawValue)
        return outcome(kept: kept.map(\.rawValue), notSaved: after, why: why)
    }

    private func saveProject(_ c: MachineClient, _ asked: Int) async -> Result {
        var p = MachineProjectPatch()
        let name = fields.name.trimmingCharacters(in: .whitespaces)
        if name != base.name, !name.isEmpty { p.name = name }
        if fields.prefix != base.prefix { p.prefix = .some(fields.prefix.isEmpty ? nil : fields.prefix) }
        if fields.hue != base.hue { p.hue = .some(fields.hue) }
        if fields.recipeId != base.recipeId { p.recipeId = .some(fields.recipeId) }
        guard !p.isEmpty else { return .nothing }
        do {
            let kept = try await c.patchProject(project.id, p, rev: project.rev)
            project = kept
            adoptProjectFields(kept)
            return .sent
        } catch let error as MachineError {
            if case .staleRev = error.refusal, let now = error.current(as: MachineProject.self) {
                // Only the project's own fields are the machine's now: what is typed for the other parts stays.
                project = now
                adoptProjectFields(now)
                return .adopted("the project's name, prefix, colour or recipe changed on the Harness meanwhile; Luna shows its version")
            }
            return .refused(error.message)
        } catch {
            return .refused(SettingsAreaDesk.words(error))
        }
    }

    private func adoptProjectFields(_ p: MachineProject) {
        (base.name, base.prefix, base.hue, base.recipeId) = (p.name, p.prefix ?? "", p.hue, p.recipeId)
        (fields.name, fields.prefix, fields.hue, fields.recipeId) = (base.name, base.prefix, base.hue, base.recipeId)
    }

    private func saveSettings(_ c: MachineClient, _ read: ProjectSettingsRead, _ asked: Int) async -> Result {
        let patch = self.patch
        guard !patch.isEmpty else { draft = nil; return .nothing }
        do {
            switch try await c.patchProjectSettings(project.id, patch, rev: read.rev) {
            case .saved(let now):
                self.read = now
                draft = nil
                changedThere = false
                return .sent
            case .invalid(let found):
                issues = found
                return .adopted("the Harness refused some settings: they are marked, and what you typed stays")
            }
        } catch let error as MachineError {
            if case .staleRev = error.refusal {
                if let now = error.current(as: ProjectSettingsRead.self) { self.read = now } else { await load() }
                draft = nil
                changedThere = false
                return .adopted("the settings changed on the Harness meanwhile; Luna shows its version")
            }
            return .refused(error.message)
        } catch {
            return .refused(SettingsAreaDesk.words(error))
        }
    }

    /// The session choices are the planner project's `client`, kept whole on the planner project's own seq.
    private func saveClient(_ c: MachineClient, _ asked: Int) async -> Result {
        guard let planner else { return .nothing }
        let value = fields.session.object(over: planner.client)
        if let why = ClientData.refusal(value, what: "This project's session choices") { return .refused(why) }
        do {
            // The planner project's seq moved if its name or prefix was just saved: read it as it is.
            let now: PlannerProject = try await c.planner(PlannerProject.self).first { $0.id == project.id } ?? planner
            let kept: PlannerProject = try await c.edit(PlannerProject.self, id: project.id, ["client": value], seq: now.seq ?? 0)
            self.planner = kept
            base.session = Session(kept.client)
            fields.session = base.session
            return .sent
        } catch let error as MachineError {
            if case .staleSeq = error.refusal {
                await loadExtras(forgotten)
                fields.session = base.session
                return .adopted("the session choices changed on the Harness meanwhile; Luna shows its version")
            }
            return .refused(error.message)
        } catch {
            return .refused(SettingsAreaDesk.words(error))
        }
    }

    private func saveBudget(_ c: MachineClient, _ asked: Int) async -> Result {
        do {
            let kept = try await c.setBudget(.project, project.id, limitUsd: fields.budget, rev: budgetRow?.rev ?? 0)
            budgetRow = kept
            base.budget = kept.limitUsd
            fields.budget = kept.limitUsd
            return .sent
        } catch let error as MachineError {
            switch error.refusal {
            case .staleRev?, .staleSeq?:
                if let now = error.current(as: MachineBudget.self) { budgetRow = now } else if let rows = try? await c.budgets() {
                    budgetRow = rows.first { $0.scope == .project && $0.id == project.id } ?? MachineBudget.none(project: project.id)
                }
                base.budget = budgetRow?.limitUsd
                fields.budget = base.budget
                return .adopted("the budget changed on the Harness meanwhile; Luna shows its limit")
            default: return .refused(error.message)
            }
        } catch {
            return .refused(SettingsAreaDesk.words(error))
        }
    }

    /// The machine's word on `settings`, nothing saved; nil when it couldn't be asked (then `problem` says why).
    public func check(_ settings: ProjectSettings) async -> ProjectSettingsCheck? {
        do {
            let answer = try await client().checkProjectSettings(project.id, values: settings.values)
            issues = answer.issues
            return answer
        } catch {
            problem = SettingsAreaDesk.words(error)
            return nil
        }
    }

    /// The Advanced text read and checked by the machine against the settings shown, saving nothing: whether it
    /// passes; its issues are in `issues` and a failure to ask in `problem`.
    public func checkAdvanced(_ text: String) async -> Bool {
        switch ProjectSettings.sections(text) {
        case .failure(let why):
            issues = [ProjectSettingsIssue(path: [], message: why.words)]
            return false
        case .success(let sections):
            guard let answer = await check(shown.replacingAdvanced(sections)) else { return false }
            return answer.ok && answer.issues.isEmpty
        }
    }

    /// The Advanced text checked by the machine and, once it passes, saved: only that part, and only while nothing
    /// else is waiting (the rest of the edit is Save's).
    @discardableResult
    public func saveAdvanced(_ text: String) async -> Bool {
        guard !isDirty, await checkAdvanced(text), case .success(let sections) = ProjectSettings.sections(text) else { return false }
        edit { $0 = $0.replacingAdvanced(sections) }
        return await save()
    }

    public func importFile() async {
        await replace(notice: "Imported from the repository's luna.yaml.") { try await $0.importProjectSettings($1) }
    }

    public func reset() async {
        await replace(notice: "Reset: the Harness's defaults apply.") { try await $0.resetProjectSettings($1) }
    }

    private func replace(notice said: String, _ call: (MachineClient, String) async throws -> ProjectSettingsRead) async {
        let asked = forgotten
        isSaving = true
        defer { if asked == forgotten { isSaving = false } }
        do {
            let now = try await call(client(), project.id)
            guard asked == forgotten else { return }
            read = now
            draft = nil
            issues = []
            problem = nil
            notice = said
        } catch let error as MachineError {
            guard asked == forgotten else { return }
            problem = error.code == "no_file" ? "The repository has no luna.yaml to import." : error.message
        } catch {
            problem = SettingsAreaDesk.words(error)
        }
    }

    /// Sets or replaces a secret; why not, else nil. The value is held only for the request.
    public func setSecret(_ name: String, value: String) async -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isSecretName(name) else { return "A secret's name is capitals, digits and _, starting with a letter." }
        guard !trimmed.isEmpty else { return "Paste its value first." }
        do {
            try await client().setProjectSecret(project.id, name: name, value: ProjectSecretValue(trimmed))
            await load()
            return nil
        } catch {
            return SettingsAreaDesk.words(error)
        }
    }

    public func removeSecret(_ name: String) async -> String? {
        do {
            try await client().removeProjectSecret(project.id, name: name)
            await load()
            return nil
        } catch {
            return SettingsAreaDesk.words(error)
        }
    }

    /// The machine changed this project: read again, unless an edit is open (then Save meets its rev).
    public func heardChanged(_ now: MachineProject?) async {
        if let now, fields.name == base.name, fields.prefix == base.prefix, fields.hue == base.hue, fields.recipeId == base.recipeId {
            project = now
            (base.name, base.prefix, base.hue, base.recipeId) = (now.name, now.prefix ?? "", now.hue, now.recipeId)
            (fields.name, fields.prefix, fields.hue, fields.recipeId) = (base.name, base.prefix, base.hue, base.recipeId)
        } else if let now {
            project = now
        }
        if isDirty { changedThere = true } else { await load() }
    }

    public func forget() {
        forgotten += 1
        read = nil
        draft = nil
        planner = nil
        recipes = []
        budgetRow = nil
        extrasProblem = nil
    }

    /// Proves the repository's checks in a throwaway clone on the machine, asked from a click; read again
    /// while it runs (each `pause` apart, `tries` at most).
    public func prove(pause: @escaping @Sendable () async throws -> Void = { try await Task.sleep(for: .seconds(2)) }, tries: Int = 90) async {
        let asked = forgotten
        proveProblem = nil
        do {
            var now = try await client().proveConfig(OpsRepo(project.repo))
            guard asked == forgotten else { return }
            proof = now
            var left = tries
            while now.isRunning, left > 0 {
                try await pause()
                left -= 1
                now = try await client().configProof(now.id)
                guard asked == forgotten else { return }
                proof = now
            }
        } catch is CancellationError {
            return
        } catch {
            guard asked == forgotten else { return }
            proveProblem = SettingsAreaDesk.words(error)
        }
    }

    public nonisolated static func isSecretName(_ name: String) -> Bool { name.wholeMatch(of: /[A-Z][A-Z0-9_]{0,63}/) != nil }
}

// MARK: - BudgetDesk
// The day's budget and each project's month, as `GET /budgets` has them; a
// limit is set from a click with `PUT /budgets/{scope}/{id}` on its rev. A
// 409 adopts the machine's row and says so.

@MainActor
@Observable
public final class BudgetDesk {
    public private(set) var budgets: [MachineBudget]?
    public private(set) var problem: String?
    public private(set) var notice: String?
    public private(set) var saving: Set<String> = []

    @ObservationIgnored private let client: @MainActor () -> MachineClient
    @ObservationIgnored private var forgotten = 0

    public init(client: @escaping @MainActor () -> MachineClient) { self.client = client }

    public var day: MachineBudget? { budgets?.first { $0.scope == .day } }
    public func project(_ id: String) -> MachineBudget? { budgets?.first { $0.scope == .project && $0.id == id } }

    public func load() async {
        let asked = forgotten
        do {
            let read = try await client().budgets()
            guard asked == forgotten else { return }
            budgets = read
            problem = nil
        } catch {
            guard asked == forgotten else { return }
            problem = SettingsAreaDesk.words(error)
        }
    }

    /// Why not, else nil. `scope` is `day` (id `today`) or `project`.
    public func set(_ scope: MachineBudget.Scope, _ id: String, limitUsd: Double?) async -> String? {
        let key = "\(scope.rawValue)/\(id)"
        let rev = budgets?.first { $0.scope == scope && $0.id == id }?.rev ?? 0
        saving.insert(key)
        defer { saving.remove(key) }
        notice = nil
        do {
            let kept = try await client().setBudget(scope, id, limitUsd: limitUsd, rev: rev)
            put(kept)
            return nil
        } catch let error as MachineError {
            if case .staleRev = error.refusal, let now = error.current(as: MachineBudget.self) {
                put(now)
                notice = "That budget changed on the Harness meanwhile. Luna shows its limit now; yours wasn't saved."
                return nil
            }
            if case .staleSeq = error.refusal { await load(); notice = "That budget changed on the Harness meanwhile. Luna shows its limit now; yours wasn't saved."; return nil }
            return error.message
        } catch {
            return SettingsAreaDesk.words(error)
        }
    }

    private func put(_ budget: MachineBudget) {
        var list = budgets ?? []
        list.removeAll { $0.scope == budget.scope && $0.id == budget.id }
        list.append(budget)
        budgets = list
    }

    public func heard(_ change: MachineChange) {
        guard change.area == .budgets else { return }
        Task { await load() }
    }

    public func forget() {
        forgotten += 1
        budgets = nil
        problem = nil
        notice = nil
    }
}
