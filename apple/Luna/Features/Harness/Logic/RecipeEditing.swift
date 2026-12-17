import Foundation
import LunaDesign

/// The recipe sheet's decisions, pure (`HarnessRecipe.dc.html`): Needs a
/// plugin's list and what it says under the chip, the Insert row, the
/// placeholders marked in the editor and the likely fix for an unknown one,
/// the phases' edits, Edit a copy, and whether Save can. The sheet
/// (`HarnessRecipeSheet`) only draws them.
enum RecipeEditing {
    /// Luna's own mod: listed, never picked (`--settings` keeps it out of the sessions Luna runs).
    nonisolated static let ownMod = "luna"

    // MARK: - Needs a plugin

    /// "Claude Code plugins on this Mac": None, each installed plugin with its
    /// version (and the recipe it ships), a name the recipe asks for that isn't
    /// installed, and Luna's own mod last, greyed.
    nonisolated static func pluginRows(installed: [String: String], recipes: [HarnessRecipe], chosen: String?) -> [PopoverListRow] {
        var rows = [PopoverListRow(id: "", title: "None", detail: "The ticket as written; nothing checked", symbol: "minus")]
        for name in installed.keys.sorted() where name != ownMod {
            let version = installed[name] ?? ""
            let own = recipes.first { $0.source == .plugin(name) }.map { "its own recipe: \($0.name)" }
            let detail = [version.isEmpty ? nil : version, own].compactMap { $0 }.joined(separator: " · ")
            rows.append(PopoverListRow(id: name, title: name, detail: detail, symbol: "powerplug"))
        }
        if let chosen, !chosen.isEmpty, installed[chosen] == nil, chosen != ownMod {
            rows.append(PopoverListRow(id: chosen, title: chosen, detail: "Not installed in Claude Code", symbol: "exclamationmark.triangle"))
        }
        if installed[ownMod] != nil {
            rows.append(PopoverListRow(id: ownMod, title: ownMod, detail: "Luna's own mod · kept out of Luna's runs", symbol: "powerplug", disabled: true))
        }
        return rows
    }

    /// What the row under the chip says.
    enum PluginState: Equatable, Sendable {
        /// No plugin asked for.
        case none
        /// Installed, at this version.
        case installed(String)
        /// Asked for, not installed: Start stops and says so.
        case missing(String)
        /// The registry couldn't be read: Start doesn't check.
        case unread
        /// The recipe runs on Codex or Apple: Claude Code plugins don't run there,
        /// and Start doesn't check one (the name is kept for when it runs on Claude Code again).
        case notClaude(String)
    }

    nonisolated static func pluginState(needs: String?, installed: [String: String], engine: HarnessChoice) -> PluginState {
        if engine.engine != .claude { return .notClaude(engine.engine == .codex ? "Codex" : engine.engine.name) }
        guard let needs, !needs.isEmpty else { return .none }
        if installed.isEmpty { return .unread }
        if let v = installed[needs] { return .installed(v) }
        return .missing(needs)
    }

    /// The command How to install copies.
    nonisolated static func installCommand(_ plugin: String) -> String { "claude plugin install \(plugin)" }

    // MARK: - Insert

    /// The Insert row: the chip's word and the placeholder it puts at the cursor.
    nonisolated static let inserts: [(label: String, name: String)] = [
        ("title", "task.title"), ("description", "task.description"), ("criteria", "task.criteria"), ("subtasks", "task.subtasks"),
        ("labels", "task.labels"), ("branch", "task.branch"), ("pull request", "task.pr"), ("project", "project.name"),
    ]

    /// What each placeholder is filled with, for More…'s list.
    nonisolated static let meanings: [String: String] = [
        "task.title": "The ticket's title",
        "task.description": "Its Markdown description",
        "task.notes": "The same as task.description",
        "task.criteria": "Its acceptance criteria, a checklist",
        "task.acceptance": "The same as task.criteria",
        "task.subtasks": "Its subtasks, a checklist",
        "task.labels": "Its labels, comma separated",
        "task.branch": "Its branch",
        "task.pr": "Its pull request's link",
        "task.id": "Its id, LUNA-48",
        "task.kind": "Its type: Task, Bug, Feature",
        "task.brief": "The built-ins' whole prompt: title, description, criteria",
        "project.name": "Its project's name",
        "project.folder": "Its project's folder on this Mac",
        "comment": "Your reply",
    ]

    /// More…: every placeholder Start fills, in order.
    nonisolated static func moreRows() -> [PopoverListRow] {
        HarnessRecipe.startPlaceholders.sorted().map { PopoverListRow(id: $0, title: "{{\($0)}}", detail: meanings[$0]) }
    }

    // MARK: - Placeholders in place

    /// A `{{…}}` in a template, where it is (UTF-16, for the editor) and whether Luna fills it.
    struct Token: Equatable, Sendable {
        let range: NSRange
        let name: String
        let known: Bool
    }

    nonisolated static func tokens(in text: String, known: Set<String> = HarnessRecipe.placeholders) -> [Token] {
        let ns = text as NSString
        var out: [Token] = []
        var from = 0
        while from < ns.length {
            let open = ns.range(of: "{{", range: NSRange(location: from, length: ns.length - from))
            guard open.location != NSNotFound else { break }
            let after = open.location + 2
            let close = ns.range(of: "}}", range: NSRange(location: after, length: ns.length - after))
            guard close.location != NSNotFound else { break }
            let name = ns.substring(with: NSRange(location: after, length: close.location - after)).trimmingCharacters(in: .whitespaces)
            let range = NSRange(location: open.location, length: close.location + 2 - open.location)
            out.append(Token(range: range, name: name, known: known.contains(name)))
            from = range.location + range.length
        }
        return out
    }

    /// The placeholder an unknown one most likely meant: the nearest by edit
    /// distance, when it is near enough to be a slip ("task.titel" → "task.title").
    nonisolated static func suggestion(for unknown: String, among known: Set<String> = HarnessRecipe.startPlaceholders) -> String? {
        let limit = max(2, unknown.count / 3)
        let scored = known.map { ($0, distance(unknown.lowercased(), $0)) }.filter { $0.1 <= limit }
        return scored.min { $0.1 != $1.1 ? $0.1 < $1.1 : $0.0 < $1.0 }?.0
    }

    /// Levenshtein's distance, by characters.
    nonisolated static func distance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var row = Array(0...b.count)
        for i in 1...a.count {
            var previous = row[0]
            row[0] = i
            for j in 1...b.count {
                let kept = row[j]
                row[j] = a[i - 1] == b[j - 1] ? previous : 1 + min(previous, row[j], row[j - 1])
                previous = kept
            }
        }
        return row[b.count]
    }

    /// Fix it: every `{{unknown}}` becomes `{{fix}}`.
    nonisolated static func replacing(_ unknown: String, with fix: String, in text: String) -> String {
        text.replacingOccurrences(of: "{{\(unknown)}}", with: "{{\(fix)}}")
            .replacingOccurrences(of: "{{ \(unknown) }}", with: "{{\(fix)}}")
    }

    /// The first placeholder Luna doesn't fill, in the prompt and then the reply.
    nonisolated static func firstUnknown(_ recipe: HarnessRecipe) -> (name: String, inReply: Bool)? {
        if let n = HarnessRecipe.unknownPlaceholders(in: recipe.start).first { return (n, false) }
        if let n = HarnessRecipe.unknownPlaceholders(in: recipe.reply).first { return (n, true) }
        return nil
    }

    // MARK: - Phases

    /// + Add a phase: trimmed; nothing for an empty name.
    nonisolated static func adding(_ phase: String, to phases: [String]) -> [String] {
        let name = phase.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? phases : phases + [name]
    }

    nonisolated static func removing(at index: Int, from phases: [String]) -> [String] {
        guard phases.indices.contains(index) else { return phases }
        var out = phases
        out.remove(at: index)
        return out
    }

    /// A phase dragged onto another takes its place; the rest shift.
    nonisolated static func moving(from: Int, to: Int, in phases: [String]) -> [String] {
        guard phases.indices.contains(from), phases.indices.contains(to), from != to else { return phases }
        var out = phases
        let p = out.remove(at: from)
        out.insert(p, at: to)
        return out
    }

    // MARK: - Edit a copy, Save

    /// A plugin's or a built-in recipe, made yours beside it: a new id, "copy"
    /// in the name, the plugin it came from still asked for.
    nonisolated static func copy(of recipe: HarnessRecipe, id: String = "user.\(UUID().uuidString)") -> HarnessRecipe {
        var c = recipe
        c.id = id
        c.name = "\(recipe.name) copy"
        c.source = .user
        if case .plugin(let p) = recipe.source, c.needsPlugin == nil { c.needsPlugin = p }
        return c
    }

    /// Only your own recipe is saved, and only with nothing wrong in it.
    nonisolated static func canSave(_ recipe: HarnessRecipe) -> Bool {
        recipe.source == .user && recipe.problem == nil
    }

    /// The foot's line: green when every placeholder is one Luna knows, else why Save waits.
    nonisolated static func footLine(_ recipe: HarnessRecipe) -> (ok: Bool, text: String) {
        if firstUnknown(recipe) != nil { return (false, "Save waits until every placeholder is one Luna fills.") }
        if recipe.name.trimmingCharacters(in: .whitespaces).isEmpty { return (false, "Save waits for a name.") }
        if let why = recipe.problem { return (false, why) }
        return (true, "Every placeholder is one Luna knows")
    }

    /// The breadcrumb's right-hand words.
    nonisolated static func sourceLine(_ recipe: HarnessRecipe) -> String {
        switch recipe.source {
        case .user: "Yours · kept with the board"
        case .plugin(let p): "From the \(p) plugin"
        case .builtIn: "Built in"
        }
    }

    /// A read-only recipe's line beside its lock.
    nonisolated static func readOnlyLine(_ recipe: HarnessRecipe) -> String {
        switch recipe.source {
        case .plugin(let p):
            "Read only: the plugin keeps it up to date. Needs \(recipe.needsPlugin ?? p), filled in for you."
        case .builtIn:
            "Read only: built into Luna, it sends the ticket as written."
        case .user:
            ""
        }
    }

    // MARK: - The preview

    /// The tickets the preview can be filled from, newest first.
    nonisolated static func previewTickets(_ board: Board) -> [BoardTask] {
        board.tasks.sorted { $0.createdAt > $1.createdAt }
    }

    /// When the board has no ticket: one like the study's, never sent anywhere.
    nonisolated static var sample: (task: BoardTask, board: Board) {
        var t = BoardTask(number: 48, title: "Board: fixed stages", columnId: BoardStage.plan.rawValue, order: 1)
        t.brief = "Columns become the eight stages; a saved board moves onto them once."
        t.acceptance = [BoardCheck(text: "Intake stays first"), BoardCheck(text: "Done only hides")]
        t.checklist = [BoardCheck(text: "Map the old columns")]
        t.labels = ["board"]
        return (t, Board())
    }

    /// "As LUNA-48 would send it", "As a sample ticket would send it".
    nonisolated static func previewTitle(_ task: BoardTask?, board: Board) -> String {
        guard let task else { return "As a sample ticket would send it" }
        return "As \(board.displayId(of: task) ?? "this ticket") would send it"
    }
}
