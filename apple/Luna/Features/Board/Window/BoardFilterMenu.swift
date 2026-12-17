import SwiftUI
import LunaDesign
import BuddyEngine

/// One active filter under the band, as the Luna UI Study's Filters page
/// draws it: what it filters, its value (a click opens its category), a ×.
/// A sidebar view is one token in its own colour.
struct FilterToken: View {
    let key: String
    var symbol: String? = nil
    var dot: Color? = nil
    let value: String
    /// Its category is open below it: the accent's ring.
    var open = false
    /// The approval colour.
    var amber = false
    /// A sidebar view's token: its × goes back to Everything.
    var isView = false
    /// Save as view's preview: 22 pt, no ×.
    var compact = false
    var onValue: (() -> Void)? = nil
    var onRemove: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 5) {
                if let dot { Circle().fill(dot).frame(width: 6, height: 6) }
                if let symbol { Image(systemName: symbol).font(.system(size: compact ? 9 : 10)) }
                Text(key)
            }
            .foregroundStyle(amber ? AnyShapeStyle(InspectorInk.approval) : AnyShapeStyle(.secondary))
            .padding(.leading, 9).padding(.trailing, 7)
            divider
            if let onValue {
                Button(action: onValue) { valueText }
                    .buttonStyle(.plain)
                    .help("Change \(key.lowercased())")
            } else {
                valueText
            }
            if let onRemove {
                divider
                Button(action: onRemove) {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
                        .padding(.horizontal, 7).frame(maxHeight: .infinity).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help(isView ? "Back to Everything" : "Remove this filter")
                .accessibilityLabel("Remove \(key)")
            }
        }
        .font(.system(size: compact ? 11 : 12)).fixedSize()
        .frame(height: compact ? 22 : 26)
        .background(amber ? Color(hex: BotState.approval.hex).opacity(0.10) : WindowChrome.raised,
                    in: .rect(cornerRadius: 7, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(ring, lineWidth: open ? 1.5 : 1)
        }
    }

    private var valueText: some View {
        Text(value).fontWeight(.semibold).lineLimit(1)
            .foregroundStyle(amber ? AnyShapeStyle(InspectorInk.approval) : AnyShapeStyle(.primary))
            .padding(.horizontal, 7).frame(maxHeight: .infinity).contentShape(.rect)
    }

    private var ring: Color {
        open ? SettingsTheme.accent : amber ? Color(hex: BotState.approval.hex).opacity(0.45) : Color.primary.opacity(0.1)
    }

    private var divider: some View { Rectangle().fill(Color.primary.opacity(0.08)).frame(width: 1) }
}

/// The filter bar: every active filter as a token, + Filter, then Save as
/// view and Clear. Shown under the band only while something filters.
struct BoardFilterBar: View {
    @Binding var filter: BoardLogic.Filter
    let board: Board
    var waiting: Set<UUID> = []
    var running: Set<UUID> = []
    /// The header's Filter menu is open: the token of the category it opened on rings.
    var headerOpen = false
    @State private var open: BoardFilterCategory?
    @State private var adding = false
    @State private var saving = false
    @Environment(BoardStore.self) private var store

    /// Shown when a category narrows the board or a view is picked.
    nonisolated static func shows(_ f: BoardLogic.Filter) -> Bool { f.activeCount > 0 || f.view != nil }

    var body: some View {
        HStack(spacing: 8) {
            if let view = filter.view {
                FilterToken(key: "View", symbol: BoardSidebar.symbol(forView: view, in: board), value: view,
                            isView: true,
                            onValue: { adding = true }, onRemove: { filter = filter.cleared })
                    .popover(isPresented: $adding, arrowEdge: .bottom) { menu(start: nil) }
            } else {
                ForEach(BoardFilterCategory.active(filter)) { c in
                    token(c)
                }
                ComposerChip(open: adding, help: "Add a filter", chevron: false, padding: 9, action: { adding.toggle() }) {
                    Label { Text("Filter") } icon: { Image(systemName: "plus").font(.system(size: 10, weight: .semibold)) }
                        .foregroundStyle(.secondary)
                }
                .popover(isPresented: $adding, arrowEdge: .bottom) { menu(start: nil) }
            }
            Spacer(minLength: 8)
            if filter.view == nil {
                Button("Save as view") { saving = true }
                    .buttonStyle(.plain).font(.system(size: 11.5)).foregroundStyle(SettingsTheme.accent)
                    .padding(.horizontal, 9).frame(height: 26).contentShape(.rect)
                    .popover(isPresented: $saving, arrowEdge: .bottom) {
                        SaveViewPopover(filter: filter, board: board) { name in
                            if let v = store.saveView(named: name, filter: filter) { filter.view = v.name }
                            saving = false
                        }
                    }
                    .help("Keep these filters as a view in the sidebar")
            }
            Button("Clear") { filter = filter.cleared }
                .buttonStyle(.plain).font(.system(size: 11.5)).foregroundStyle(.secondary)
                .padding(.horizontal, 9).frame(height: 26).contentShape(.rect)
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        // Its own strip on white under the band, as the study draws it.
        .background(WindowChrome.raised)
    }

    private func token(_ c: BoardFilterCategory) -> some View {
        let dot: Color? = c == .project && filter.projects.count == 1
            ? board.project(filter.projects.first).map { Color(hex: BoardPalette.hex($0.hue)) } : nil
        return FilterToken(key: c.title, symbol: dot == nil ? c.symbol : nil, dot: dot, value: c.value(filter, board: board),
                           open: open == c || (adding || headerOpen) && c == BoardFilterCategory.active(filter).first,
                           onValue: { open = c }, onRemove: { filter = c.setting(filter, to: []) })
            .popover(isPresented: Binding(get: { open == c }, set: { if !$0, open == c { open = nil } }), arrowEdge: .bottom) {
                menu(start: c)
            }
    }

    private func menu(start: BoardFilterCategory?) -> some View {
        BoardFilterMenu(filter: $filter, board: board, waiting: waiting, running: running,
                        start: start ?? BoardFilterCategory.active(filter).first ?? .project)
    }
}

/// The Filter menu: a search over every option, the categories on a rail
/// with their values, each category's options ticked (several at once)
/// with live counts. In the window's own chrome, so it keeps its colour
/// when the window isn't key.
struct BoardFilterMenu: View {
    @Binding var filter: BoardLogic.Filter
    let board: Board
    var waiting: Set<UUID> = []
    var running: Set<UUID> = []
    var start: BoardFilterCategory = .project

    @State private var category: BoardFilterCategory
    @State private var search = ""
    @State private var highlighted = 0
    /// Every option's count, worked out when the filter or the board changes.
    @State private var counts: [String: Int] = [:]
    @FocusState private var fieldFocused: Bool

    init(filter: Binding<BoardLogic.Filter>, board: Board, waiting: Set<UUID> = [], running: Set<UUID> = [], start: BoardFilterCategory = .project) {
        _filter = filter
        self.board = board; self.waiting = waiting; self.running = running; self.start = start
        _category = State(initialValue: start)
    }

    struct Row: Identifiable {
        let category: BoardFilterCategory
        let option: BoardFilterCategory.Option
        var id: String { "\(category.rawValue):\(option.id)" }
    }

    /// The category's options, or every category's that match what is typed.
    nonisolated static func rows(board: Board, category: BoardFilterCategory, search: String, filter: BoardLogic.Filter = .init()) -> [Row] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return category.options(board, keeping: category.selected(filter)).map { Row(category: category, option: $0) } }
        return BoardFilterCategory.allCases.flatMap { c in
            c.options(board, keeping: c.selected(filter)).filter { $0.title.lowercased().contains(q) || c.title.lowercased().hasPrefix(q) }
                .map { Row(category: c, option: $0) }
        }
    }

    var body: some View {
        let rows = Self.rows(board: board, category: category, search: search, filter: filter)
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                // The field has the keys, so they are taken here before it
                // types them: space ticks and ←→ change category while it is empty.
                TextField("Filter by…", text: $search).textFieldStyle(.plain).focused($fieldFocused)
                    .onSubmit { tick(rows, highlighted) }
                    .onChange(of: search) { _, _ in highlighted = 0 }
                    .onKeyPress(.upArrow) { highlighted = Self.step(highlighted, by: -1, count: rows.count); return .handled }
                    .onKeyPress(.downArrow) { highlighted = Self.step(highlighted, by: 1, count: rows.count); return .handled }
                    .onKeyPress(.leftArrow) { guard search.isEmpty else { return .ignored }; move(-1); return .handled }
                    .onKeyPress(.rightArrow) { guard search.isEmpty else { return .ignored }; move(1); return .handled }
                    .onKeyPress(.space) { guard search.isEmpty else { return .ignored }; tick(rows, highlighted); return .handled }
            }
            .font(.system(size: 12.5))
            .padding(.horizontal, 9).frame(height: 30)
            .background(SettingsTheme.tile, in: .rect(cornerRadius: 7, style: .continuous))
            .padding(10)
            Divider()
            HStack(spacing: 0) {
                rail
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 1) {
                        if rows.isEmpty {
                            Text(search.isEmpty ? "Nothing to filter by yet." : "No option matches.")
                                .font(.system(size: 12)).foregroundStyle(.secondary).padding(10)
                        }
                        ForEach(Array(rows.enumerated()), id: \.element.id) { i, row in
                            option(row, highlighted: i == highlighted)
                                .onHover { if $0 { highlighted = i } }
                        }
                    }
                    .padding(.vertical, 6)
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxWidth: .infinity)
            }
            .frame(height: 300)
            Divider()
            HStack(spacing: 12) {
                HStack(spacing: 4) { ListKeycap("↑↓"); Text("move") }
                HStack(spacing: 4) { ListKeycap("space"); Text("tick") }
                HStack(spacing: 4) { ListKeycap("←→"); Text("category") }
                Spacer(minLength: 8)
                Text("Counts are what's left with the rest applied")
            }
            .font(.system(size: 11)).foregroundStyle(.secondary)
            .padding(.horizontal, 14).padding(.vertical, 8)
        }
        .frame(width: 520)
        .onAppear { fieldFocused = true; recount() }
        .onChange(of: filter) { _, _ in recount() }
        .onChange(of: board.tasks) { _, _ in recount() }
    }

    private var rail: some View {
        VStack(alignment: .leading, spacing: 1) {
            ForEach(BoardFilterCategory.allCases) { c in
                let on = c == category && search.isEmpty
                Button { category = c; search = ""; highlighted = 0 } label: {
                    HStack(spacing: 8) {
                        if c == .project, filter.projects.count == 1, let p = board.project(filter.projects.first) {
                            Circle().fill(Color(hex: BoardPalette.hex(p.hue))).frame(width: 6, height: 6).frame(width: 12)
                        } else {
                            Image(systemName: c.symbol).font(.system(size: 10)).frame(width: 12)
                        }
                        Text(c.title)
                        Spacer(minLength: 4)
                        Text(c.value(filter, board: board, short: true)).font(.system(size: 11)).lineLimit(1)
                            .foregroundStyle(on ? AnyShapeStyle(SettingsTheme.accent) : AnyShapeStyle(.secondary))
                    }
                    .font(.system(size: 12.5, weight: on ? .semibold : .regular))
                    .foregroundStyle(on ? AnyShapeStyle(SettingsTheme.accent) : AnyShapeStyle(.primary))
                    .padding(.horizontal, 9).padding(.vertical, 6)
                    .background(on ? SettingsTheme.accentWash : .clear, in: .rect(cornerRadius: 7, style: .continuous))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }
        .padding(6)
        .frame(width: 200)
        .frame(maxHeight: .infinity)
        .background(SettingsTheme.accent.opacity(0.035))
    }

    private func option(_ row: Row, highlighted: Bool) -> some View {
        let on = row.category.selected(filter).contains(row.option.id)
        let count = counts["\(row.category.rawValue):\(row.option.id)"] ?? 0
        let dim = row.category == .stage && row.option.id == BoardStage.done.rawValue
        return Button { filter = row.category.toggling(filter, row.option.id) } label: {
            HStack(spacing: 10) {
                FilterCheckbox(on: on)
                if let hue = row.option.hue, row.category == .project || row.category == .label {
                    Circle().fill(Color(hex: BoardPalette.hex(hue))).frame(width: 6, height: 6)
                }
                Text(row.option.title).lineLimit(1)
                if !search.isEmpty {
                    Text(row.category.title).font(.system(size: 11)).foregroundStyle(.tertiary)
                }
                Spacer(minLength: 8)
                Text("\(count)").font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
            }
            .font(.system(size: 13))
            .foregroundStyle(dim ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(highlighted ? SettingsTheme.tile : .clear, in: .rect(cornerRadius: 8, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 6)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func recount() {
        counts = BoardFilterCategory.counts(filter: filter, board: board, waiting: waiting, running: running)
    }

    private func tick(_ rows: [Row], _ i: Int) {
        guard rows.indices.contains(i) else { return }
        filter = rows[i].category.toggling(filter, rows[i].option.id)
    }

    private func move(_ step: Int) {
        let all = BoardFilterCategory.allCases
        let i = all.firstIndex(of: category) ?? 0
        category = all[(i + step + all.count) % all.count]
        highlighted = 0
    }

    /// One step up or down, round the ends.
    nonisolated static func step(_ i: Int, by step: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        return ((i + step) % count + count) % count
    }
}

/// Save as view: a name, the tokens it keeps, Save. It lands in the
/// sidebar under Views.
struct SaveViewPopover: View {
    let filter: BoardLogic.Filter
    let board: Board
    let onSave: (String) -> Void
    @State private var name = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Name").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            TextField("", text: $name, prompt: Text("My view"))
                .textFieldStyle(.roundedBorder).font(.system(size: 13)).focused($focused)
                .onSubmit(save)
            WrapLayout(spacing: 4) {
                ForEach(BoardFilterCategory.active(filter)) { c in
                    FilterToken(key: c.title, value: c.value(filter, board: board), compact: true)
                }
            }
            HStack {
                Text(BoardSavedView.isReserved(name) ? "The sidebar has a view by that name" : "Lands in the sidebar under Views")
                    .font(.system(size: 12))
                    .foregroundStyle(BoardSavedView.isReserved(name) ? AnyShapeStyle(InspectorInk.approval) : AnyShapeStyle(.secondary))
                Spacer()
                Button("Save", action: save)
                    .buttonStyle(InspectorButtonStyle(tone: .primary))
                    .disabled(!Self.canSave(name))
            }
        }
        .padding(12)
        .frame(width: 300)
        .onAppear { focused = true }
    }

    /// A name, and not one of the sidebar's own views.
    nonisolated static func canSave(_ name: String) -> Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !BoardSavedView.isReserved(name)
    }

    private func save() {
        guard Self.canSave(name) else { return }
        onSave(name)
    }
}

/// A switch in the accent, drawn by us: AppKit's goes grey when the window
/// isn't key. 28 × 16, as the study draws it.
struct AccentSwitchStyle: ToggleStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 8) {
                configuration.label
                Spacer(minLength: 8)
                Capsule().fill(configuration.isOn ? SettingsTheme.accent : Color.primary.opacity(0.15))
                    .frame(width: 28, height: 16)
                    .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                        Circle().fill(.white).frame(width: 12, height: 12).padding(2)
                            .shadow(color: .black.opacity(0.2), radius: 1, y: 1)
                    }
                    .animation(Motion.press(reduceMotion), value: configuration.isOn)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(configuration.isOn ? .isSelected : [])
        .accessibilityValue(configuration.isOn ? "On" : "Off")
    }
}
