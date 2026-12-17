import SwiftUI
import LunaDesign

/// The engine's pieces as the Harness studies draw them, shared by Settings →
/// Start on this Mac and (PR 2) every other place an engine is picked: the mark, the
/// "Lighter model" pill and glyph, the Ready pill, and the menu itself — a
/// chip that opens the five choices (`HarnessApple.dc.html` panel 1). Drawn
/// here rather than with a stock `Menu`, which can't show a mark, a pill or a
/// greyed row with its reason, and goes grey when the window isn't key.

/// An engine's mark: the study's colour square, with its glyph when large.
struct HarnessMark: View {
    let engine: HarnessEngine
    var size: CGFloat = 14
    var dimmed = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * (size > 20 ? 0.26 : 0.29), style: .continuous)
        Group {
            if let logo = engine.logo {
                if size > 20 {
                    // A card's tile: the logo on the card's own ground, as Settings draws brands.
                    shape.fill(SettingsTheme.card)
                        .overlay(shape.strokeBorder(SettingsTheme.cardStroke))
                        .overlay { Image(logo).resizable().scaledToFit().padding(size * 0.2) }
                } else {
                    Image(logo).resizable().scaledToFit()
                }
            } else {
                // Apple has no logo in the assets: its colour, its symbol.
                shape.fill(Color(hex: engine.markHex))
                    .overlay { Image(systemName: engine.symbol).font(.system(size: size * 0.52, weight: .semibold)).foregroundStyle(.white) }
            }
        }
        .frame(width: size, height: size)
        .opacity(dimmed ? 0.5 : 1)
        .accessibilityHidden(true)
    }
}

/// The study's amber, for Apple's tag, glyph and warning, in both appearances.
enum HarnessInk {
    static func amberText(_ scheme: ColorScheme) -> Color { Color(hex: scheme == .dark ? "#F3C969" : "#6B4A00") }
    static func amberGlyph(_ scheme: ColorScheme) -> Color { Color(hex: scheme == .dark ? "#F3C969" : "#9A5B00") }
    static func amberWash(_ scheme: ColorScheme) -> Color { Color(hex: scheme == .dark ? "#3A2E12" : "#FBF0D9") }
    static func warnBox(_ scheme: ColorScheme) -> Color { Color(hex: scheme == .dark ? "#2E2612" : "#FBF3E2") }
    static func warnText(_ scheme: ColorScheme) -> Color { Color(hex: scheme == .dark ? "#EBD9A8" : "#5C4300") }
    static func green(_ scheme: ColorScheme) -> Color { Color(hex: scheme == .dark ? "#6EE7B0" : "#0E6B45") }
}

/// "Lighter model", wherever Apple Intelligence is offered.
struct HarnessLighterPill: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        Text("Lighter model").font(.system(size: 11))
            .padding(.horizontal, 8).padding(.vertical, 1)
            .foregroundStyle(HarnessInk.amberText(scheme))
            .background(HarnessInk.amberWash(scheme), in: .capsule)
    }
}

/// The small warning glyph beside Apple's name in a chip: "Lighter model".
struct HarnessLighterGlyph: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        Image(systemName: "exclamationmark.triangle").font(.system(size: 10, weight: .semibold))
            .foregroundStyle(HarnessInk.amberGlyph(scheme))
            .accessibilityLabel("Lighter model")
    }
}

/// A choice's state, as its card row shows it: Ready in green, the rest grey
/// (a resting key amber).
struct HarnessReadyPill: View {
    let readiness: HarnessReadiness
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let (ink, wash): (Color, Color) = switch readiness {
        case .ready: (HarnessInk.green(scheme), Color(hex: "#14C37C").opacity(scheme == .dark ? 0.2 : 0.12))
        case .resting: (HarnessInk.amberText(scheme), HarnessInk.amberWash(scheme))
        default: (.secondary, Color.primary.opacity(0.05))
        }
        Text(readiness.pill()).font(.system(size: 11)).lineLimit(1).fixedSize()
            .padding(.horizontal, 8).padding(.vertical, 1)
            .foregroundStyle(ink)
            .background(wash, in: .capsule)
    }
}

/// The study's pop-up: a light fill, the mark, the name, Apple's glyph, a chevron.
struct HarnessChip<Label: View>: View {
    let open: Bool
    let action: () -> Void
    @ViewBuilder let label: () -> Label
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                label()
                Image(systemName: ComposerChip<EmptyView>.chevron(open: open)).font(.system(size: 8, weight: .bold))
                    .foregroundStyle(open ? AnyShapeStyle(SettingsTheme.accent) : AnyShapeStyle(.secondary))
            }
            .font(.system(size: 12)).lineLimit(1).fixedSize()
            .foregroundStyle(.primary)
            .padding(.horizontal, 9).frame(height: 24)
            .background(open ? SettingsTheme.accentWash : Color.primary.opacity(hovered ? 0.08 : 0.045),
                        in: .rect(cornerRadius: 7, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityAddTraits(open ? .isSelected : [])
    }
}

/// An engine choice's chip and its list. `allowsNone` adds a first row
/// ("None"), for the fallback. A row that can't run is greyed with its
/// reason; a · API row not set up asks for its key through `onAddKey`.
struct HarnessEngineMenu: View {
    /// What the menu is for, for VoiceOver: "Start runs on".
    let label: String
    let selection: HarnessChoice?
    let items: [HarnessMenuItem]
    var allowsNone = false
    var noneLabel = "None"
    var noneDetail = "Start waits, and the ticket says why"
    /// What "None" means where it inherits (a ticket follows its project,
    /// a project its recipe): the chip shows it, its row names it.
    var inherited: HarnessChoice? = nil
    let onPick: (HarnessChoice?) -> Void
    var onAddKey: ((HarnessChoice) -> Void)? = nil

    @State private var open = false

    var body: some View {
        HarnessChip(open: open, action: { open.toggle() }) {
            if let shown = selection ?? inherited {
                HarnessMark(engine: shown.engine)
                Text(shown.name)
                if shown.isLighter { HarnessLighterGlyph() }
            } else {
                Text(noneLabel)
            }
        }
        .accessibilityLabel(label)
        .accessibilityValue(selection?.name ?? inherited.map { "\(noneLabel), \($0.name)" } ?? noneLabel)
        .popover(isPresented: $open, arrowEdge: .bottom) {
            HarnessEngineList(items: items, chosen: selection, allowsNone: allowsNone, noneLabel: noneLabel,
                              noneDetail: inherited.map { noneDetail.isEmpty ? $0.name : "\(noneDetail) · \($0.name)" } ?? noneDetail) { picked in
                open = false
                if let picked, let item = items.first(where: { $0.choice == picked }), item.action == .addKey {
                    onAddKey?(picked)
                } else {
                    onPick(picked)
                }
            }
        }
    }
}

/// The five rows, as the study's engine menu draws them.
struct HarnessEngineList: View {
    let items: [HarnessMenuItem]
    let chosen: HarnessChoice?
    var allowsNone = false
    var noneLabel = "None"
    var noneDetail = ""
    let onPick: (HarnessChoice?) -> Void
    @State private var hovered: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            if allowsNone {
                row(id: "none", on: chosen == nil, enabled: true, action: { onPick(nil) }) {
                    Image(systemName: "nosign").font(.system(size: 10)).foregroundStyle(.secondary).frame(width: 14, height: 14)
                    Text(noneLabel).frame(maxWidth: .infinity, alignment: .leading)
                    Text(noneDetail).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Divider().padding(.vertical, 4).padding(.horizontal, 6)
            }
            ForEach(items) { item in
                if item.startsEngine { Divider().padding(.vertical, 4).padding(.horizontal, 6) }
                let enabled = item.action != .unavailable
                row(id: item.id, on: chosen == item.choice, enabled: enabled, top: item.lighter, action: { onPick(item.choice) }) {
                    HarnessMark(engine: item.choice.engine, dimmed: item.action != .pick)
                        .padding(.top, item.lighter ? 2 : 0)
                    if item.lighter {
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 6) { Text(item.choice.name); HarnessLighterPill() }
                            Text(item.detail).font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        Text(item.choice.name).frame(maxWidth: .infinity, alignment: .leading)
                            .foregroundStyle(item.action == .pick ? .primary : .secondary)
                        Text(item.detail).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .font(.system(size: 12.5))
        .padding(5)
        .frame(width: 340)
    }

    private func row<Content: View>(id: String, on: Bool, enabled: Bool, top: Bool = false, action: @escaping () -> Void,
                                    @ViewBuilder content: () -> Content) -> some View {
        Button(action: action) {
            HStack(alignment: top ? .top : .center, spacing: 9) {
                content()
                Image(systemName: "checkmark").font(.system(size: 10, weight: .bold))
                    .foregroundStyle(SettingsTheme.accent).opacity(on ? 1 : 0)
            }
            .padding(.horizontal, 9).padding(.vertical, 6)
            .background(on ? SettingsTheme.accentWash : hovered == id && enabled ? SettingsTheme.tile : .clear,
                        in: .rect(cornerRadius: 6, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .onHover { hovered = $0 ? id : (hovered == id ? nil : hovered) }
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
