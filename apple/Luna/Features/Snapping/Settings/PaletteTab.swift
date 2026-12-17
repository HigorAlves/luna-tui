import SwiftUI
import LunaDesign
import BuddyEngine

/// Settings → Snapping → Palette: what each of the palette's eight slots
/// shows, one of Luna's cards or a layout of your own, in the order the
/// palette lays them out (two rows of four) and the keyboard palette numbers them.
struct PaletteTab: View {
    @Bindable var service: SnapService

    /// A card a slot can show, as its menu lists it.
    struct Choice: Equatable, Hashable, Sendable {
        var ref: CardRef
        var name: String
    }

    /// What a slot offers: the eight cards Luna ships, then your layouts.
    nonisolated static func choices(layouts: [SnapLayout]) -> [Choice] {
        BuiltinCard.allCases.map { Choice(ref: .builtin($0), name: $0.name) }
            + layouts.map { Choice(ref: .custom($0.id), name: $0.name) }
    }

    /// The line beside a card: its zones by the names the shortcuts have,
    /// or how many zones a layout of your own has, which are not named.
    nonisolated static func zoneSummary(_ card: PaletteCard) -> String {
        let names = card.zones.compactMap { zone in
            zone.id.flatMap { id in SnapCommand.defaults.first { $0.id == id }?.label }
        }
        if !names.isEmpty, names.count == card.zones.count { return names.joined(separator: " · ") }
        return card.zones.count == 1 ? "1 zone" : "\(card.zones.count) zones"
    }

    nonisolated static func footnote(paletteKey: String?) -> String {
        let keys = paletteKey.map { "With \($0), 1 to 8 pick a card." } ?? "From the keyboard, 1 to 8 pick a card."
        return "Drag a window to the notch and these are the cards it offers, in two rows of four. \(keys) Picking a card another slot shows swaps the two."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsSectionHeader(title: "Cards", symbol: "square.grid.2x2")
            SettingsCard {
                ForEach(Array(service.cards.enumerated()), id: \.offset) { index, card in
                    slotRow(index, card)
                }
            }
            HStack(alignment: .top, spacing: 12) {
                SettingsFootnote(text: Self.footnote(paletteKey: paletteKey))
                Spacer(minLength: 0)
                Button("Reset to Default") { service.slots = .default }
                    .disabled(service.slots == .default)
            }
        }
    }

    private var paletteKey: String? {
        service.commands.first { $0.id == .palette }?.shortcut?.display
    }

    private func slotRow(_ index: Int, _ card: PaletteCard) -> some View {
        HStack(spacing: 12) {
            Text("\(index + 1)")
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 18, height: 18)
                .background(SettingsTheme.tile, in: .rect(cornerRadius: 5, style: .continuous))
                .accessibilityLabel("Slot \(index + 1)")
            SnapCardPreview(card: card)
            Text(Self.zoneSummary(card))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Picker("Slot \(index + 1)", selection: choice(index, card)) {
                let choices = Self.choices(layouts: service.layouts)
                ForEach(choices.prefix(BuiltinCard.allCases.count), id: \.ref) { Text($0.name).tag($0.ref) }
                if choices.count > BuiltinCard.allCases.count {
                    Divider()
                    ForEach(choices.dropFirst(BuiltinCard.allCases.count), id: \.ref) { Text($0.name).tag($0.ref) }
                }
            }
            .labelsHidden()
            .frame(width: 160)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(minHeight: 44)
    }

    /// The card the slot shows — the one drawn, a deleted layout's default
    /// included — and, when another is picked, the slots with it there.
    private func choice(_ index: Int, _ card: PaletteCard) -> Binding<CardRef> {
        Binding(get: { card.ref }, set: { service.slots = service.slots.placing($0, at: index) })
    }
}

/// A palette card in small: the island's card scaled down, its zones placed
/// by the same rule (`SnapPaletteGeometry.zoneRect`), in Settings' colours.
struct SnapCardPreview: View {
    let card: PaletteCard
    var scale: CGFloat = 0.42

    var body: some View {
        let size = CGSize(width: SnapPaletteGeometry.cardSize.width * scale,
                          height: SnapPaletteGeometry.cardSize.height * scale)
        let bounds = CGRect(origin: .zero, size: size)
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 8 * scale + 1, style: .continuous)
                .fill(SettingsTheme.tile)
                .overlay(RoundedRectangle(cornerRadius: 8 * scale + 1, style: .continuous)
                    .strokeBorder(SettingsTheme.cardStroke))
            ForEach(card.zones.indices, id: \.self) { i in
                let rect = SnapPaletteGeometry.zoneRect(card.zones[i].frame, in: bounds, scale: scale)
                // Center on the screen card is drawn over maximize, a shade stronger.
                let inner = SnapIslandView.isInner(i, of: card)
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(inner ? SettingsTheme.accent.opacity(0.45) : SettingsTheme.accentWash)
                    .overlay(RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .strokeBorder(SettingsTheme.accent.opacity(0.7), lineWidth: 1))
                    .frame(width: rect.width, height: rect.height)
                    .offset(x: rect.minX, y: rect.minY)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .accessibilityElement()
        .accessibilityLabel(card.name)
    }
}
