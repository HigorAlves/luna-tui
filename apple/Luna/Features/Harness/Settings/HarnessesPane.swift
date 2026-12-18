import SwiftUI
import LunaDesign
import AppKit

/// Settings → AI Tools → Sessions' "Start on this Mac", as `HarnessSettings.dc.html` draws it,
/// its two columns stacked in the window's one (as other panes' are): how many of the five choices
/// are ready and where Claude Code, Codex and their keys are set up (Agents); Defaults (Start runs on, the fallback, API spend,
/// and with Apple as the default `HarnessApple.dc.html` panel 2's warning,
/// Bigger tickets and Say it on the ticket); Recipes (each with its engine,
/// refused ones greyed with why; New recipe…, opening `HarnessRecipeSheet`); the note on keys.
struct HarnessesPane: View {
    @Environment(AssistantSignIn.self) private var signIn
    @Environment(IslandState.self) private var island
    var setup: HarnessSetup = .shared
    var flash: (String) -> Void
    /// A snapshot's facts; nil reads the live ones.
    var facts: HarnessFacts? = nil
    /// A snapshot's recipe rows; nil reads the catalog and the board.
    var recipeRows: [RecipeRow]? = nil
    var now: Date? = nil
    var apple: AppleAvailability = LiveAssistantSystem().apple

    @Environment(HarnessCatalog.self) private var catalog
    @Environment(BoardStore.self) private var store
    /// The Add key / Edit sheet's choice.
    @State private var keySheet: HarnessChoice?
    @State private var editing: HarnessRecipe?
    /// A copy being made, and the recipe it was made from: its engine comes with it.
    @State private var copiedFrom: [String: String] = [:]
    @State private var removing: HarnessRecipe?
    @Environment(\.colorScheme) private var scheme

    nonisolated static let recipesNote = "A recipe says what to send for a ticket; the engine says who runs it. A project or a ticket can pick another."
    nonisolated static let appleDefaultWarning = "It's a much smaller model: tickets with several subtasks, a plan to write or a pull request to open often stall or come back half done."

    private var liveFacts: HarnessFacts {
        facts ?? setup.facts(signIn: signIn.status, apple: apple)
    }

    var body: some View {
        let c = setup.choices(facts: liveFacts, now: now ?? Date())
        VStack(alignment: .leading, spacing: 18) {
            setUpElsewhere(c)
            VStack(alignment: .leading, spacing: 6) {
                heading("Defaults")
                defaults(c)
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    heading("Recipes")
                    Spacer()
                    link("New recipe…") {
                        editing = HarnessRecipe(id: "user.\(UUID().uuidString)", name: "", agent: .claudeCode, start: "{{task.brief}}")
                    }
                }
                recipes(c)
                note(Self.recipesNote).padding(.top, 2)
            }
        }
        .task {
            guard facts == nil else { return }
            signIn.refresh(maxAge: 0)
            catalog.refresh()
        }
        .sheet(item: $keySheet) { choice in HarnessKeySheet(choice: choice, setup: setup, flash: flash) }
        .sheet(item: $editing) { r in
            HarnessRecipeSheet(recipe: r, isNew: r.source == .user && !store.board.harnesses.contains { $0.id == r.id },
                               engine: c.settings.recipeEngines[r.id] ?? copiedFrom[r.id].flatMap { c.settings.recipeEngines[$0] },
                               board: store.board, choices: c, plugins: catalog.pluginVersions, pluginRecipes: catalog.fromPlugins,
                               onSave: { recipe, engine in save(recipe, engine: engine) },
                               onCheckAgain: { catalog.refresh() },
                               onClose: { editing = nil })
        }
        .confirmationDialog("Remove \(removing.map { $0.name.isEmpty ? "this recipe" : "“\($0.name)”" } ?? "this recipe")?",
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible, presenting: removing) { r in
            Button("Remove", role: .destructive) { remove(r) }
            Button("Cancel", role: .cancel) { removing = nil }
        } message: { r in
            Text(Self.removalMessage(r, projects: store.board.projects))
        }
    }

    // MARK: - Set up elsewhere

    /// Claude Code, Codex and their keys are set up in Agents; this pane picks among what is ready.
    private func setUpElsewhere(_ c: HarnessChoices) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "cpu").foregroundStyle(.secondary)
            Text("\(c.readyLine) Claude Code, Codex and their API keys are set up in Agents.")
                .font(.system(size: 12)).foregroundStyle(.secondary)
            link("Open Agents") { island.openSettings(at: .agents) }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(SettingsTheme.tile, in: .rect(cornerRadius: 10, style: .continuous))
    }

    // MARK: - Defaults

    private func defaults(_ c: HarnessChoices) -> some View {
        VStack(spacing: 0) {
            field("Start runs on") {
                HarnessEngineMenu(label: "Start runs on", selection: c.startOn, items: c.menu(),
                                  onPick: { p in if let p { setup.edit { $0.startOn = p } } },
                                  onAddKey: { keySheet = $0 })
                hint("until a ticket picks another")
            }
            if c.appleIsDefault {
                warning(bold: "Apple Intelligence isn't as capable as Claude or Codex.", rest: Self.appleDefaultWarning, learnMore: true)
                    .padding(.horizontal, 14).padding(.bottom, 12)
                Divider()
                field("Bigger tickets") { biggerTickets(c) }
                Divider()
                field("Say it on the ticket") {
                    hint("A small \u{201C}Apple\u{201D} mark on runs it made").frame(maxWidth: .infinity, alignment: .leading)
                    Toggle(isOn: Binding(get: { c.settings.sayOnTicket }, set: { v in setup.edit { $0.sayOnTicket = v } })) { EmptyView() }
                        .toggleStyle(AccentSwitchStyle()).fixedSize()
                        .accessibilityLabel("Say it on the ticket")
                }
            }
            Divider()
            field("When its limit is reached", hint: "or it's signed out", top: true) {
                VStack(alignment: .leading, spacing: 5) {
                    HarnessEngineMenu(label: "When its limit is reached", selection: c.fallback,
                                      items: c.menu().filter { $0.choice != c.startOn }, allowsNone: true,
                                      onPick: { p in setup.edit { $0.fallback = p } },
                                      onAddKey: { keySheet = $0 })
                    hint(c.fallback == nil ? "Start waits, and the ticket says why" : "The ticket says it switched, and why")
                }
            }
        }
        .background(SettingsTheme.card, in: .rect(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(SettingsTheme.cardStroke))
    }

    @State private var biggerOpen = false

    /// Ask, and offer one of the others / Start anyway / Never ask.
    private func biggerTickets(_ c: HarnessChoices) -> some View {
        let s = c.settings
        let offers = c.all.filter { $0 != .apple }
        return HarnessChip(open: biggerOpen, action: { biggerOpen.toggle() }) {
            if s.biggerTickets == .ask { HarnessMark(engine: s.biggerTicketsOffer.engine) }
            Text(HarnessSettings.biggerTicketsLabel(s.biggerTickets, offer: s.biggerTicketsOffer))
        }
        .accessibilityLabel("Bigger tickets")
        .popover(isPresented: $biggerOpen, arrowEdge: .bottom) {
            PopoverList(title: "Bigger tickets",
                        rows: offers.map { o in
                            PopoverListRow(id: "ask.\(o.rawValue)", title: HarnessSettings.biggerTicketsLabel(.ask, offer: o),
                                           detail: c.isReady(o) ? "Luna asks at Start, and can run it there instead" : c.readiness(o).pill())
                        } + [
                            PopoverListRow(id: "startAnyway", title: "Start anyway", detail: "No question; the ticket notes it looked big"),
                            PopoverListRow(id: "neverAsk", title: "Never ask", detail: "Luna doesn't look at the ticket's size"),
                        ],
                        chosen: s.biggerTickets == .ask ? "ask.\(s.biggerTicketsOffer.rawValue)" : s.biggerTickets.rawValue,
                        width: 360,
                        onPick: { id in
                            biggerOpen = false
                            setup.edit { st in
                                if id.hasPrefix("ask."), let o = HarnessChoice(rawValue: String(id.dropFirst(4))) {
                                    st.biggerTickets = .ask; st.biggerTicketsOffer = o
                                } else if let m = HarnessSettings.BiggerTickets(rawValue: id) {
                                    st.biggerTickets = m
                                }
                            }
                        })
        }
    }

    // MARK: - Recipes

    /// A recipe's row: what it is, and its engine; or a plugin's that
    /// wouldn't load, greyed, with why.
    struct RecipeRow: Identifiable, Equatable, Sendable {
        enum Kind: Equatable, Sendable {
            case recipe(HarnessRecipe)
            case refused(String)
        }
        let id: String
        let name: String
        let line: String
        let kind: Kind
    }

    /// The built-ins, plugins' recipes, yours, then the refused ones.
    nonisolated static func rows(recipes: [HarnessRecipe], refused: [HarnessCatalog.Refused]) -> [RecipeRow] {
        recipes.map { RecipeRow(id: $0.id, name: $0.name, line: line($0), kind: .recipe($0)) }
            + refused.map { RecipeRow(id: "refused.\($0.plugin)", name: $0.plugin, line: $0.why, kind: .refused($0.why)) }
    }

    /// "Built in · sends the ticket as written", "From the orc plugin · 9 phases", "Yours · kept with the board".
    nonisolated static func line(_ r: HarnessRecipe) -> String {
        let source: String = switch r.source {
        case .builtIn: "Built in · sends the ticket as written"
        case .plugin(let p): "From the \(p) plugin"
        case .user: "Yours · kept with the board"
        }
        return r.phases.isEmpty ? source : "\(source) · \(r.phases.count) phases"
    }

    private func recipes(_ c: HarnessChoices) -> some View {
        let rows = recipeRows ?? Self.rows(recipes: catalog.all(user: store.board.harnesses), refused: catalog.refused)
        return VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { i, row in
                if i > 0 { Divider() }
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(row.name).font(.system(size: 12.5))
                        Text(row.line).font(.system(size: 11.5)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    switch row.kind {
                    case .recipe(let r):
                        if r.source == .user { yours(r) } else { theirs(r) }
                        HarnessEngineMenu(label: "\(row.name)'s engine", selection: c.recipeChoice(r), items: c.menu(),
                                          onPick: { p in if let p { setup.edit { $0.recipeEngines[r.id] = p } } },
                                          onAddKey: { keySheet = $0 })
                    case .refused:
                        refusedPill
                    }
                }
                .opacity(Self.isRefused(row) ? 0.7 : 1)
                .padding(.horizontal, 14).padding(.vertical, 9)
            }
        }
        .background(SettingsTheme.card, in: .rect(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(SettingsTheme.cardStroke))
    }

    nonisolated static func isRefused(_ row: RecipeRow) -> Bool {
        if case .refused = row.kind { return true }
        return false
    }

    private var refusedPill: some View {
        Text("Refused").font(.system(size: 11)).padding(.horizontal, 8).padding(.vertical, 1)
            .foregroundStyle(.secondary).background(Color.primary.opacity(0.05), in: .capsule).fixedSize()
    }

    /// Your own recipe's Edit and Remove.
    private func yours(_ r: HarnessRecipe) -> some View {
        Menu {
            Button("Edit…") { editing = r }
            Button("Remove…", role: .destructive) { removing = r }
        } label: {
            Image(systemName: "ellipsis.circle").foregroundStyle(.secondary)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel("\(r.name): edit or remove")
    }

    /// A built-in's or a plugin's recipe: View (read only) and Edit a copy.
    private func theirs(_ r: HarnessRecipe) -> some View {
        Menu {
            Button("View…") { editing = r }
            Button("Edit a copy…") {
                let copy = RecipeEditing.copy(of: r)
                copiedFrom[copy.id] = r.id
                editing = copy
            }
        } label: {
            Image(systemName: "ellipsis.circle").foregroundStyle(.secondary)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel("\(r.name): view or edit a copy")
    }

    /// Save recipe: yours on the board, its engine on this Mac when picked.
    private func save(_ recipe: HarnessRecipe, engine: HarnessChoice?) {
        store.saveRecipe(recipe)
        if let engine { setup.edit { $0.recipeEngines[recipe.id] = engine } }
        copiedFrom[recipe.id] = nil
    }

    /// The projects that start with `r`: they go back to Claude Code.
    nonisolated static func projects(using r: HarnessRecipe, in projects: [BoardProject]) -> [BoardProject] {
        projects.filter { $0.harnessId == r.id }
    }

    /// What the confirmation says: which projects use it, by name.
    nonisolated static func removalMessage(_ r: HarnessRecipe, projects all: [BoardProject]) -> String {
        let names = projects(using: r, in: all).map { "“\($0.name)”" }
        guard !names.isEmpty else { return "No project uses it." }
        let list = names.count == 1 ? names[0] : names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
        return "\(list) start\(names.count == 1 ? "s" : "") with it. \(names.count == 1 ? "It goes" : "They go") back to Claude Code's built-in harness."
    }

    /// Takes the recipe out, and its projects back to Claude Code in the same change.
    private func remove(_ r: HarnessRecipe) {
        store.deleteRecipe(r.id)
        setup.edit { $0.recipeEngines[r.id] = nil }
        removing = nil
    }

    // MARK: - Pieces

    private func heading(_ title: String) -> some View {
        Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            .padding(.leading, 4)
            .accessibilityAddTraits(.isHeader)
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 11.5)).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 4)
    }

    private func hint(_ text: String) -> some View {
        Text(text).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func link(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action).buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(SettingsTheme.accent)
    }

    /// A Defaults row: a 150 pt label (and its hint), then its controls.
    private func field<Content: View>(_ label: String, hint: String? = nil, top: Bool = false,
                                      @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: top ? .top : .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(label)
                if let hint { self.hint(hint) }
            }
            .frame(width: 150, alignment: .leading)
            content()
            Spacer(minLength: 0)
        }
        .font(.system(size: 12.5))
        .padding(.horizontal, 14).padding(.vertical, 9)
    }

    private func warning(bold: String, rest: String, learnMore: Bool = false) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle").font(.system(size: 12, weight: .semibold))
                .foregroundStyle(HarnessInk.amberGlyph(scheme)).padding(.top, 1)
                .accessibilityLabel("Warning")
            VStack(alignment: .leading, spacing: 4) {
                Text("\(Text(bold).bold()) \(rest)")
                    .font(.system(size: 11.5)).foregroundStyle(HarnessInk.warnText(scheme))
                    .fixedSize(horizontal: false, vertical: true)
                // What each engine is good at: Apple's strengths said, not only its limits.
                if learnMore { HarnessLearnMoreLink() }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 11).padding(.vertical, 9)
        .background(HarnessInk.warnBox(scheme), in: .rect(cornerRadius: 9, style: .continuous))
    }
}
