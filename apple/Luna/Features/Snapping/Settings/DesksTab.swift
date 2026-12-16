import SwiftUI
import LunaDesign

/// Settings → Snapping → Desks: each saved desk with its thumbnail, as the
/// palette's Desks side draws it, its name, displays and windows, the key
/// that puts it back, whether it opens apps that aren't running and is
/// offered when its displays connect; Put Back and Delete. Below the list,
/// saving the windows as they are as a new desk.
struct DesksTab: View {
    @Bindable var service: SnapService
    /// The displays connected now, to name a desk's: live, or a snapshot's own.
    var screens: @MainActor () -> [DeskScreen] = { DeskService.liveScreens() }
    @State private var deleting: DeskSummary?

    /// A key a desk can be given, as its menu lists it.
    struct KeyChoice: Equatable, Hashable, Sendable {
        /// 1 to 9; 0 for none.
        var slot: Int
        var label: String
    }

    /// A desk's displays by name — "Built-in + Studio Display" — read off the
    /// shape it was saved on (`DisplayShape.signature`) and the displays
    /// connected now: one not connected goes by its size.
    nonisolated static func displaySummary(_ shape: String, screens: [DeskScreen]) -> String {
        let names = shape.split(separator: "|").compactMap { part -> String? in
            let numbers = part.split(whereSeparator: { "x@,".contains($0) }).compactMap { Int($0) }
            guard numbers.count == 4 else { return nil }
            let (w, h, x, y) = (numbers[0], numbers[1], numbers[2], numbers[3])
            if let screen = screens.first(where: {
                Int($0.frame.width) == w && Int($0.frame.height) == h && Int($0.frame.minX) == x && Int($0.frame.minY) == y
            }) {
                return SnapIslandView.chipName(screen.name)
            }
            return "\(w) × \(h)"
        }
        return names.isEmpty ? "No displays" : names.joined(separator: " + ")
    }

    nonisolated static func windows(_ count: Int) -> String {
        switch count {
        case 0: "No windows"
        case 1: "1 window"
        default: "\(count) windows"
        }
    }

    /// None, then the nine desk keys as they are bound (a key's shortcut can
    /// be changed or cleared in Shortcuts). A key another desk has says so:
    /// choosing it takes it from that desk (`DeskService.setSlot`).
    nonisolated static func keyChoices(for desk: DeskSummary, desks: [DeskSummary],
                                       commands: [SnapCommand]) -> [KeyChoice] {
        let ids: [SnapCommand.ID] = [.desk1, .desk2, .desk3, .desk4, .desk5, .desk6, .desk7, .desk8, .desk9]
        return [KeyChoice(slot: 0, label: "None")] + ids.enumerated().map { i, id in
            let slot = i + 1
            var label = commands.first { $0.id == id }?.shortcut?.display ?? "Desk \(slot), no shortcut"
            if let other = desks.first(where: { $0.slot == slot && $0.id != desk.id }) { label += ", from \(other.name)" }
            return KeyChoice(slot: slot, label: label)
        }
    }

    /// What saving does and where a desk comes back from, with the
    /// palette's key as it is bound (`paletteKey`), or none.
    nonisolated static func footnote(paletteKey: String?) -> String {
        let palette = paletteKey.map { "⇥ with \($0) open" } ?? "⇥ with the palette open"
        return "Saves every window on every display as it is now, as the next desk, on the next free key. A desk comes back with its key, from the palette's Desks side (\(palette)), or from the menu bar. A key another desk has moves to the desk it is given to."
    }

    nonisolated static let emptyLine = "Save the windows on every display as a desk, then put them all back with one key."
    nonisolated static let unavailableLine = "Desks aren't available right now: they need the island running, in the direct download."

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let desks = service.desks {
                if desks.desks.isEmpty {
                    SettingsCard {
                        SettingsRow(title: "No desks yet", symbol: "rectangle.3.group", subtitle: Self.emptyLine) { EmptyView() }
                    }
                } else {
                    let connected = screens()
                    ForEach(desks.desks) { row($0, in: desks, screens: connected) }
                }
                SettingsAccentButton("Save Current Windows as a Desk") { desks.saveNext() }
                    .padding(.top, 4)
                SettingsFootnote(text: Self.footnote(paletteKey: service.commands.first { $0.id == .palette }?.shortcut?.display))
            } else {
                SettingsFootnote(text: Self.unavailableLine)
            }
        }
        .confirmationDialog("Delete “\(deleting?.name ?? "")”?", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { desk in
            Button("Delete Desk", role: .destructive) { service.desks?.delete(desk.id) }
        } message: { _ in
            Text("The windows stay where they are; only the saved desk goes, and its key with it.")
        }
    }

    private func row(_ desk: DeskSummary, in desks: DeskService, screens: [DeskScreen]) -> some View {
        SettingsCard {
            HStack(spacing: 12) {
                DeskThumbnail.Pair(displays: desk.displays)
                VStack(alignment: .leading, spacing: 3) {
                    DeskNameField(name: desk.name) { desks.rename(desk.id, to: $0) }
                    Text("\(Self.displaySummary(desk.displayShape, screens: screens)) · \(Self.windows(desk.windowCount))")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Button("Put Back") { desks.startPutBack(desk.id) }
                    .controlSize(.small)
                Button { deleting = desk } label: {
                    Image(systemName: "trash").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Delete this desk")
                .accessibilityLabel("Delete \(desk.name)")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            SettingsRow(title: "Key", symbol: "keyboard") {
                Picker("Key", selection: Binding(get: { desk.slot }, set: { desks.setSlot(desk.id, $0) })) {
                    ForEach(Self.keyChoices(for: desk, desks: desks.desks, commands: service.commands), id: \.slot) {
                        Text($0.label).tag($0.slot)
                    }
                }
                .labelsHidden()
                .fixedSize()
            }
            SettingsToggleRow(title: "Open apps that aren't running", symbol: "app.badge",
                              isOn: Binding(get: { desk.openMissingApps }, set: { desks.setOpenMissingApps(desk.id, $0) }))
            SettingsToggleRow(title: "Offer when these displays connect", symbol: "display.2",
                              isOn: Binding(get: { desk.offerOnConnect }, set: { desks.setOfferOnConnect(desk.id, $0) }))
        }
    }
}

/// A desk's name, edited in place and kept when Return is pressed or the
/// field is left — not on every key, each of which would save the store.
private struct DeskNameField: View {
    let name: String
    let commit: (String) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("Name", text: $text)
            .textFieldStyle(.plain)
            .font(.system(size: 13, weight: .semibold))
            .focused($focused)
            .onAppear { text = name }
            .onChange(of: name) { if !focused { text = name } }
            .onSubmit(save)
            .onChange(of: focused) { if !focused { save() } }
            .help("Click to rename")
            .accessibilityLabel("Desk name")
    }

    private func save() {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else {
            text = name
            return
        }
        if trimmed != name { commit(trimmed) }
    }
}
