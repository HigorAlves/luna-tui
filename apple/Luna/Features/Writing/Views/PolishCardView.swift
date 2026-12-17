import SwiftUI
import LunaDesign
import BuddyEngine

/// The colours of the polish card in one of its two looks. A fix's kind keeps
/// its own colour in both: a meaning, the same for every buddy.
struct CardPalette {
    let text: Color
    let secondary: Color
    let surface: Color
    let stroke: Color
    let well: Color
    let focus: Color
    let removed: Color
    let inserted: Color
    let insertedWash: Color
    let primary: Color
    let onPrimary: Color

    @MainActor
    static func of(_ look: WritingSettings.Look, scheme: ColorScheme) -> CardPalette {
        switch look {
        case .island:
            // A piece of the island: black in every theme, its accents the island's.
            CardPalette(text: Color.white.opacity(0.94), secondary: Color(hex: "#A3A5AC"),
                        surface: Color(hex: "#151619"), stroke: Color(hex: "#2C2E34"),
                        well: Color.white.opacity(0.05), focus: Color.white.opacity(0.07),
                        removed: Color(hex: "#F2726B"), inserted: Color.white.opacity(0.94),
                        insertedWash: Color(hex: "#4CC38A").opacity(0.18),
                        primary: Color(hex: IslandButtonStyle.primaryFill(lifted: false)), onPrimary: .black)
        case .glass:
            CardPalette(text: .primary, secondary: .secondary, surface: .clear, stroke: Color.primary.opacity(0.1),
                        well: Color.primary.opacity(0.05), focus: Color.primary.opacity(0.07),
                        removed: Color(nsColor: .systemRed), inserted: .primary,
                        insertedWash: Color(nsColor: .systemGreen).opacity(0.18),
                        primary: SettingsTheme.accent, onPrimary: SettingsTheme.onAccent)
        }
    }
}

extension FixKind {
    /// The dot beside a fix: a meaning, never the buddy's theme.
    var hex: String {
        switch self {
        case .grammar:     "#F2726B"
        case .spelling:    "#E0A548"
        case .punctuation: "#E0A548"
        case .capitalization: "#E0A548"
        case .clarity:     "#5FA2F5"
        case .wordChoice:  "#4CC38A"
        case .tone:        "#A58CF5"
        }
    }

    var label: String {
        switch self {
        case .grammar: "Grammar"
        case .spelling: "Spelling"
        case .punctuation: "Punctuation"
        case .capitalization: "Capital letters"
        case .clarity: "Clarity"
        case .wordChoice: "Word choice"
        case .tone: "Tone"
        }
    }
}

/// The card's words for where the text came from.
extension SourcedText {
    var sourceLabel: String {
        switch origin {
        case .selection, .copiedSelection: "Selection" + (appName.map { " · \($0)" } ?? "")
        case .clipboard: "From your clipboard · \(text.split(whereSeparator: \.isWhitespace).count) words"
        case .service: "From " + (appName ?? "Services")
        }
    }

    /// Whether the result goes back in place, or onto the clipboard.
    var replacesInPlace: Bool { origin == .selection || origin == .copiedSelection }
}

/// The polish card: a header, the text as a proofreader marks it, the fixes
/// (the focused one with its reason), and the keys. Drawn in a `PolishPanel`
/// next to the text, or inside the island (`inIsland`), where the island's
/// own surface is the card's.
struct PolishCardView: View {
    let service: WritingService
    var look: WritingSettings.Look = .island
    var inIsland = false
    /// Tapped buttons go where the keys go.
    var act: (PolishKey) -> Void = { _ in }

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(IslandState.self) private var islandState

    static let width: CGFloat = 390
    /// Room around the card for its shadow, inside the panel.
    static let shadowMargin: CGFloat = 22

    var body: some View {
        let palette = CardPalette.of(inIsland ? .island : look, scheme: scheme)
        Group {
            if let session = service.session {
                content(session, palette)
            }
        }
        .foregroundStyle(palette.text)
        .environment(\.colorScheme, (inIsland || look == .island) ? .dark : scheme)
    }

    @ViewBuilder
    private func content(_ session: PolishSession, _ p: CardPalette) -> some View {
        let body = VStack(alignment: .leading, spacing: 8) {
            header(session, p)
            textWell(session, p)
            if case .modelUnavailable(let line) = session.status {
                Label(line, systemImage: "info.circle")
                    .font(.system(size: 11))
                    .foregroundStyle(p.secondary)
            }
            if case .rewrite(let tone) = session.mode {
                rewriteSection(session, tone: tone, p)
            } else {
                fixList(session, p)
                if !session.tone.isEmpty { toneLine(session.tone, p) }
            }
            footer(session, p)
        }
        if inIsland {
            body
        } else {
            body
                .padding(EdgeInsets(top: 11, leading: 12, bottom: 10, trailing: 12))
                .frame(width: Self.width, alignment: .leading)
                .background(cardSurface(p))
                .padding(Self.shadowMargin)
        }
    }

    @ViewBuilder
    private func cardSurface(_ p: CardPalette) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        if look == .glass {
            Color.clear
                .glassEffect(.regular, in: shape)
                .shadow(color: .black.opacity(0.18), radius: 16, y: 8)
        } else {
            shape.fill(p.surface)
                .overlay(shape.strokeBorder(p.stroke, lineWidth: 1))
                .shadow(color: .black.opacity(0.42), radius: 18, y: 10)
        }
    }

    // MARK: - Header

    private func header(_ s: PolishSession, _ p: CardPalette) -> some View {
        HStack(spacing: 8) {
            if !inIsland {
                BuddyPreviewView(buddy: islandState.buddySettings.buddy,
                                 state: s.status == .checking ? .thinking : .idle)
                    .frame(width: 22, height: 22)
            }
            Text(title(s)).font(.system(size: 13, weight: .bold))
            if s.status == .checking { TypingDotsView(color: p.secondary) }
            Text(s.source.sourceLabel)
                .font(.system(size: 10.5))
                .foregroundStyle(p.secondary)
                .lineLimit(1)
                .padding(.horizontal, 7).padding(.vertical, 1.5)
                .overlay(Capsule().strokeBorder(p.stroke, lineWidth: 1))
            Spacer(minLength: 4)
            if let engine = s.engine {
                Label(engine.displayName, systemImage: engine.symbol)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(p.secondary)
                    .labelStyle(.titleAndIcon)
            }
        }
    }

    private func title(_ s: PolishSession) -> String {
        if case .rewrite(let tone) = s.mode { return tone.label }
        if s.fixes.isEmpty { return s.status == .checking ? "Checking" : "Looks good" }
        return s.fixes.count == 1 ? "1 fix" : "\(s.fixes.count) fixes"
    }

    // MARK: - The text

    private func textWell(_ s: PolishSession, _ p: CardPalette) -> some View {
        ScrollView {
            Group {
                if case .rewrite = s.mode {
                    Text(s.rewrites.indices.contains(s.rewriteIndex) ? s.rewrites[s.rewriteIndex] : s.source.text)
                        .foregroundStyle(s.rewrites.isEmpty ? p.secondary : p.text)
                } else {
                    Text(DiffText.attributed(s.source.text, fixes: s.fixes, removed: p.removed,
                                             inserted: p.inserted, insertedWash: p.insertedWash))
                }
            }
            .font(.system(size: 12.5))
            .lineSpacing(2)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: inIsland ? 64 : 110)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 9).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(p.well))
    }

    // MARK: - The fixes

    @ViewBuilder
    private func fixList(_ s: PolishSession, _ p: CardPalette) -> some View {
        if !s.fixes.isEmpty {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 1) {
                        ForEach(Array(s.fixes.enumerated()), id: \.element.id) { index, fix in
                            fixRow(fix, focused: index == s.focus, explaining: s.explaining, p).id(fix.id)
                                .contentShape(Rectangle())
                                .onTapGesture { service.update { $0.focus = index } }
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: inIsland ? 70 : 168)
                .fixedSize(horizontal: false, vertical: true)
                .onAppear {
                    if s.fixes.indices.contains(s.focus) { proxy.scrollTo(s.fixes[s.focus].id, anchor: .center) }
                }
                .onChange(of: s.focus) { _, focus in
                    guard s.fixes.indices.contains(focus) else { return }
                    withAnimation(Motion.select(reduceMotion)) { proxy.scrollTo(s.fixes[focus].id) }
                }
            }
        }
    }

    private func fixRow(_ fix: Fix, focused: Bool, explaining: Bool, _ p: CardPalette) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Circle().fill(Color(hex: fix.kind.hex)).frame(width: 7, height: 7)
                    .accessibilityLabel(fix.kind.label)
                Text(fix.original.isEmpty ? "add “\(fix.replacement)”" : "\(fix.original) → \(fix.replacement)")
                    .font(.system(size: 12.5, weight: fix.isOn ? .semibold : .medium))
                    .strikethrough(!fix.isOn)
                    .foregroundStyle(fix.isOn ? p.text : p.secondary)
                    .lineLimit(1)
                Spacer(minLength: 6)
                if focused {
                    Button { service.toggle(fix.id) } label: {
                        HStack(spacing: 3) {
                            Text(fix.isOn ? "drop" : "bring back")
                            KeyCap("⌫", p)
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10.5))
                    .foregroundStyle(p.secondary)
                }
            }
            if focused, fix.why.isEmpty, explaining {
                Text("Finding the reason…")
                    .font(.system(size: 11.5))
                    .foregroundStyle(p.secondary)
                    .padding(.leading, 15)
            } else if focused, !fix.why.isEmpty {
                Text(fix.why)
                    .font(.system(size: 11.5))
                    .foregroundStyle(p.secondary)
                    .padding(.leading, 15)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(focused ? p.focus : .clear))
        .animation(Motion.select(reduceMotion), value: focused)
    }

    private func toneLine(_ tone: [String], _ p: CardPalette) -> some View {
        HStack(spacing: 5) {
            Text("Sounds").foregroundStyle(p.secondary)
            ForEach(tone, id: \.self) { word in
                Text(word)
                    .font(.system(size: 10.5, weight: .semibold))
                    .padding(.horizontal, 7).padding(.vertical, 1)
                    .background(Capsule().fill(p.well))
            }
        }
        .font(.system(size: 11))
    }

    // MARK: - Rewrite

    @ViewBuilder
    private func rewriteSection(_ s: PolishSession, tone: Tone, _ p: CardPalette) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            WrapLayout(spacing: 5) {
                ForEach(Array(Tone.allCases.enumerated()), id: \.element) { index, t in
                    Button { act(.tone(index)) } label: {
                        HStack(spacing: 4) {
                            Text("\(index + 1)").opacity(0.55)
                            Text(t.label)
                        }
                        .font(.system(size: 10.5, weight: .semibold))
                        .fixedSize()
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Capsule().fill(t == tone ? p.text.opacity(0.9) : p.well))
                        .foregroundStyle(t == tone ? (look == .glass && !inIsland ? Color(nsColor: .windowBackgroundColor) : .black) : p.text)
                        .overlay(Capsule().strokeBorder(t == s.defaultTone && t != tone ? p.secondary : .clear, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .help(t.label)
                }
            }
            HStack(spacing: 6) {
                if s.rewrites.count > 1 {
                    Text("\(s.rewriteIndex + 1) of \(s.rewrites.count)").foregroundStyle(p.secondary)
                    KeyCap("←", p); KeyCap("→", p)
                }
                if let note = s.rewriteNote {
                    Text(note).foregroundStyle(p.secondary).lineLimit(2)
                } else if s.rewrites.isEmpty {
                    Text("Writing it…").foregroundStyle(p.secondary)
                }
                Spacer()
                Button { act(.anotherVersion) } label: { HStack(spacing: 3) { Text("Another"); KeyCap("R", p) } }
                    .buttonStyle(.plain)
                    .foregroundStyle(p.secondary)
                    .disabled(s.rewrites.isEmpty)
            }
            .font(.system(size: 11))
        }
    }

    // MARK: - Footer

    private func footer(_ s: PolishSession, _ p: CardPalette) -> some View {
        let rewriting: Bool = if case .rewrite = s.mode { true } else { false }
        return HStack(spacing: 6) {
            CardButton(s.source.replacesInPlace ? "Replace" : "Copy fixed", key: "⏎", primary: true, p) {
                act(.replace)
            }
            if s.source.replacesInPlace {
                CardButton("Copy", key: "⌘C", p) { act(.copy) }
            } else if Self.canPaste {
                CardButton("Paste here", key: "⌘⏎", p) { act(.pasteHere) }
            }
            CardButton(rewriting ? "Fixes" : "Rewrite", key: "⇥", p) { act(.switchMode) }
            Spacer(minLength: 4)
            Text(rewriting ? "1–6 tone · esc" : "↑↓ · esc")
                .font(.system(size: 10.5))
                .foregroundStyle(p.secondary)
        }
        .padding(.top, 2)
    }

    /// Pasting into another app needs Accessibility: the direct build only.
    static var canPaste: Bool {
        #if APPSTORE
        false
        #else
        true
        #endif
    }
}

/// A key's cap, in the card's small type.
private struct KeyCap: View {
    let key: String
    let palette: CardPalette

    init(_ key: String, _ palette: CardPalette) {
        self.key = key
        self.palette = palette
    }

    var body: some View {
        Text(key)
            .font(.system(size: 9.5, weight: .semibold))
            .padding(.horizontal, 3.5).padding(.vertical, 0.5)
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(palette.secondary.opacity(0.5), lineWidth: 1))
    }
}

/// The card's capsule buttons, each with the key that does the same.
private struct CardButton: View {
    let title: String
    let key: String
    let primary: Bool
    let palette: CardPalette
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(_ title: String, key: String, primary: Bool = false, _ palette: CardPalette, action: @escaping () -> Void) {
        self.title = title
        self.key = key
        self.primary = primary
        self.palette = palette
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(title).font(.system(size: 11.5, weight: .semibold))
                Text(key).font(.system(size: 10, weight: .semibold)).opacity(0.6)
            }
            .padding(.horizontal, 10).padding(.vertical, 4)
            .foregroundStyle(primary ? palette.onPrimary : palette.text)
            .background(Capsule().fill(primary ? palette.primary : palette.well.opacity(hovering ? 2.2 : 1.4)))
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(Motion.press(reduceMotion)) { hovering = h } }
    }
}

/// A one-line card for when there is nothing to polish, or something to say after.
struct PolishNoticeView: View {
    let message: String
    var look: WritingSettings.Look = .island
    @Environment(\.colorScheme) private var scheme
    @Environment(IslandState.self) private var islandState

    var body: some View {
        let p = CardPalette.of(look, scheme: scheme)
        HStack(spacing: 8) {
            BuddyPreviewView(buddy: islandState.buddySettings.buddy).frame(width: 20, height: 20)
            Text(message).font(.system(size: 12, weight: .medium)).fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(p.text)
        .padding(.horizontal, 12).padding(.vertical, 9)
        .frame(maxWidth: 320, alignment: .leading)
        .background {
            let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
            if look == .glass {
                Color.clear.glassEffect(.regular, in: shape)
            } else {
                shape.fill(p.surface).overlay(shape.strokeBorder(p.stroke, lineWidth: 1))
            }
        }
        .shadow(color: .black.opacity(0.3), radius: 14, y: 6)
        .padding(PolishCardView.shadowMargin)
        .environment(\.colorScheme, look == .island ? .dark : scheme)
    }
}
