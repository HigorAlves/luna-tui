import SwiftUI
import LunaDesign

/// A key as the sheet and the menu list it, in the actions menu's row: what
/// it does (a key that asks first ends in "…"), why it is off, the `:`
/// command that does the same, its cap.
struct KeyRowLine: View {
    let row: KeyRow
    /// The surface to open first, for a key found elsewhere.
    var elsewhere: String? = nil
    /// Under the cursor or the pointer.
    var lifted = false
    /// The menu's rows have their glyphs; the sheet's don't.
    var glyph = false
    let onRun: () -> Void

    var body: some View {
        let off = !row.isOn || elsewhere != nil
        Button(action: onRun) {
            ActionRow(symbol: glyph ? row.symbol : nil, title: row.title, detail: Self.why(row, elsewhere: elsewhere), note: row.command.map { ":\($0)" }, keys: row.keycap,
                      destructive: row.risk == .destructive, off: off, lifted: lifted)
                // One that is off has no accent: the cursor still shows on it.
                .background(lifted && off ? SettingsTheme.tile : .clear, in: .rect(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        // Not `.disabled`: that would grey it twice. One that is off says why.
        .accessibilityAddTraits(off ? [] : .isButton)
        .help(Self.help(row))
    }

    nonisolated static func why(_ row: KeyRow, elsewhere: String? = nil) -> String? {
        elsewhere.map { "Off: open \($0) first" } ?? row.reason.map { "Off: \($0)" }
    }

    nonisolated static func help(_ row: KeyRow) -> String {
        why(row) ?? "\(row.title) (\(row.keycap))"
    }
}

/// A card's search or command field: the list's, on its tile.
struct KeyField: View {
    let symbol: String
    let prompt: String
    @Binding var text: String
    var keys = FieldKeys.list
    let onKey: (KeyInput) -> Bool
    @Environment(\.keyRouter) private var router
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: symbol).foregroundStyle(.secondary)
            TextField(prompt, text: $text).textFieldStyle(.plain).overlayField($focused, router).fieldKeys(keys, router, onKey)
        }
        .popoverField()
    }
}

/// As tall as its list, up to a limit past which the list (`ViewThatFits`) scrolls.
struct UpToHeight: Layout {
    let limit: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let ideal = subviews.first?.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)) ?? .zero
        return CGSize(width: proposal.width ?? ideal.width, height: min(ideal.height, limit, proposal.height ?? .infinity))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// A command's usage and what it does, on one line where both fit, else the
/// words under it: an argument is never cut.
struct KeyUsage: View {
    let usage: String
    let label: String
    var size: CGFloat = 12.5

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { line.lineLimit(1).fixedSize(); Spacer(minLength: 8); words.lineLimit(1).fixedSize() }
            VStack(alignment: .leading, spacing: 1) { line.fixedSize(horizontal: false, vertical: true); words }
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var line: some View { Text(verbatim: usage).font(.system(size: size, design: .monospaced)) }
    private var words: some View { Text(label).font(.system(size: 11.5)).foregroundStyle(.secondary) }
}

/// A key and its verb at a card's foot: "↩ run".
struct KeyHint: View {
    let key: String
    let verb: String
    var body: some View { HStack(spacing: 4) { ListKeycap(key); Text(verb) } }
}

extension View {
    /// The ground a key surface floats on, the study's popover: solid, a
    /// hairline ring, the popover's shadow.
    func keyCard() -> some View {
        background(WindowChrome.raised, in: .rect(cornerRadius: 12, style: .continuous))
            .background(SettingsTheme.page, in: .rect(cornerRadius: 12, style: .continuous))
            .clipShape(.rect(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
            // 0 14 36 of the study's ink at 14 %: CSS's blur is twice SwiftUI's radius.
            .shadow(color: Color(red: 30 / 255, green: 20 / 255, blue: 70 / 255).opacity(0.14), radius: 18, y: 14)
    }

    /// A list's section heading in a key surface.
    func keyHeading() -> some View {
        font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            .padding(.horizontal, 10).padding(.top, 10).padding(.bottom, 4)
    }
}
