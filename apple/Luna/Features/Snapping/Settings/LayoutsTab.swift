import SwiftUI
import LunaDesign

/// Settings → Snapping → Layouts: your own cards. The list on the left, the
/// chosen layout on the 24 × 12 grid on the right, and below it its name,
/// its shortcut — which cycles the window through the zones, A then B — and
/// the palette slot it takes.
struct LayoutsTab: View {
    @Bindable var service: SnapService
    @Environment(IslandState.self) private var island
    @State private var selected: UUID?
    /// The zone selected on the grid, by its place in the layout.
    @State private var zone: Int?
    @State private var conflict: String?
    @State private var confirmingDelete = false

    /// Opens on `layout`, its zone `zone` selected: what a snapshot shows.
    init(service: SnapService, layout: UUID? = nil, zone: Int? = nil) {
        self.service = service
        _selected = State(initialValue: layout)
        _zone = State(initialValue: zone)
    }

    /// What the layout's shortcut does, beside it.
    nonisolated static func cycleLine(count: Int) -> String {
        guard count > 1 else { return "puts the window on A" }
        return "cycles " + (0..<count).map(LayoutLetters.letter).joined(separator: " → ")
    }

    /// A new layout: two halves to start from, so it is never an empty card,
    /// named "Layout N" for the lowest N no layout has.
    nonisolated static func newLayout(existing: [SnapLayout]) -> SnapLayout {
        let names = Set(existing.map(\.name))
        let n = (1...).first { !names.contains("Layout \($0)") }!
        return SnapLayout(name: "Layout \(n)",
                          zones: [GridFrame(col: 0, row: 0, cols: 12, rows: 12), GridFrame(col: 12, row: 0, cols: 12, rows: 12)],
                          shortcut: nil)
    }

    /// Each slot by the card Luna would show there without this layout:
    /// "Center & Sidebars, slot 7" while the layout holds slot 7.
    nonisolated static func slotNames(cards: [PaletteCard], layout: UUID) -> [String] {
        cards.prefix(PaletteSlots.count).enumerated().map { i, card in
            let name = card.ref == .custom(layout) ? BuiltinCard.allCases[i].name : card.name
            return "\(name), slot \(i + 1)"
        }
    }

    /// The list takes what the grid leaves of the pane's 484 pt, so the
    /// grid's right edge is the cards' below it.
    private static let listWidth: CGFloat = 484 - 14 - LayoutEditing.canvas.width

    private var current: SnapLayout? {
        service.layouts.first { $0.id == selected } ?? service.layouts.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let layout = current {
                HStack(alignment: .top, spacing: 14) {
                    list(selected: layout.id)
                    VStack(alignment: .leading, spacing: 8) {
                        LayoutEditor(zones: binding(layout.id, \.zones, layout.zones), selection: $zone)
                        zonesLine(layout)
                    }
                }
                fields(layout)
            } else {
                empty
            }
        }
        .onChange(of: selected) { zone = nil }
    }

    // MARK: - The list

    private func list(selected id: UUID) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(service.layouts) { layout in
                let on = layout.id == id
                Button {
                    selected = layout.id
                } label: {
                    HStack(spacing: 6) {
                        Text(layout.name.isEmpty ? "Untitled" : layout.name)
                            .font(.system(size: 12.5, weight: on ? .semibold : .regular))
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Text(layout.shortcut?.display ?? "—")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 8).padding(.vertical, 6)
                    .background(on ? SettingsTheme.accentWash : .clear, in: .rect(cornerRadius: 6, style: .continuous))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
            newButton
                .padding(.horizontal, 8).padding(.vertical, 6)
        }
        .padding(6)
        .frame(width: Self.listWidth, alignment: .topLeading)
        .background(SettingsTheme.card, in: .rect(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(SettingsTheme.cardStroke))
    }

    private var newButton: some View {
        Button {
            let layout = Self.newLayout(existing: service.layouts)
            service.layouts.append(layout)
            selected = layout.id
        } label: {
            // The one action in the list: the buddy's accent, as Add is elsewhere.
            Label("New Layout", systemImage: "plus")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(SettingsTheme.accent)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Under the grid

    private func zonesLine(_ layout: SnapLayout) -> some View {
        HStack(spacing: 8) {
            Text(layout.zones.count == 1 ? "1 zone" : "\(layout.zones.count) zones")
                .font(.system(size: 11, weight: .medium))
            Text(zone == nil ? "Drag across free cells to add one" : "⌫ removes the selected zone")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            if let zone {
                Button("Remove \(LayoutLetters.letter(zone))") { remove(zone, from: layout) }
                    .controlSize(.small)
                    .disabled(layout.zones.count < 2)
            }
        }
        .frame(width: LayoutEditing.canvas.width)
    }

    private func remove(_ index: Int, from layout: SnapLayout) {
        let rest = LayoutEditing.remove(index, from: layout.zones)
        guard rest != layout.zones else { return }
        binding(layout.id, \.zones, layout.zones).wrappedValue = rest
        zone = nil
    }

    // MARK: - The fields

    private func fields(_ layout: SnapLayout) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if let conflict {
                Label(conflict, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 2)
            }
            SettingsCard {
                SettingsRow(title: "Name", symbol: "character.cursor.ibeam") {
                    TextField("Name", text: binding(layout.id, \.name, layout.name))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 200)
                }
                SettingsRow(title: "Shortcut", symbol: "keyboard", subtitle: Self.cycleLine(count: layout.zones.count),
                            refusal: service.refusedShortcuts[.layout(layout.id)]?.message) {
                    HStack(spacing: 8) {
                        SnapShortcutRecorder(shortcut: shortcut(of: layout))
                        Button {
                            shortcut(of: layout).wrappedValue = nil
                        } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                        .opacity(layout.shortcut == nil ? 0 : 1)
                        .help("Clear this shortcut")
                        .accessibilityLabel("Clear \(layout.name)'s shortcut")
                    }
                }
                SettingsRow(title: "In the palette", symbol: "square.grid.2x2", subtitle: "Takes the place of this card") {
                    Picker("In the palette", selection: slot(of: layout)) {
                        Text("Not in the palette").tag(Int?.none)
                        Divider()
                        ForEach(Array(Self.slotNames(cards: service.cards, layout: layout.id).enumerated()), id: \.offset) {
                            Text($0.element).tag(Int?.some($0.offset))
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                SettingsRow(title: "Delete this layout", symbol: "trash") {
                    Button("Delete…", role: .destructive) { confirmingDelete = true }
                }
            }
            SettingsFootnote(text: "A layout is a card of your own. Zones never overlap; the shortcut lands the window on A, and pressed again while it is there, on the next.")
        }
        .confirmationDialog("Delete “\(layout.name)”?", isPresented: $confirmingDelete) {
            Button("Delete Layout", role: .destructive) { delete(layout) }
        } message: {
            Text("Its shortcut stops working, and its palette slot shows Luna's card again.")
        }
    }

    private var empty: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsCard {
                SettingsRow(title: "No layouts yet", symbol: "rectangle.split.3x1",
                            subtitle: "Draw your own card on the grid, put it in the palette, and give it a shortcut that cycles its zones.") {
                    newButton
                }
            }
        }
    }

    // MARK: - Writing

    private func binding<Value>(_ id: UUID, _ keyPath: WritableKeyPath<SnapLayout, Value>, _ fallback: Value) -> Binding<Value> {
        Binding(get: { service.layouts.first { $0.id == id }?[keyPath: keyPath] ?? fallback },
                set: { new in
                    guard let i = service.layouts.firstIndex(where: { $0.id == id }) else { return }
                    service.layouts[i][keyPath: keyPath] = new
                })
    }

    /// Refuses a combination a command or another layout has, and says which.
    private func shortcut(of layout: SnapLayout) -> Binding<KeyboardShortcut?> {
        let stored = binding(layout.id, \.shortcut, layout.shortcut)
        return Binding(get: { stored.wrappedValue }, set: { new in
            if let new, let owner = ShortcutsTab.owner(of: new, commands: service.commands, layouts: service.layouts,
                                                       others: SnapService.otherShortcuts(of: island),
                                                       except: .layout(layout.id)) {
                conflict = "\(owner) already uses \(new.display)"
                return
            }
            conflict = nil
            stored.wrappedValue = new
        })
    }

    private func slot(of layout: SnapLayout) -> Binding<Int?> {
        Binding(get: { service.slots.slot(of: .custom(layout.id)) }, set: { slot in
            if let slot {
                service.slots = service.slots.placing(.custom(layout.id), at: slot)
            } else {
                service.slots = service.slots.removing(.custom(layout.id))
            }
        })
    }

    private func delete(_ layout: SnapLayout) {
        service.slots = service.slots.removing(.custom(layout.id))
        service.layouts.removeAll { $0.id == layout.id }
        selected = nil
    }
}
