import SwiftUI
import LunaDesign
import AppKit

/// New recipe / Edit recipe, as `HarnessRecipe.dc.html` draws it in New
/// task's language (`TaskSheetParts`): Start on this Mac › the page, whose it is and
/// close; the 20 pt name; Runs on (the five choices, `HarnessEngineMenu`);
/// Needs a plugin (the Claude Code plugins on this Mac, `RecipeEditing`);
/// Used for (which stages send this prompt, `HarnessPrompt.usedFor`); What
/// Build sends, its placeholders drawn in place, the Insert row and a preview
/// filled from a real ticket; the reply; the phases as tokens; Done when; and
/// the foot with Save recipe (⌘↩), which waits while a placeholder is one Luna
/// doesn't fill. A plugin's or a built-in recipe opens read only, with Edit a
/// copy. Nothing here runs anything: Save writes `Board.harnesses` and the
/// recipe's engine (`HarnessSettings.recipeEngines`), nothing else.
struct HarnessRecipeSheet: View {
    let board: Board
    let choices: HarnessChoices
    /// Installed Claude Code plugins and their versions (`HarnessCatalog.pluginVersions`).
    let plugins: [String: String]
    /// Plugins' own recipes, for "its own recipe: orc flow".
    var pluginRecipes: [HarnessRecipe] = []
    /// Laid out whole, without the scroll: snapshots.
    var fullHeight = false
    /// Your Save: the recipe, and its engine when you picked one here.
    let onSave: (HarnessRecipe, HarnessChoice?) -> Void
    /// Check again: the catalog reads the plugins again.
    var onCheckAgain: () -> Void = {}
    let onClose: () -> Void

    @State private var draft: HarnessRecipe
    /// The recipe's engine, when picked for it on this Mac (or here).
    @State private var picked: HarnessChoice?
    @State private var readOnly: Bool
    @State private var isNew: Bool
    @State private var previewId: UUID?
    @State private var pluginsOpen = false
    @State private var moreOpen = false
    @State private var ticketsOpen = false
    @State private var ticketQuery = ""
    @State private var addingPhase = false
    @State private var newPhase = ""
    @State private var said: String?
    @State private var keySheet: HarnessChoice?
    @State private var handle = RecipeTemplateHandle()
    @FocusState private var nameFocused: Bool
    @FocusState private var phaseFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    init(recipe: HarnessRecipe, isNew: Bool, engine: HarnessChoice?, board: Board, choices: HarnessChoices,
         plugins: [String: String], pluginRecipes: [HarnessRecipe] = [], fullHeight: Bool = false,
         onSave: @escaping (HarnessRecipe, HarnessChoice?) -> Void, onCheckAgain: @escaping () -> Void = {},
         onClose: @escaping () -> Void) {
        self.board = board; self.choices = choices; self.plugins = plugins; self.pluginRecipes = pluginRecipes
        self.fullHeight = fullHeight; self.onSave = onSave; self.onCheckAgain = onCheckAgain; self.onClose = onClose
        _draft = State(initialValue: recipe)
        _picked = State(initialValue: engine)
        _readOnly = State(initialValue: recipe.source != .user)
        _isNew = State(initialValue: isNew)
    }

    nonisolated static let caption = "A recipe says what Start sends for a ticket, and when its run is done. Nothing in it runs by itself."
    nonisolated static let doneCaption = "The harness reports done with task_status done; until then the ticket waits in its stage."

    private var engine: HarnessChoice { picked ?? choices.recipeChoice(draft) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            TaskSheetTitle(prompt: "Name the recipe", text: $draft.name, focused: $nameFocused) {
                Text(Self.caption)
            }
            .disabled(readOnly)
            if readOnly { readOnlyBand.padding(.horizontal, 18).padding(.top, 10) }
            if fullHeight {
                fields
            } else {
                ScrollView { fields }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(maxHeight: 520)
                    .fixedSize(horizontal: false, vertical: true)
            }
            foot
        }
        .frame(width: 680)
        .background(WindowChrome.raised)
        .environment(\.openURL, OpenURLAction { url in follow(url); return .handled })
        .onAppear { if !readOnly { nameFocused = draft.name.isEmpty } }
        .sheet(item: $keySheet) { HarnessKeySheet(choice: $0) }
        .animation(Motion.fade(reduceMotion), value: readOnly)
        .animation(Motion.fade(reduceMotion), value: RecipeEditing.firstUnknown(draft)?.name)
        .animation(Motion.select(reduceMotion), value: draft.phases)
    }

    // MARK: - The top

    private var header: some View {
        TaskSheetHeader(page: isNew ? "New recipe" : (draft.name.isEmpty ? "Edit recipe" : draft.name), close: onClose) {
            Image(systemName: "slider.horizontal.3").font(.system(size: 11))
            Text("Start on this Mac")
        } trailing: {
            Text(RecipeEditing.sourceLine(draft)).font(.system(size: 11.5))
        }
    }

    private var readOnlyBand: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "lock").font(.system(size: 11))
                Text(RecipeEditing.readOnlyLine(draft))
            }
            .font(.system(size: 11.5)).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                Button("Edit a copy") { editCopy() }.buttonStyle(InspectorButtonStyle(tone: .tinted, height: 26))
                Text("Becomes yours, beside it").font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(SettingsTheme.tile, in: .rect(cornerRadius: 10, style: .continuous))
    }

    // MARK: - The fields

    private var fields: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                field("Runs on") {
                    HarnessEngineMenu(label: "Runs on", selection: engine, items: choices.menu(),
                                      onPick: { p in if let p { pick(p) } }, onAddKey: { keySheet = $0 })
                        .disabled(readOnly)
                    caption("A project or a ticket can pick another")
                }
                pluginRow
            }
            .padding(.top, 14)
            prompt.padding(.top, 16)
            preview.padding(.top, 10)
            reply.padding(.top, 14)
            phases.padding(.top, 14)
            doneWhen.padding(.top, 16)
        }
        .padding(.horizontal, 18).padding(.bottom, 16)
    }

    // MARK: Needs a plugin

    private var pluginState: RecipeEditing.PluginState {
        RecipeEditing.pluginState(needs: draft.needsPlugin, installed: plugins, engine: engine)
    }

    @ViewBuilder private var pluginRow: some View {
        if case .notClaude(let where_) = pluginState {
            // Codex and Apple can't use one: the name is kept, never checked (`RunController.launch`).
            field("Needs a plugin") {
                Text("Claude Code plugins don't run on \(where_)").font(.system(size: 12)).foregroundStyle(.tertiary)
            }
            .foregroundStyle(.tertiary)
        } else {
            field("Needs a plugin", hint: "Claude Code only", top: true) {
                VStack(alignment: .leading, spacing: 5) {
                    pluginChip
                    pluginLine
                }
            }
        }
    }

    private var pluginChip: some View {
        let name = draft.needsPlugin
        let missing = pluginState == .missing(name ?? "")
        return Button { pluginsOpen.toggle() } label: {
            HStack(spacing: 6) {
                if let name {
                    Image(systemName: "powerplug").font(.system(size: 9))
                        .frame(width: 16, height: 16)
                        .background(SettingsTheme.tile, in: .rect(cornerRadius: 4, style: .continuous))
                    Text(name).fontWeight(.semibold)
                    if let v = plugins[name], !v.isEmpty { Text(v).foregroundStyle(.secondary) }
                } else {
                    Text("None").foregroundStyle(.secondary)
                }
                Image(systemName: ComposerChip<EmptyView>.chevron(open: pluginsOpen)).font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .font(.system(size: 12)).lineLimit(1).fixedSize()
            .padding(.horizontal, 9).frame(height: 26)
            .background(WindowChrome.raised, in: .rect(cornerRadius: 7, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(pluginsOpen ? SettingsTheme.accent : missing ? HarnessInk.amberGlyph(scheme).opacity(0.6) : Color.primary.opacity(0.1)))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(readOnly)
        .accessibilityLabel("Needs a plugin")
        .accessibilityValue(name ?? "None")
        .popover(isPresented: $pluginsOpen, arrowEdge: .bottom) {
            PopoverList(title: "Claude Code plugins on this Mac",
                        rows: RecipeEditing.pluginRows(installed: plugins, recipes: pluginRecipes, chosen: name),
                        chosen: name ?? "", width: 300,
                        footer: AnyView(Text("Read from Claude Code's installed plugins"))) { id in
                draft.needsPlugin = id.isEmpty ? nil : id
                pluginsOpen = false
            }
        }
    }

    @ViewBuilder private var pluginLine: some View {
        switch pluginState {
        case .installed:
            Label("Installed in Claude Code · Start checks it's there", systemImage: "checkmark")
                .font(.system(size: 11)).foregroundStyle(InspectorInk.added)
        case .missing(let name):
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .top, spacing: 9) {
                    Image(systemName: "exclamationmark.triangle").font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(HarnessInk.amberGlyph(scheme)).padding(.top, 1)
                    Text(missingLine(name)).font(.system(size: 11.5)).foregroundStyle(HarnessInk.warnText(scheme))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 10).padding(.vertical, 8)
                .background(HarnessInk.warnBox(scheme), in: .rect(cornerRadius: 9, style: .continuous))
                if let said { Text(said).font(.system(size: 11)).foregroundStyle(.secondary) }
            }
            .frame(maxWidth: 440, alignment: .leading)
        case .unread:
            caption("Claude Code's installed plugins couldn't be read; Start won't check.")
        case .none, .notClaude:
            EmptyView()
        }
    }

    private func missingLine(_ name: String) -> AttributedString {
        var bold = AttributedString("\(name) isn't installed in Claude Code.")
        bold.font = .system(size: 11.5, weight: .semibold)
        var out = bold + AttributedString(" Start on this recipe will stop and say so. ")
        out += link("How to install", "luna-recipe://install") + AttributedString(" · ") + link("Check again", "luna-recipe://check")
        return out
    }

    // MARK: What Build sends

    private var prompt: some View {
        let unknown = HarnessRecipe.unknownPlaceholders(in: draft.start).first
        return VStack(alignment: .leading, spacing: 6) {
            TaskHeading(title: "What Build sends") {
                Text("Markdown · placeholders filled from the ticket").font(.system(size: 11)).foregroundStyle(.tertiary)
            }
            editorBox(RecipeTemplateEditor(text: $draft.start, handle: handle, editable: !readOnly, label: "What Build sends"), height: 136)
            if let unknown { unknownBox(unknown, among: HarnessRecipe.startPlaceholders, reply: false) }
            if !readOnly { insertRow }
        }
    }

    private var insertRow: some View {
        WrapLayout(spacing: 5) {
            Text("Insert").font(.system(size: 11.5)).foregroundStyle(.secondary).frame(height: 22)
            ForEach(RecipeEditing.inserts, id: \.name) { item in
                insertChip("+ \(item.label)") { insert(item.name) }
                    .help("{{\(item.name)}}: \(RecipeEditing.meanings[item.name] ?? "")")
            }
            insertChip("More…", accent: true) { moreOpen.toggle() }
                .popover(isPresented: $moreOpen, arrowEdge: .bottom) {
                    PopoverList(title: "Placeholders", rows: RecipeEditing.moreRows(), chosen: nil, width: 340,
                                footer: AnyView(Text("Filled from the ticket at Start; nothing else is"))) { name in
                        moreOpen = false
                        insert(name)
                    }
                }
        }
    }

    private func insertChip(_ title: String, accent: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 11, design: .monospaced))
                .foregroundStyle(accent ? AnyShapeStyle(SettingsTheme.accent) : AnyShapeStyle(.primary))
                .padding(.horizontal, 7).frame(height: 22)
                .background(SettingsTheme.tile, in: .rect(cornerRadius: 6, style: .continuous))
                .contentShape(.rect)
        }
        .buttonStyle(.plain).fixedSize()
    }

    private func unknownBox(_ name: String, among known: Set<String>, reply: Bool) -> some View {
        let fix = RecipeEditing.suggestion(for: name, among: known)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 6) {
                Image(systemName: "exclamationmark.circle").font(.system(size: 12))
                Text("{{\(name)}} isn't a placeholder.").fontWeight(.semibold)
                if let fix {
                    Text("Did you mean")
                    PlaceholderToken(name: fix)
                    Text("?")
                    Button("Fix it") { apply(fix, for: name, reply: reply) }
                        .buttonStyle(.plain).foregroundStyle(SettingsTheme.accent)
                } else {
                    Text(reply ? "A reply fills {{comment}} only." : "Pick one from Insert.")
                }
                Spacer(minLength: 0)
            }
            .font(.system(size: 11.5)).foregroundStyle(InspectorInk.removed)
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(Color(hex: "#E5484D").opacity(0.08), in: .rect(cornerRadius: 9, style: .continuous))
            caption("Save waits until every placeholder is one Luna fills.")
        }
    }

    // MARK: The preview

    private var previewTask: BoardTask? {
        let tickets = RecipeEditing.previewTickets(board)
        return tickets.first { $0.id == previewId } ?? tickets.first
    }

    private var preview: some View {
        let task = previewTask
        let (t, b) = task.map { ($0, board) } ?? RecipeEditing.sample
        // Blank lines folded, so a few lines show the most of it.
        let filled = HarnessPrompt.fill(draft.start, values: HarnessPrompt.values(task: t, board: b))
            .split(separator: "\n", omittingEmptySubsequences: true).joined(separator: "\n")
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "eye").font(.system(size: 10))
                Text(RecipeEditing.previewTitle(task, board: board))
                Spacer()
                if task != nil {
                    Button { ticketsOpen.toggle() } label: {
                        HStack(spacing: 3) {
                            Text("Another ticket")
                            Image(systemName: ComposerChip<EmptyView>.chevron(open: ticketsOpen)).font(.system(size: 7, weight: .bold))
                        }
                        .foregroundStyle(SettingsTheme.accent)
                    }
                    .buttonStyle(.plain)
                    .popover(isPresented: $ticketsOpen, arrowEdge: .bottom) { ticketList }
                }
            }
            .font(.system(size: 11)).foregroundStyle(.secondary)
            Text(filled.isEmpty ? "Nothing yet: write the prompt above." : filled)
                .font(.system(size: 11.5, design: .monospaced)).foregroundStyle(.primary.opacity(0.8))
                .lineLimit(4).lineSpacing(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        }
        .padding(.horizontal, 11).padding(.vertical, 9)
        .background(SettingsTheme.page.opacity(0.6), in: .rect(cornerRadius: 9, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(SettingsTheme.cardStroke))
        .help("Filled from the ticket the way Start fills it; never sent from here")
    }

    private var ticketList: some View {
        let q = ticketQuery.trimmingCharacters(in: .whitespaces).lowercased()
        let tickets = RecipeEditing.previewTickets(board).filter { q.isEmpty || $0.title.lowercased().contains(q) || (board.displayId(of: $0)?.lowercased().contains(q) ?? false) }
        return PopoverList(title: "Fill the preview from", rows: tickets.prefix(40).map { PopoverListRow(id: $0.id.uuidString, title: $0.title, detail: board.displayId(of: $0)) },
                           chosen: previewTask?.id.uuidString, search: $ticketQuery, searchPrompt: "Find a ticket", width: 320) { id in
            previewId = UUID(uuidString: id)
            ticketsOpen = false
        } top: { EmptyView() }
    }

    // MARK: The reply

    private var reply: some View {
        let unknown = HarnessRecipe.unknownPlaceholders(in: draft.reply).first
        return VStack(alignment: .leading, spacing: 6) {
            TaskHeading(title: "Your reply is sent as") {
                Text("when you answer a run from the ticket").font(.system(size: 11)).foregroundStyle(.tertiary)
            }
            editorBox(RecipeTemplateEditor(text: $draft.reply, editable: !readOnly, label: "Your reply is sent as"), height: 40)
            if let unknown { unknownBox(unknown, among: HarnessRecipe.placeholders, reply: true) }
        }
    }

    private func editorBox(_ editor: RecipeTemplateEditor, height: CGFloat) -> some View {
        editor
            .frame(height: height)
            .background(readOnly ? SettingsTheme.tile : Color.clear, in: .rect(cornerRadius: 9, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.primary.opacity(0.12)))
    }

    // MARK: Phases

    private var phases: some View {
        VStack(alignment: .leading, spacing: 6) {
            TaskHeading(title: "Phases", count: draft.phases.isEmpty ? nil : "\(draft.phases.count)") {
                Text(readOnly ? "for the ticket's \"phase 2 of 5\"" : "for the ticket's \"phase 2 of 5\" · drag to reorder")
                    .font(.system(size: 11)).foregroundStyle(.tertiary)
            }
            WrapLayout(spacing: 6) {
                ForEach(Array(draft.phases.enumerated()), id: \.offset) { i, phase in phaseToken(i, phase) }
                if !readOnly { addPhase }
                if readOnly && draft.phases.isEmpty { caption("None: the ticket shows no phase") }
            }
        }
    }

    private func phaseToken(_ i: Int, _ phase: String) -> some View {
        let token = HStack(spacing: 6) {
            Text("\(i + 1)").font(.system(size: 10.5)).monospacedDigit().foregroundStyle(.tertiary)
            Text(phase).font(.system(size: 12))
            if !readOnly {
                Button { draft.phases = RecipeEditing.removing(at: i, from: draft.phases) } label: {
                    Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove \(phase)")
            }
        }
        .padding(.leading, 9).padding(.trailing, readOnly ? 9 : 6).frame(height: 24)
        .background(Color.primary.opacity(0.045), in: .rect(cornerRadius: 7, style: .continuous))
        .fixedSize()
        return Group {
            if readOnly {
                token
            } else {
                token
                    .draggable("phase:\(i)")
                    .dropDestination(for: String.self) { items, _ in
                        guard let s = items.first, s.hasPrefix("phase:"), let from = Int(s.dropFirst(6)) else { return false }
                        draft.phases = RecipeEditing.moving(from: from, to: i, in: draft.phases)
                        return true
                    }
            }
        }
    }

    @ViewBuilder private var addPhase: some View {
        if addingPhase {
            TextField("A phase", text: $newPhase)
                .textFieldStyle(.plain).font(.system(size: 12))
                .focused($phaseFocused)
                .onSubmit {
                    let before = draft.phases
                    draft.phases = RecipeEditing.adding(newPhase, to: draft.phases)
                    // An empty ↩ ends it; a name keeps the field for the next one.
                    if draft.phases == before { addingPhase = false } else { newPhase = ""; phaseFocused = true }
                }
                .padding(.horizontal, 9).frame(width: 140, height: 24)
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(SettingsTheme.accent))
        } else {
            Button { addingPhase = true; newPhase = ""; phaseFocused = true } label: {
                Text("+ Add a phase").font(.system(size: 12)).foregroundStyle(.secondary)
                    .padding(.horizontal, 9).frame(height: 24)
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
                    .contentShape(.rect)
            }
            .buttonStyle(.plain).fixedSize()
        }
    }

    // MARK: Done when

    private var doneWhen: some View {
        VStack(alignment: .leading, spacing: 4) {
            field("Done when", padded: false) {
                ThemedSegments(segments: [ThemedSegment(id: HarnessRecipe.DoneWhen.prMerged, label: "Its pull request merges"),
                                          ThemedSegment(id: HarnessRecipe.DoneWhen.reported, label: "The harness says so")],
                               selection: $draft.doneWhen)
                    .fixedSize()
                    .disabled(readOnly)
            }
            Text("The harness reports done with \(Text("task_status done").font(.system(size: 11, design: .monospaced))); until then the ticket waits in its stage.")
                .font(.system(size: 11.5)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 160)
        }
    }

    // MARK: - The foot

    private var foot: some View {
        let line = RecipeEditing.footLine(draft)
        let primary = readOnly
            ? TaskSheetAction(title: "Edit a copy", keys: "⌘↩", help: "A recipe of yours with the same fields, beside it", run: editCopy)
            : TaskSheetAction(title: "Save recipe", keys: "⌘↩", enabled: RecipeEditing.canSave(draft),
                              help: line.ok ? "" : line.text, run: save)
        return TaskSheetFooter(cancel: onClose, primary: primary) {
            if !readOnly {
                Label(line.text, systemImage: line.ok ? "checkmark" : "exclamationmark.circle")
                    .font(.system(size: 11.5))
                    .foregroundStyle(line.ok ? InspectorInk.added : InspectorInk.removed)
                    .lineLimit(1)
            }
        }
    }

    // MARK: - Pieces

    private func field<Content: View>(_ label: String, hint: String? = nil, top: Bool = false, padded: Bool = true,
                                      @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: top ? .top : .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(label).font(.system(size: 12))
                if let hint { Text(hint).font(.system(size: 11)).foregroundStyle(.tertiary) }
            }
            .padding(.top, top ? 4 : 0)
            .frame(width: 150, alignment: .leading)
            content()
            Spacer(minLength: 0)
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func link(_ title: String, _ url: String) -> AttributedString {
        var a = AttributedString(title)
        a.link = URL(string: url)
        a.foregroundColor = SettingsTheme.accent
        return a
    }

    // MARK: - What the clicks do

    private func pick(_ p: HarnessChoice) {
        picked = p
        // The file's `agent` follows the CLI; Apple has none, so it keeps the one it had.
        if let kind = p.agentKind { draft.agent = kind == .codex ? .codex : .claudeCode }
    }

    private func insert(_ name: String) {
        let token = "{{\(name)}}"
        if !handle.insert(token) { draft.start += token }
    }

    private func apply(_ fix: String, for unknown: String, reply: Bool) {
        if reply { draft.reply = RecipeEditing.replacing(unknown, with: fix, in: draft.reply) }
        else { draft.start = RecipeEditing.replacing(unknown, with: fix, in: draft.start) }
    }

    private func editCopy() {
        draft = RecipeEditing.copy(of: draft)
        readOnly = false
        isNew = true
        nameFocused = true
    }

    private func save() {
        guard RecipeEditing.canSave(draft) else { return }
        var r = draft
        r.name = r.name.trimmingCharacters(in: .whitespacesAndNewlines)
        onSave(r, picked)
        onClose()
    }

    private func follow(_ url: URL) {
        switch url.host() {
        case "install":
            guard let name = draft.needsPlugin else { return }
            let command = RecipeEditing.installCommand(name)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(command, forType: .string)
            said = "Copied \(command): run it in Terminal, then Check again."
        case "check":
            said = nil
            onCheckAgain()
        default:
            break
        }
    }
}
