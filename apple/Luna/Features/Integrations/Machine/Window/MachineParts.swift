#if !APPSTORE
import LunaMachine
import LunaDesign
import SwiftUI
import BuddyEngine

/// What a list shows besides its rows: why it can't be read (above what was
/// read), that it is being read, that it is empty.
struct MachineListFrame<Value: Equatable & Sendable, Content: View>: View {
    let window: MachineWindow
    let part: MachineOpsDomain.Part<Value>
    let noun: String
    let isEmpty: Bool
    let empty: (title: String, line: String)
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    MachineAwayCard(window: window, problem: part.problem, noun: noun, readAt: part.readAt)
                    if part.value == nil {
                        if part.problem == nil, window.ops.away == nil {
                            Text("Reading…").font(.system(size: 12)).foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.top, 40)
                        }
                    } else if isEmpty, !window.query.isEmpty {
                        HStack(spacing: 6) {
                            Text("Nothing matches “\(window.query)”.").foregroundStyle(.secondary)
                            Button("Clear the search") { window.query = "" }.buttonStyle(.plain).foregroundStyle(SettingsTheme.accent)
                        }
                        .font(.system(size: 12)).frame(maxWidth: .infinity).padding(.top, 40)
                    } else if isEmpty {
                        MachineEmpty(title: empty.title, line: empty.line).padding(.top, 24)
                    }
                    content()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14).padding(.vertical, 8)
                .hoverCardHost()
            }
            .onChange(of: window.pick) { _, id in if let id { scroll.scrollTo(id) } }
        }
    }
}

/// A check and one line: there is nothing to do here.
struct MachineEmpty: View {
    let title: String
    let line: String
    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: "checkmark").font(.system(size: 13, weight: .bold)).foregroundStyle(InspectorInk.added)
                .frame(width: 30, height: 30).background(InspectorInk.state(.finished).opacity(0.17), in: Circle())
            Text(title).font(.system(size: 12.5, weight: .semibold))
            Text(line).font(.system(size: 12)).foregroundStyle(GitInk.strong).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity).padding(14)
    }
}

/// Why it isn't read: the machine away, or this one thing refused, in its
/// words; how old what shows is; the way out. Nothing when all is well.
struct MachineAwayCard: View {
    @Environment(IslandState.self) private var island
    let window: MachineWindow
    let problem: String?
    let noun: String
    let readAt: Date?

    /// "It isn't running at …. The list shows what was read 2 h ago."
    nonisolated static func line(_ why: String, readAt: Date?, now: Date) -> String {
        (why.hasSuffix(".") ? why : why + ".") + (readAt.map { " What shows was read \(GitInbox.age($0, now: now)) ago." } ?? "")
    }

    var body: some View {
        if let down = window.ops.away {
            card("The Harness can't be reached", down, "Luna tries again by itself. Nothing is sent until it answers.")
        } else if let problem {
            card("\(noun) can't be read", problem, nil)
        }
    }

    private func card(_ title: String, _ why: String, _ advice: String?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle").font(.system(size: 12.5)).foregroundStyle(InspectorInk.approval).accessibilityHidden(true)
                Text(title).font(.system(size: 12.5, weight: .semibold))
            }
            Text(Self.line(why, readAt: readAt, now: window.now())).font(.system(size: 12)).foregroundStyle(GitInk.strong).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if let advice { Text(advice).font(.system(size: 12)).foregroundStyle(GitInk.faint).fixedSize(horizontal: false, vertical: true) }
            Button(advice == nil ? "Read it again" : "Open Settings → Integrations → Harness") {
                if advice == nil { window.ops.refresh(view: window.view) } else { island.openSettings(at: .machine) }
            }
            .buttonStyle(InspectorButtonStyle(tone: .grey, height: 24))
        }
        .inspectorCard(padding: EdgeInsets(top: 14, leading: 14, bottom: 14, trailing: 14))
        .frame(maxWidth: 460, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 6)
    }
}

struct MachineSectionHeader: View {
    let title: String
    let count: Int
    /// What the section is for, behind an ⓘ.
    var info: String? = nil
    var body: some View {
        HStack(spacing: 8) {
            Text(title)
            Text("\(count)").fontWeight(.medium).foregroundStyle(GitInk.faint)
            if let info { MachineInfoHint(text: info) }
        }
        .font(.system(size: 12, weight: .semibold)).foregroundStyle(GitInk.strong)
        .padding(.horizontal, 10).padding(.top, 12).padding(.bottom, 4)
        .accessibilityAddTraits(.isHeader)
    }
}

/// An ⓘ that says what a card or a section is for while the pointer is on it.
struct MachineInfoHint: View {
    let text: String
    @State private var shown = false

    var body: some View {
        Image(systemName: "info.circle")
            .font(.system(size: 11.5, weight: .regular))
            .foregroundStyle(shown ? Color.primary : Color.secondary)
            .contentShape(.rect)
            .onHover { shown = $0 }
            .popover(isPresented: $shown, arrowEdge: .bottom) {
                Text(text).font(.system(size: 12)).foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: 320, alignment: .leading).padding(12)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("About this")
            .accessibilityValue(text)
    }
}

/// A row: a lead in a fixed column, the title (the only thing cut) over one line of facts, its age last.
struct MachineRow<Lead: View, Trailing: View>: View {
    let window: MachineWindow
    let id: String
    let title: String
    var facts: [String] = []
    /// Amber, after the facts: what it waits for, what is late.
    var warns: String? = nil
    var dim = false
    var leadWidth: CGFloat = 40
    @ViewBuilder let lead: () -> Lead
    @ViewBuilder let trailing: () -> Trailing
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let on = window.pick == id
        Button { window.pick(id) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                lead().frame(width: leadWidth, alignment: .leading)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                    if !facts.isEmpty || warns != nil {
                        HStack(spacing: 0) {
                            Text(facts.joined(separator: " · ")).foregroundStyle(.secondary)
                            if let warns { Text((facts.isEmpty ? "" : " · ") + warns).foregroundStyle(InspectorInk.approval) }
                        }
                        .font(.system(size: 11)).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                trailing().font(.system(size: 11)).foregroundStyle(GitInk.faint)
                if window.ops.busy.contains(id) { ProgressView().controlSize(.mini) }
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .opacity(dim ? 0.6 : 1)
            .background(on ? SettingsTheme.accent.opacity(0.12) : hovered ? SettingsTheme.tile : .clear, in: .rect(cornerRadius: 8, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .animation(Motion.press(reduceMotion), value: on)
        .accessibilityAddTraits(on ? .isSelected : [])
        .id(id)
    }
}

/// A small tag in a state's colour, or grey.
struct MachineTag: View {
    let text: String
    var tone: BotState? = nil
    var body: some View {
        InspectorPill(text: text, fill: tone.map { InspectorInk.state($0).opacity(0.15) } ?? Color.primary.opacity(0.06), ink: tone.map { InspectorInk.ink($0) } ?? GitInk.strong,
                      size: 10.5, weight: .semibold, radius: 8)
    }
}

/// A card in an inspector or on the Floor: its name, what is at its right, its rows.
struct MachineCardBox<Trailing: View, Content: View>: View {
    let title: String
    /// What the card shows and why, behind an ⓘ beside the title.
    var info: String? = nil
    /// Grows to the height it is offered: two cards side by side end level.
    var fills = false
    @ViewBuilder var trailing: () -> Trailing
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(title).font(.system(size: 12.5, weight: .semibold))
                if let info { MachineInfoHint(text: info) }
                Spacer(minLength: 4)
                trailing().font(.system(size: 11)).foregroundStyle(.secondary)
            }
            content()
        }
        .font(.system(size: 12))
        .frame(maxWidth: fills ? .infinity : nil, maxHeight: fills ? .infinity : nil, alignment: .topLeading)
        .inspectorCard()
    }
}

extension MachineCardBox where Trailing == EmptyView {
    init(title: String, @ViewBuilder content: @escaping () -> Content) {
        self.init(title: title, trailing: { EmptyView() }, content: content)
    }
}

/// A fact of an inspector's card: a key and its value.
struct MachineFact: View {
    let label: String
    let value: String
    var tone: BotState? = nil
    init(_ label: String, _ value: String, tone: BotState? = nil) { (self.label, self.value, self.tone) = (label, value, tone) }
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label).foregroundStyle(.secondary).frame(width: 92, alignment: .leading)
            Text(value).foregroundStyle(tone.map { InspectorInk.ink($0) } ?? Color.primary).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: 12))
    }
}

/// The inspector: its head, its cards, what can be done (each with its key, or why it can't), and why the last act failed.
struct MachineInspectorFrame<Head: View, Cards: View>: View {
    let window: MachineWindow
    let id: String
    @ViewBuilder let head: () -> Head
    @ViewBuilder let cards: () -> Cards

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            head()
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    cards()
                    MachineActions(window: window)
                    GitSheetFailure(text: window.ops.refusals[id]).padding(.horizontal, 4)
                }
            }
            .scrollIndicators(.never)
            MachinePrimary(window: window)
        }
        .padding(.horizontal, 14).padding(.vertical, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// The acts of what is picked, as the keys have them: a click and a key end in the same place.
struct MachineActions: View {
    let window: MachineWindow
    var body: some View {
        let rows = window.desk.shown.rows.filter { $0.group == .item || $0.group == .gate }
        if !rows.isEmpty {
            VStack(spacing: 1) {
                ForEach(rows) { row in
                    KeyRowLine(row: shown(row), glyph: true) { window.desk.fire(row) }
                }
            }
            .padding(4)
            .background(.background, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
        }
    }

    /// Its command is the palette's to say; here the key is enough.
    private func shown(_ row: KeyRow) -> KeyRow {
        KeyRow(id: row.id, keycap: row.keycap, sequences: row.sequences, label: row.label, group: row.group, weight: row.weight, command: nil,
               risk: row.risk, symbol: row.symbol, word: row.word, availability: row.availability)
    }
}

/// The one primary button at the inspector's foot: the heaviest act that works now and can be undone or asks.
struct MachinePrimary: View {
    let window: MachineWindow
    var body: some View {
        if let row = Self.row(window.desk.shown) {
            Button { window.desk.fire(row) } label: {
                HStack(spacing: 6) {
                    Text(Self.title(row))
                    InspectorKeycap(keys: row.keycap, onAccent: true)
                }
            }
            .buttonStyle(InspectorButtonStyle(tone: .primary, height: 28, fullWidth: true))
        }
    }

    nonisolated static func row(_ table: KeyTable) -> KeyRow? {
        table.rows.filter { ($0.group == .item || $0.group == .gate) && $0.isOn && $0.risk != .destructive && $0.sequences.contains { if case .one = $0 { true } else { false } } }.max { $0.weight < $1.weight }
    }

    /// "approve: post the waiting draft" is "Approve…" on its button.
    nonisolated static func title(_ row: KeyRow) -> String {
        guard let colon = row.label.firstIndex(of: ":") else { return row.title }
        return String(row.label[..<colon]).sentence + (row.risk == .none && !row.label.hasSuffix("…") ? "" : "…")
    }
}

/// An inspector's text card: a stranger's words, whole.
struct MachineTextCard: View {
    let title: String
    let text: String
    var body: some View {
        if !text.isEmpty {
            MachineCardBox(title: title) {
                Text(verbatim: text).font(.system(size: 12)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

extension MachineWindow {
    /// "2 d"; nothing for a time that can't be read.
    func age(_ text: String?) -> String? { text.flatMap { MachineTime.age($0, now: now()) } }
}
#endif
