import SwiftUI
import LunaDesign

/// The composer's selectors as one family (docs/design/agents/agents-page.html#composer):
/// one chip for model, effort, mode and Saver, and one list for what each
/// opens: the same row, check, detail line and keys. Drawn here rather than
/// with a stock `Menu`, which goes grey when the window is not key and can
/// only mark a pick by writing " ✓" into its label.

/// A selector's chip. At rest it has no fill and a grey chevron; hovered it
/// takes the tile; open it keeps the accent wash, its label turns the accent
/// and its chevron points up, key window or not.
public struct ComposerChip<Label: View>: View {
    public let open: Bool
    public var help: String = ""
    public var chevron = true
    /// The attach chip, a glyph alone, sits a little tighter.
    public var padding: CGFloat = 9
    public let action: () -> Void
    @ViewBuilder public let label: () -> Label

    public init(open: Bool, help: String = "", chevron: Bool = true, padding: CGFloat = 9, action: @escaping () -> Void, @ViewBuilder label: @escaping () -> Label) {
        self.open = open
        self.help = help
        self.chevron = chevron
        self.padding = padding
        self.action = action
        self.label = label
    }
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// On the island's black a chip at rest keeps a faint tile, as the
    /// notch's components draw it (`onNotchBlack()`).
    @Environment(\.composerChipRestsOnTile) private var restsOnTile

    public var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                label()
                if chevron {
                    Image(systemName: Self.chevron(open: open)).font(.system(size: 8, weight: .bold))
                        .foregroundStyle(open ? AnyShapeStyle(SettingsTheme.accent) : AnyShapeStyle(.tertiary))
                }
            }
            .font(.system(size: 12)).lineLimit(1).fixedSize()
            .foregroundStyle(open ? AnyShapeStyle(SettingsTheme.accent) : AnyShapeStyle(.primary))
            .padding(.horizontal, padding).frame(height: 26)
            .background(Self.fill(open: open, hovered: hovered, restsOnTile: restsOnTile), in: .rect(cornerRadius: 7, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(help)
        .onHover { hovered = $0 }
        .animation(Motion.press(reduceMotion), value: open)
        .accessibilityAddTraits(open ? .isSelected : [])
    }

    @MainActor public static func fill(open: Bool, hovered: Bool, restsOnTile: Bool = false) -> Color {
        // On black (`restsOnTile`) the notch's own fills: white at 8 %, 12 % under the pointer.
        if open { return SettingsTheme.accentWash }
        if restsOnTile { return Color.white.opacity(hovered ? 0.12 : 0.08) }
        return hovered ? SettingsTheme.tile : .clear
    }

    /// Down at rest, up while its list is open.
    public nonisolated static func chevron(open: Bool) -> String { open ? "chevron.up" : "chevron.down" }
}

/// A key as the lists print it: ⌘1, ↑↓, ↩, esc, ⇧⇥ on a hairline keycap.
public struct ListKeycap: View {
    public let key: String
    public init(_ key: String) { self.key = key }
    public var body: some View {
        Text(key).font(.system(size: 10.5).monospacedDigit()).foregroundStyle(.secondary)
            .padding(.horizontal, 4).padding(.vertical, 1)
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(.secondary.opacity(0.35), lineWidth: 1))
    }
}

/// The keys every list takes, at its foot.
public struct PopoverKeys: View {

    public init() {
    }
    public var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 4) { ListKeycap("↑↓"); Text("move") }
            HStack(spacing: 4) { ListKeycap("↩"); Text("pick") }
            HStack(spacing: 4) { ListKeycap("esc"); Text("close") }
        }
    }
}

/// One row of a `PopoverList`.
public struct PopoverListRow: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public var detail: String? = nil
    /// Drawn in a tile before the title: a mode's glyph.
    public var symbol: String? = nil
    /// Effort's rising bars, filled in the accent up to the level; 0 draws
    /// them empty (the model's own default).
    public var bars: Double? = nil
    /// Its key, shown at the row's end ("⌘1"): the digit picks it.
    public var key: Int? = nil
    /// Set apart under a divider, in the approval colour: Full access.
    public var caution = false
    /// Shown but not chosen: a harness this session cannot switch to.
    public var disabled = false
    /// A small capital tag at the row's end: how an engine is paid for ("API KEY").
    public var badge: PopoverBadge? = nil
    /// A model's star (Labs: Session tools): true starred, false offered on hover; nil none.
    public var star: Bool? = nil
    /// A small heading over the row when it differs from the row before's: "Favourites", "All".
    public var section: String? = nil
    /// Why it can't be picked: dimmed, said as "Off: …" under the title, and
    /// still a row, whose click says it too.
    public var off: String? = nil
    /// Ticked or not, a box before the title: one of several picks.
    public var ticked: Bool? = nil
    /// Its key as typed ("a", "3"), where the list is picked by keys of its own.
    public var keycap: String? = nil
    /// A value at its end: "Risk … medium".
    public var value: String? = nil

    public init(id: String, title: String, detail: String? = nil, symbol: String? = nil, bars: Double? = nil, key: Int? = nil, caution: Bool = false, disabled: Bool = false, badge: PopoverBadge? = nil, star: Bool? = nil, section: String? = nil, off: String? = nil, ticked: Bool? = nil, keycap: String? = nil, value: String? = nil) {
        self.id = id
        self.title = title
        self.detail = detail
        self.symbol = symbol
        self.bars = bars
        self.key = key
        self.caution = caution
        self.disabled = disabled
        self.badge = badge
        self.star = star
        self.section = section
        self.off = off
        self.ticked = ticked
        self.keycap = keycap
        self.value = value
    }
}

/// A row's tag: its words, in a colour by meaning on a wash of it (white when none).
public struct PopoverBadge: Equatable, Sendable {
    public let text: String
    public var hex: String? = nil

    public init(text: String, hex: String? = nil) {
        self.text = text
        self.hex = hex
    }
}

/// A list's header: "Effort · Opus 5.5".
public struct PopoverHead: View {
    public let title: String
    public var detail: String? = nil

    public init(title: String, detail: String? = nil) {
        self.title = title
        self.detail = detail
    }

    public var body: some View {
        HStack(spacing: 0) {
            Text(title).foregroundStyle(.primary)
            if let detail { Text(" · \(detail)").fontWeight(.regular).foregroundStyle(.secondary) }
        }
        .font(.system(size: 13, weight: .semibold)).lineLimit(1)
        .padding(.horizontal, 14).padding(.vertical, 10)
    }
}

extension View {
    /// A list's search field on its tile.
    public func popoverField() -> some View {
        font(.system(size: 12.5))
            .padding(.horizontal, 9).frame(height: 30)
            .background(SettingsTheme.tile, in: .rect(cornerRadius: 7, style: .continuous))
    }

    /// A list's foot: its keys, or a note.
    public func popoverFoot() -> some View {
        font(.system(size: 11)).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 14).padding(.vertical, 8)
    }
}

/// One row of a list, as every selector draws it.
public struct PopoverRowView: View {
    public let row: PopoverListRow
    public let on: Bool
    public let highlighted: Bool
    /// Whether the row picked has its check: a list whose cursor is the pick shows the wash alone.
    public var marksPick = true
    public var onStar: ((String) -> Void)? = nil
    public let onPick: () -> Void

    public init(row: PopoverListRow, on: Bool, highlighted: Bool, marksPick: Bool = true, onStar: ((String) -> Void)? = nil, onPick: @escaping () -> Void) {
        self.row = row
        self.on = on
        self.highlighted = highlighted
        self.marksPick = marksPick
        self.onStar = onStar
        self.onPick = onPick
    }
    @Environment(\.colorScheme) private var colorScheme

    private var approval: Color { Color(hex: StateInk.approval) }
    /// Full access's title: the approval colour, darkened to read on white.
    private var cautionInk: Color { colorScheme == .dark ? approval : approval.mix(with: .black, by: 0.42) }

    public var body: some View {
        Button(action: onPick) {
            HStack(spacing: 10) {
                if let ticked = row.ticked { FilterCheckbox(on: ticked).frame(width: 26) }
                if let bars = row.bars {
                    Image(systemName: "cellularbars", variableValue: bars)
                        .font(.system(size: 13))
                        .foregroundStyle(bars > 0 ? AnyShapeStyle(SettingsTheme.accent) : AnyShapeStyle(.tertiary))
                        .frame(width: 24)
                }
                if let symbol = row.symbol { tile(symbol, on: on, caution: row.caution) }
                VStack(alignment: .leading, spacing: 1) {
                    Text(row.title).font(.system(size: 13, weight: on ? .semibold : .regular))
                        .foregroundStyle(row.caution ? cautionInk : .primary)
                    if let off = row.off {
                        Text("Off: \(off)").font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(2)
                    } else if let detail = row.detail, !detail.isEmpty {
                        Text(detail).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                Spacer(minLength: 8)
                if let badge = row.badge { badgeView(badge) }
                if let star = row.star, let onStar, star || highlighted {
                    Button { onStar(row.id) } label: {
                        Image(systemName: star ? "star.fill" : "star").font(.system(size: 12))
                            .foregroundStyle(star ? AnyShapeStyle(Color(hex: StateInk.approval)) : AnyShapeStyle(.secondary))
                    }
                    .buttonStyle(.plain)
                    .help(star ? "Take it out of your favourites" : "Star it: favourites lead every model list")
                }
                if let value = row.value { Text(value).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1) }
                if on, marksPick {
                    Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(SettingsTheme.accent)
                }
                if let key = row.key { ListKeycap("⌘\(key)") }
                if let keycap = row.keycap { ListKeycap(keycap) }
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(PopoverList<EmptyView>.rowFill(on: on, highlighted: highlighted && !row.disabled), in: .rect(cornerRadius: 8, style: .continuous))
            .contentShape(.rect)
            .opacity(row.disabled ? 0.45 : row.off != nil ? 0.55 : 1)
        }
        .buttonStyle(.plain)
        .disabled(row.disabled)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func badgeView(_ badge: PopoverBadge) -> some View {
        let ink = badge.hex.map { colorScheme == .dark ? NotchInk.text($0) : Color(hex: $0).mix(with: .black, by: 0.3) }
        return Text(badge.text).font(.system(size: 9.5, weight: .bold)).lineLimit(1).fixedSize()
            .foregroundStyle(ink.map(AnyShapeStyle.init) ?? AnyShapeStyle(.secondary))
            .padding(.horizontal, 6).padding(.vertical, 1)
            .background((badge.hex.map { Color(hex: $0) } ?? Color.primary).opacity(badge.hex == nil ? 0.1 : 0.2),
                        in: .rect(cornerRadius: 4, style: .continuous))
    }

    /// A mode's glyph on its tile: grey, the accent's when chosen, amber for Full access.
    private func tile(_ symbol: String, on: Bool, caution: Bool) -> some View {
        let fill: Color = caution ? approval.opacity(0.18) : on ? SettingsTheme.accent.opacity(0.16) : SettingsTheme.tile
        let ink: Color = caution ? cautionInk : on ? SettingsTheme.accent : .secondary
        return Image(systemName: symbol).font(.system(size: 12)).foregroundStyle(ink)
            .frame(width: 26, height: 26)
            .background(fill, in: .rect(cornerRadius: 7, style: .continuous))
    }
}

/// The list every selector opens: a header, an optional search, rows with a
/// check on the chosen one and a line saying what each is for, and a foot
/// with the keys or a note.
public struct PopoverList<Top: View>: View {
    /// The header; none for the model list, whose harness line heads it.
    public let title: String?
    /// After the title, in grey: "Effort · Opus 5.5".
    public var titleDetail: String? = nil
    public let rows: [PopoverListRow]
    public let chosen: String?
    public var search: Binding<String>? = nil
    public var searchPrompt = "Search"
    public var empty = "Nothing to choose."
    public var width: CGFloat = 300
    /// A link at the foot, after the keys: "Effort **High** ›".
    public var link: PopoverLink? = nil
    /// The foot in place of the keys: a note, or keys of its own.
    public var footer: AnyView? = nil
    /// No foot at all: the notch's engine menu, where the room is the island's.
    public var foot = true
    /// A row's star clicked (the model list's favourites); nil draws no stars.
    public var onStar: ((String) -> Void)? = nil
    public let onPick: (String) -> Void
    @ViewBuilder public var top: () -> Top

    @State private var highlighted = 0
    /// The search field has the keys when there is one, the list otherwise;
    /// either way ↑↓ and the digits reach the list.
    @FocusState private var fieldFocused: Bool
    @FocusState private var listFocused: Bool

    public init(title: String?, titleDetail: String? = nil, rows: [PopoverListRow], chosen: String?,
         search: Binding<String>? = nil, searchPrompt: String = "Search", empty: String = "Nothing to choose.",
         width: CGFloat = 300, link: PopoverLink? = nil, footer: AnyView? = nil, foot: Bool = true,
         onStar: ((String) -> Void)? = nil,
         onPick: @escaping (String) -> Void, @ViewBuilder top: @escaping () -> Top) {
        self.title = title; self.titleDetail = titleDetail; self.rows = rows; self.chosen = chosen
        self.search = search; self.searchPrompt = searchPrompt; self.empty = empty; self.width = width
        self.link = link; self.footer = footer; self.foot = foot; self.onStar = onStar; self.onPick = onPick; self.top = top
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            top()
            if let title {
                PopoverHead(title: title, detail: titleDetail)
                Divider()
            }
            if let search {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(searchPrompt, text: search).textFieldStyle(.plain).focused($fieldFocused)
                        .onSubmit { pick(highlighted) }
                        .onChange(of: search.wrappedValue) { _, _ in highlighted = Self.first(rows) }
                }
                .popoverField()
                .padding(.horizontal, 10).padding(.vertical, 8)
            }
            if rows.isEmpty {
                Text(empty).font(.system(size: 12)).foregroundStyle(.secondary).padding(.horizontal, 14).padding(.vertical, 10)
            }
            // A short list is laid out whole; only a long one scrolls.
            if rows.count > Self.scrollsPast {
                ScrollView { list }.scrollBounceBehavior(.basedOnSize).frame(maxHeight: 320)
            } else {
                list
            }
            if foot {
            Divider()
            HStack(spacing: 12) {
                if let footer { footer } else { PopoverKeys() }
                Spacer(minLength: 0)
                if let link {
                    Button(action: link.action) {
                        HStack(spacing: 3) {
                            Text(link.label)
                            Text(link.value).fontWeight(.semibold).foregroundStyle(.primary)
                            Text("›")
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .popoverFoot()
            }
        }
        .frame(width: width)
        .focusable(search == nil)
        .focused($listFocused)
        .focusEffectDisabled()
        .onKeyPress(.upArrow) { highlighted = Self.move(highlighted, by: -1, in: rows); return .handled }
        .onKeyPress(.downArrow) { highlighted = Self.move(highlighted, by: 1, in: rows); return .handled }
        .onKeyPress(.return) { pick(highlighted); return .handled }
        .onKeyPress(characters: .decimalDigits, phases: .down) { press in
            guard press.modifiers.contains(.command), let digit = Int(press.characters),
                  let i = rows.firstIndex(where: { $0.key == digit }) else { return .ignored }
            pick(i)
            return .handled
        }
        .onAppear {
            highlighted = Self.start(rows, chosen: chosen)
            if search == nil { listFocused = true } else { fieldFocused = true }
        }
    }

    /// More rows than this scroll.
    public static var scrollsPast: Int { 8 }

    private var list: some View {
        VStack(alignment: .leading, spacing: 1) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { i, row in
                if row.caution, i > 0 { Divider().padding(.vertical, 5).padding(.horizontal, 8) }
                if let section = row.section, i == 0 || rows[i - 1].section != section {
                    Text(section).font(.system(size: 11)).foregroundStyle(.secondary)
                        .padding(.horizontal, 10).padding(.top, i == 0 ? 2 : 6).padding(.bottom, 1)
                }
                PopoverRowView(row: row, on: row.id == chosen, highlighted: i == highlighted, onStar: onStar) {
                    if let i = rows.firstIndex(of: row) { pick(i) }
                }
                    .onHover { if $0 { highlighted = i } }
            }
        }
        .padding(.horizontal, 6).padding(.vertical, 6)
    }

    /// The chosen row keeps the accent wash; the one under the pointer or
    /// the keys takes the light tile.
    @MainActor public static func rowFill(on: Bool, highlighted: Bool) -> Color {
        on ? SettingsTheme.accentWash : highlighted ? SettingsTheme.tile : .clear
    }

    private func pick(_ index: Int) {
        guard rows.indices.contains(index), !rows[index].disabled else { return }
        onPick(rows[index].id)
    }

    /// Where the highlight starts: on the chosen row, else the first one that can be picked.
    public nonisolated static func start(_ rows: [PopoverListRow], chosen: String?) -> Int {
        rows.firstIndex { $0.id == chosen && !$0.disabled } ?? first(rows)
    }

    public nonisolated static func first(_ rows: [PopoverListRow]) -> Int {
        rows.firstIndex { !$0.disabled } ?? 0
    }

    /// One step up or down, round the ends, over rows that can be picked.
    public nonisolated static func move(_ index: Int, by step: Int, in rows: [PopoverListRow]) -> Int {
        guard rows.contains(where: { !$0.disabled }) else { return index }
        var i = index
        repeat { i = ((i + step) % rows.count + rows.count) % rows.count } while rows[i].disabled
        return i
    }
}

extension EnvironmentValues {
    /// A `ComposerChip` at rest keeps the tile instead of no fill: true on the island's black.
    @Entry public var composerChipRestsOnTile = false
}

/// The foot's link to another list: "Effort **High** ›".
public struct PopoverLink {
    public let label: String
    public let value: String
    public let action: () -> Void

    public init(label: String, value: String, action: @escaping () -> Void) {
        self.label = label
        self.value = value
        self.action = action
    }
}

extension PopoverList where Top == EmptyView {
    public init(title: String?, titleDetail: String? = nil, rows: [PopoverListRow], chosen: String?, width: CGFloat = 300,
         link: PopoverLink? = nil, footer: AnyView? = nil, foot: Bool = true, onPick: @escaping (String) -> Void) {
        self.init(title: title, titleDetail: titleDetail, rows: rows, chosen: chosen, width: width,
                  link: link, footer: footer, foot: foot, onPick: onPick) { EmptyView() }
    }
}
