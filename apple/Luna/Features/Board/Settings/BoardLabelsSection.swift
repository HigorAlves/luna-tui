import SwiftUI
import LunaDesign

/// Settings → Board → Labels: each label's colour, whether it counts toward
/// the workday, its name (renamed on every task that has it) and, after a
/// confirmation, its removal from every task.
struct BoardLabelsSection: View {
    @Environment(BoardStore.self) var store
    /// The label whose name is being edited, and the name as typed.
    @State private var renaming: String?
    @State private var draft = ""
    @State private var refused: String?
    /// The label whose Delete was pressed, waiting on the confirmation.
    @State private var deleting: String?
    @FocusState private var nameFocused: Bool

    /// A stored hue as a swatch of the palette: an older board gave labels past
    /// the eighth colour an index of their own, which the cards drew round.
    nonisolated static func swatch(_ hue: Int) -> Int {
        let n = BoardPalette.hexes.count
        return ((hue % n) + n) % n
    }

    /// What the delete confirmation says.
    nonisolated static func deleteMessage(_ name: String, uses: Int) -> String {
        uses == 0 ? "No task has it."
            : "It comes off the \(uses == 1 ? "task" : "\(uses) tasks") that \(uses == 1 ? "has" : "have") it. The tasks stay."
    }

    var body: some View {
        let labels = store.board.labels
        if !labels.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                SettingsSectionHeader(title: "Labels", symbol: "tag")
                SettingsCard {
                    ForEach(labels) { label in row(label) }
                }
                SettingsFootnote(text: refused ?? "A new label comes from #label in Quick capture or a task's chips. Renaming one renames it on every task.")
            }
            .confirmationDialog("Delete the label “\(deleting ?? "")”?",
                                isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                                titleVisibility: .visible, presenting: deleting) { name in
                Button("Delete", role: .destructive) { store.deleteLabel(name); deleting = nil }
                Button("Cancel", role: .cancel) { deleting = nil }
            } message: { name in
                Text(Self.deleteMessage(name, uses: store.uses(ofLabel: name)))
            }
        }
    }

    private func row(_ label: BoardLabel) -> some View {
        HStack(spacing: 10) {
            HuePicker(name: label.name, selection: Self.swatch(label.hue)) { h in store.editLabel(label.name) { $0.hue = h } }
                .frame(width: 22)
            if renaming == label.name {
                TextField("Label name", text: $draft)
                    .textFieldStyle(.roundedBorder).font(.system(size: 13)).frame(maxWidth: 200)
                    .focused($nameFocused)
                    .onSubmit { commitRename(label.name) }
                    .onExitCommand { renaming = nil; refused = nil }
                    .onChange(of: nameFocused) { _, focused in if !focused, renaming == label.name { commitRename(label.name) } }
                    .accessibilityLabel("New name for \(label.name)")
            } else {
                Text(label.name).font(.system(size: 13)).lineLimit(1)
            }
            Spacer(minLength: 12)
            Toggle("Counts toward the workday", isOn: Binding(get: { !label.excludedFromCapacity },
                                                             set: { v in store.editLabel(label.name) { $0.excludedFromCapacity = !v } }))
                .toggleStyle(.checkbox).font(.system(size: 11))
            Button { startRename(label.name) } label: { Image(systemName: "pencil") }
                .buttonStyle(.borderless).help("Rename").accessibilityLabel("Rename \(label.name)")
            Button { deleting = label.name } label: { Image(systemName: "trash") }
                .buttonStyle(.borderless).help("Delete").accessibilityLabel("Delete \(label.name)")
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .frame(minHeight: 44)
    }

    private func startRename(_ name: String) {
        draft = name
        refused = nil
        renaming = name
        nameFocused = true
    }

    private func commitRename(_ name: String) {
        guard renaming == name else { return }
        if store.renameLabel(name, to: draft) {
            refused = nil
            renaming = nil
        } else {
            let fresh = draft.trimmingCharacters(in: .whitespacesAndNewlines)
            refused = fresh.isEmpty ? "⚠️ A label needs a name." : "⚠️ Another label is called “\(fresh)”."
        }
    }
}

/// A label's colour: its swatch, opening the palette's eight. Drawn here, not
/// a stock `Picker`, which goes grey while the window is not key.
private struct HuePicker: View {
    let name: String
    let selection: Int
    let pick: (Int) -> Void
    @State private var open = false

    var body: some View {
        Button { open.toggle() } label: {
            Circle().fill(Color(hex: BoardPalette.hexes[selection])).frame(width: 14, height: 14)
                .overlay(Circle().strokeBorder(SettingsTheme.cardStroke))
                .frame(width: 22, height: 22).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help("Colour")
        .accessibilityLabel("\(name)'s colour")
        .accessibilityValue("Colour \(selection + 1) of \(BoardPalette.hexes.count)")
        .accessibilityAdjustableAction { direction in
            let n = BoardPalette.hexes.count
            switch direction {
            case .increment: pick((selection + 1) % n)
            case .decrement: pick((selection + n - 1) % n)
            @unknown default: break
            }
        }
        .popover(isPresented: $open, arrowEdge: .bottom) {
            HStack(spacing: 6) {
                ForEach(BoardPalette.hexes.indices, id: \.self) { h in
                    Button { pick(h); open = false } label: {
                        Circle().fill(Color(hex: BoardPalette.hexes[h])).frame(width: 18, height: 18)
                            .overlay(Circle().strokeBorder(h == selection ? Color.primary : .clear, lineWidth: 2).padding(-3))
                            .frame(width: 26, height: 26).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Colour \(h + 1)")
                    .accessibilityAddTraits(h == selection ? .isSelected : [])
                }
            }
            .padding(10)
        }
    }
}
