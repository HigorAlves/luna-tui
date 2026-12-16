import SwiftUI
import LunaDesign
import AppKit
import BuddyEngine

/// Sessions by folder, with a search over titles and folders. Rows are
/// `ThemedSidebarRow`s: the chosen one wears the buddy's accent whether or
/// not the window is key. Every glyph is an SF Symbol.
struct AgentSidebar: View {
    let groups: [SessionGroups.Group]
    @Binding var selected: String?
    @Binding var query: String
    let onNew: () -> Void
    let onClose: (UUID) -> Void
    /// The row whose name is being edited in place (double-click, ↩ on the
    /// selected row, or Rename… in its menu).
    var renaming: Binding<String?> = .constant(nil)
    /// The name kept for a row (empty: Claude names it again).
    var onRename: (SessionGroups.Row.Source, String) -> Void = { _, _ in }
    var onFork: (UUID) -> Void = { _ in }
    /// A row's unsent draft, cut to its first line (`SessionDrafts`): nil shows the status line.
    var draftPreview: (String) -> String? = { _ in nil }
    /// The links at the sidebar's foot (Labs: Session tools): Previous sessions,
    /// From Claude Code and Codex. Empty with the flag off.
    var footer: [SessionsPageLink] = []
    /// The page shown in the detail pane in place of a session.
    var page: SessionsPage? = nil
    var onPage: (SessionsPage) -> Void = { _ in }
    /// A row clicked: the page gives way to its session, even the one already picked.
    var onPickRow: () -> Void = {}
    /// The field's scope (Labs: Session tools): on, it searches every
    /// session's words and the results show in the detail pane, the list
    /// left whole; off, it narrows the list by titles. Nil hides the switch.
    var everything: Binding<Bool>? = nil
    /// Pin, snooze and park (Labs: Session tools); nil, the list as it always was.
    var shelving: SidebarShelving? = nil
    @FocusState private var listFocused: Bool
    /// The row ↑ and ↓ are on (Labs: Session tools); ↩ opens it.
    @State private var cursor: String?
    @State private var hovered: String?
    /// The row whose Snooze choices are up, and the folds open.
    @State private var snoozing: String?
    @State private var customSnooze = Date().addingTimeInterval(3 * 3600)
    @State private var snoozedOpen = false
    @State private var parkedOpen = false

    /// Groups whose title matches, whole; otherwise only their matching rows.
    nonisolated static func filter(groups: [SessionGroups.Group], query: String) -> [SessionGroups.Group] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return groups }
        return groups.compactMap { g in
            if g.title.lowercased().contains(q) { return g }
            let rows = g.rows.filter { r in r.title.lowercased().contains(q) || r.aliases.contains { $0.lowercased().contains(q) } }
            return rows.isEmpty ? nil : SessionGroups.Group(id: g.id, title: g.title, branch: g.branch, rows: rows)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                SidebarSearchField(text: $query, prompt: everything?.wrappedValue == true ? "Search every session" : "Search sessions",
                                   scope: everything)
                Button(action: onNew) {
                    Image(systemName: "plus").font(.system(size: 13, weight: .medium))
                        .frame(width: 28, height: 28).contentShape(.rect)
                }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .keyboardShortcut("n", modifiers: .command)
                .help("New session (⌘N)")
                .accessibilityLabel("New session")
            }
            .padding(.horizontal, 10).padding(.bottom, 4)
            list
            if !footer.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(footer) { link in
                        ThemedSidebarRow(selected: page == link.page, action: { onPage(link.page) }) {
                            HStack(spacing: 8) {
                                Image(systemName: link.symbol).font(.system(size: 12))
                                    .foregroundStyle(SidebarRowStyle.glyph(selected: page == link.page))
                                Text(link.label).font(.system(size: 12)).lineLimit(1)
                                Spacer(minLength: 4)
                                if let n = link.count {
                                    Text("\(n)").font(.system(size: 10.5, weight: .semibold)).monospacedDigit()
                                        .foregroundStyle(SidebarRowStyle.subtitle(selected: page == link.page))
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 8).padding(.vertical, 6)
                .overlay(alignment: .top) { Rectangle().fill(WindowChrome.hairline).frame(height: 1) }
            }
        }
    }

    private var list: some View {
        let shown = Self.filter(groups: groups, query: everything?.wrappedValue == true ? "" : query)
        let layout = shelving.map { SessionShelves.arrange(shown, shelves: $0.shelves, now: Date()) }
        return SidebarList(isEmpty: groups.isEmpty) {
            VStack(alignment: .leading, spacing: 2) {
                if let layout {
                    if !layout.pinned.isEmpty {
                        header(Label("Pinned", systemImage: "pin"))
                        ForEach(layout.pinned) { rowOrField($0) }
                    }
                    folders(layout.groups)
                    folds(layout)
                    Text("↑ ↓ move · ↩ open · P pin · S snooze")
                        .font(.system(size: 10.5)).foregroundStyle(.tertiary)
                        .padding(.leading, 8).padding(.top, 8)
                } else {
                    folders(shown)
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
        } empty: {
            ContentUnavailableView("No sessions", systemImage: "rectangle.stack",
                                   description: Text("Start one with the field on the right, or press ⌘N."))
        }
        .focusable()
        .focusEffectDisabled()
        .focused($listFocused)
        .onKeyPress(.upArrow) { step(-1, layout) }
        .onKeyPress(.downArrow) { step(1, layout) }
        .onKeyPress(.return) {
            // With shelves, ↩ opens the row ↑↓ are on; else it renames the selected one, as in Finder.
            if layout != nil, let cursor, cursor != selected { selected = cursor; onPickRow(); return .handled }
            guard renaming.wrappedValue == nil, let selected, groups.flatMap(\.rows).contains(where: { $0.id == selected }) else { return .ignored }
            renaming.wrappedValue = selected
            return .handled
        }
        .onKeyPress(characters: CharacterSet(charactersIn: "psPS")) { press in
            guard let shelving, let c = press.characters.first, let key = SessionShelves.key(c),
                  let id = (cursor ?? selected).flatMap(UUID.init(uuidString:)) else { return .ignored }
            switch key {
            case .pin: shelving.pin(id, !(shelving.shelves[id.uuidString]?.pinned ?? false))
            case .snooze: snoozing = id.uuidString
            }
            return .handled
        }
    }

    /// ↑ ↓ through the rows as they show (Labs: Session tools).
    private func step(_ by: Int, _ layout: SessionShelves.Layout?) -> KeyPress.Result {
        guard let layout else { return .ignored }
        cursor = SessionShelves.move(cursor ?? selected, by: by, in: SessionShelves.order(layout, parkedOpen: parkedOpen))
        return .handled
    }

    @ViewBuilder private func folders(_ groups: [SessionGroups.Group]) -> some View {
        ForEach(groups) { group in
            header(HStack(spacing: 4) {
                Text(group.title)
                if let branch = group.branch {
                    Image(systemName: "arrow.triangle.branch").font(.system(size: 9))
                    Text(branch)
                }
            })
            ForEach(group.rows) { rowOrField($0) }
        }
    }

    private func header(_ content: some View) -> some View {
        content
            .font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary).lineLimit(1)
            .padding(.leading, 8).padding(.top, 10).padding(.bottom, 3)
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private func rowOrField(_ row: SessionGroups.Row) -> some View {
        if renaming.wrappedValue == row.id { editing(row) } else { rowView(row) }
    }

    /// Snoozed and Parked, each a fold: closed, one line saying what it holds.
    @ViewBuilder private func folds(_ l: SessionShelves.Layout) -> some View {
        if !l.snoozed.isEmpty || !l.parked.isEmpty {
            HStack(spacing: 14) {
                if !l.snoozed.isEmpty {
                    foldButton(SessionShelves.snoozedLine(count: l.snoozed.count, back: l.snoozedBack), "clock", $snoozedOpen)
                }
                if !l.parked.isEmpty {
                    foldButton(SessionShelves.parkedLine(l.parked.count), "archivebox", $parkedOpen)
                }
            }
            .padding(.leading, 8).padding(.top, 10)
            if snoozedOpen { ForEach(l.snoozed) { rowView($0).opacity(0.7) } }
            if parkedOpen { ForEach(l.parked) { rowView($0).opacity(0.7) } }
        }
    }

    private func foldButton(_ title: String, _ symbol: String, _ open: Binding<Bool>) -> some View {
        Button { open.wrappedValue.toggle() } label: {
            Label(title, systemImage: symbol).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
        }
        .buttonStyle(.plain)
        .help(open.wrappedValue ? "Hide them" : "Show them")
    }
}

/// What the sidebar's shelves need (Labs: Session tools): each row's shelf by id, and the store's three moves.
struct SidebarShelving {
    var shelves: [String: SessionShelves.Shelf]
    var pin: (UUID, Bool) -> Void
    var snooze: (UUID, Date?) -> Void
    var park: (UUID, Bool) -> Void
}

/// A page the Sessions sidebar opens in the detail pane (Labs: Session tools).
enum SessionsPage: Hashable { case previous, outside, search }

/// A link at the sidebar's foot: "Previous sessions 23".
struct SessionsPageLink: Identifiable, Equatable {
    let page: SessionsPage
    let label: String
    let symbol: String
    var count: Int? = nil
    var id: SessionsPage { page }
}

/// A sidebar's scrolling list, and what it says when there is nothing in it.
/// The list takes the column's width, as Git's and Jira's sidebars do: a
/// vertical ScrollView is only as wide as its content, and an empty list's is
/// its padding, which left the overlay 16 pt to say "No sessions" in.
struct SidebarList<Content: View, Empty: View>: View {
    let isEmpty: Bool
    @ViewBuilder var content: Content
    @ViewBuilder var empty: Empty

    var body: some View {
        ScrollView {
            content.frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.never)
        .overlay {
            if isEmpty { empty }
        }
    }
}

extension AgentSidebar {
    fileprivate func rowView(_ row: SessionGroups.Row) -> some View {
        let on = selected == row.id
        let shelf = shelving?.shelves[row.id] ?? SessionShelves.Shelf()
        let own: UUID? = if case .own(let id) = row.source { id } else { nil }
        return ThemedSidebarRow(selected: on, action: { selected = row.id; cursor = row.id; listFocused = true; onPickRow() }) {
            HStack(spacing: 8) {
                Circle().fill(Color(hex: row.hex)).frame(width: 7, height: 7)
                VStack(alignment: .leading, spacing: 1) {
                    Text(row.title).font(.system(size: row.nested ? 12.5 : 13, weight: on ? .semibold : .regular)).lineLimit(1)
                    Group {
                        if let draft = draftPreview(row.id) { Text(verbatim: "Draft: " + draft).italic() } else { Text(row.subline) }
                    }
                    .font(.system(size: 11)).foregroundStyle(SidebarRowStyle.subtitle(selected: on)).lineLimit(1)
                }
                Spacer(minLength: 4)
                if let shelving, let own, hovered == row.id {
                    shelfActions(own, shelf: shelf, shelving: shelving, selected: on)
                } else if shelving != nil, let n = row.pullRequest {
                    pullRequestChip(n, checks: row.checks, selected: on)
                }
                if row.unread { Circle().fill(on ? SettingsTheme.onAccent : SettingsTheme.accent).frame(width: 6, height: 6) }
                if !row.isLunaRun {
                    Image(systemName: "terminal").font(.system(size: 10)).foregroundStyle(SidebarRowStyle.glyph(selected: on))
                        .help("Running in your terminal, seen through the mod")
                }
            }
        }
        // A coordinator's thread, under it with a line beside (Labs: Session tools).
        .padding(.leading, row.nested ? 16 : 0)
        .overlay(alignment: .leading) {
            if row.nested { Rectangle().fill(WindowChrome.hairline).frame(width: 1).padding(.leading, 8) }
        }
        .overlay {
            // The row ↑ and ↓ are on, when it isn't the one open.
            if shelving != nil, cursor == row.id, !on {
                RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(SettingsTheme.accent.opacity(0.5))
            }
        }
        .onHover { inside in if inside { hovered = row.id } else if hovered == row.id { hovered = nil } }
        .popover(isPresented: Binding(get: { snoozing == row.id }, set: { if !$0 { snoozing = nil } }), arrowEdge: .trailing) {
            if let own, let shelving { snoozeChoices(own, shelving) }
        }
        .simultaneousGesture(TapGesture(count: 2).onEnded { renaming.wrappedValue = row.id })
        .contextMenu {
            Button("Rename…", systemImage: "pencil") { renaming.wrappedValue = row.id }
            Button("Let Claude name it", systemImage: "sparkles") { onRename(row.source, "") }
            if case .own(let id) = row.source {
                if let shelving {
                    Divider()
                    Button(shelf.pinned ? "Unpin" : "Pin", systemImage: shelf.pinned ? "pin.slash" : "pin") { shelving.pin(id, !shelf.pinned) }
                    Button(shelf.snoozedUntil != nil ? "Wake now" : "Snooze…", systemImage: "clock") {
                        if shelf.snoozedUntil != nil { shelving.snooze(id, nil) } else { snoozing = row.id }
                    }
                    Button(shelf.parked ? "Take out of Parked" : "Park", systemImage: "archivebox") { shelving.park(id, !shelf.parked) }
                }
                Divider()
                Button("Fork", systemImage: "arrow.triangle.branch") { onFork(id) }
                Button("Close session", systemImage: "xmark", role: .destructive) { onClose(id) }
            }
        }
    }

    /// The hover's four: pin, snooze, park, close.
    fileprivate func shelfActions(_ id: UUID, shelf: SessionShelves.Shelf, shelving: SidebarShelving, selected: Bool) -> some View {
        HStack(spacing: 0) {
            iconButton(shelf.pinned ? "pin.slash" : "pin", shelf.pinned ? "Unpin" : "Pin (P)", selected) { shelving.pin(id, !shelf.pinned) }
            iconButton("clock", shelf.snoozedUntil != nil ? "Wake now" : "Snooze (S)", selected) {
                if shelf.snoozedUntil != nil { shelving.snooze(id, nil) } else { snoozing = id.uuidString }
            }
            iconButton("archivebox", shelf.parked ? "Take out of Parked" : "Park", selected) { shelving.park(id, !shelf.parked) }
            iconButton("xmark", "Close session", selected) { onClose(id) }
        }
    }

    fileprivate func iconButton(_ symbol: String, _ help: String, _ selected: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11)).frame(width: 22, height: 22).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(SidebarRowStyle.glyph(selected: selected))
        .help(help)
        .accessibilityLabel(help)
    }

    /// "#31" with a dot in its checks' colour.
    fileprivate func pullRequestChip(_ number: Int, checks: GitHubPullRequest.Checks?, selected: Bool) -> some View {
        let dot: Color? = switch checks {
        case .passing?: Color(hex: BotState.finished.hex)
        case .failing?: Color(hex: BotState.error.hex)
        case .running?: Color(hex: BotState.approval.hex)
        case .none?, nil: nil
        }
        return HStack(spacing: 3) {
            if let dot { Circle().fill(dot).frame(width: 6, height: 6) }
            Text(verbatim: "#\(number)").font(.system(size: 10.5, weight: .semibold)).monospacedDigit()
        }
        .padding(.horizontal, 5).frame(height: 16)
        .background(selected ? SettingsTheme.onAccent.opacity(0.2) : Color.primary.opacity(0.06), in: .rect(cornerRadius: 5, style: .continuous))
        .foregroundStyle(SidebarRowStyle.subtitle(selected: selected))
        .help("Pull request #\(number)")
    }

    /// S's choices: an hour, tomorrow at nine, a time of your own.
    fileprivate func snoozeChoices(_ id: UUID, _ shelving: SidebarShelving) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Snooze until").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            ForEach(SessionShelves.snoozeChoices(now: Date()), id: \.label) { choice in
                Button(choice.label) { shelving.snooze(id, choice.until); snoozing = nil }
                    .buttonStyle(InspectorButtonStyle(tone: .grey))
            }
            HStack(spacing: 6) {
                DatePicker("Custom", selection: $customSnooze, in: Date()..., displayedComponents: [.date, .hourAndMinute])
                    .labelsHidden().datePickerStyle(.field)
                Button("Snooze") { shelving.snooze(id, customSnooze); snoozing = nil }
                    .buttonStyle(InspectorButtonStyle(tone: .primary))
            }
        }
        .padding(12)
    }

    /// A row being renamed: the field in the title's place, on the selected row's card.
    fileprivate func editing(_ row: SessionGroups.Row) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            SessionTitleField(title: row.title, compact: true, size: 12.5) { name in
                renaming.wrappedValue = nil
                if let name { onRename(row.source, name) }
            }
            Text(row.subline).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).padding(.horizontal, 6)
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(.background, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(SettingsTheme.accent.opacity(0.35)))
    }
}

/// A sidebar's search, drawn in the sidebar (the window has no toolbar for
/// `.searchable` to sit in): 28 high, a magnifying glass, a soft white field.
struct SidebarSearchField: View {
    @Binding var text: String
    let prompt: String
    /// The key that puts the cursor here, shown at the end: "/".
    var keycap: String? = nil
    /// Bumped when that key is pressed elsewhere: the field takes the cursor.
    var focusAsk = 0
    /// "Everything" at the field's end, a switch: every session's words, not only titles.
    var scope: Binding<Bool>? = nil
    @FocusState private var focused: Bool

    private static let fill = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(white: 1, alpha: 0.07) : NSColor(white: 1, alpha: 0.6)
    })

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(.secondary)
            TextField(prompt, text: $text).textFieldStyle(.plain).font(.system(size: 12)).focused($focused)
                .onKeyPress(.escape) { text = ""; focused = false; return .handled }
            if let keycap, text.isEmpty, !focused { InspectorKeycap(keys: keycap) }
            if let scope {
                Button { scope.wrappedValue.toggle() } label: {
                    Text("Everything").font(.system(size: 11, weight: scope.wrappedValue ? .semibold : .regular))
                        .foregroundStyle(scope.wrappedValue ? SettingsTheme.accent : Color.secondary)
                }
                .buttonStyle(.plain)
                .help(scope.wrappedValue ? "Searching every session's words: prompts and replies, open, Previous and outside Luna"
                                          : "Search every session's words, not only titles")
                .accessibilityAddTraits(scope.wrappedValue ? .isSelected : [])
            }
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 11)) }
                    .buttonStyle(.plain).foregroundStyle(.tertiary)
                    .help("Clear the search")
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 28)
        .background(Self.fill, in: .rect(cornerRadius: 7, style: .continuous))
        .onChange(of: focusAsk) { _, _ in focused = true }
    }
}
