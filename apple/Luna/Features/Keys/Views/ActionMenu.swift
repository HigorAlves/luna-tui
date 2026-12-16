import SwiftUI
import LunaDesign

/// The x menu, as Git's actions menu: the keys that act on the item in focus,
/// with the ones only it has first, off ones dim with why. A key runs its
/// row, as outside it.
struct ActionMenu: View {
    let desk: KeyDesk
    let cursor: Int
    @State private var hovered: KeyRow.ID?

    var body: some View {
        let rows = desk.shown.menu
        // What destroys is under a divider, where something is over it.
        let apart = rows.first?.risk == .destructive ? nil : rows.first { $0.risk == .destructive }?.id
        let current = hovered ?? (rows.indices.contains(cursor) ? rows[cursor].id : nil)
        VStack(alignment: .leading, spacing: 0) {
            Text("Actions").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 6)
            ForEach(rows) { row in
                if row.id == apart {
                    Rectangle().fill(Color.primary.opacity(0.07)).frame(height: 1).padding(.horizontal, 14).padding(.vertical, 4)
                }
                KeyRowLine(row: shown(row), lifted: row.id == current, glyph: true) { desk.pickMenu(row) }
                    .onHover { if $0 { hovered = row.id } else if hovered == row.id { hovered = nil } }
                    .padding(.horizontal, 6)
            }
        }
        .padding(.vertical, 6)
        .frame(width: 400)
        .keyCard()
        // The keys move on from where they were, not from under the pointer.
        .onChange(of: cursor) { _, _ in hovered = nil }
    }

    /// In the menu a menu-only key is its letter: the x is already pressed.
    private func shown(_ row: KeyRow) -> KeyRow {
        var row = row
        row.keycap = row.sequences.compactMap(\.menuStroke?.keycap).joined(separator: " ")
        return row
    }
}

/// The legend row: a key and its verb, pairs 14 apart on a hairline foot.
private struct KeyLegend<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 14) { content }
            .font(.system(size: 11)).foregroundStyle(.secondary)
            .padding(.horizontal, 16).padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .top) { Rectangle().fill(WindowChrome.hairline).frame(height: 1) }
    }
}

struct KeyLegendItem: View {
    let keys: String
    let verb: String
    var body: some View { HStack(spacing: 5) { InspectorKeycap(keys: keys); Text(verb).lineLimit(1) }.fixedSize() }
}

/// After a prefix has waited: its second keys and what each does, in the
/// footer's place.
struct WhichKeyStrip: View {
    let prefix: KeyStroke
    let rows: [(key: String, row: KeyRow)]
    let onPick: (KeyRow) -> Void

    var body: some View {
        KeyLegend {
            InspectorKeycap(keys: prefix.keycap)
            ForEach(rows, id: \.key) { key, row in
                Button { onPick(row) } label: { KeyLegendItem(keys: key, verb: row.legend).opacity(row.isOn ? 1 : 0.55) }
                    .buttonStyle(.plain)
                    .help(KeyRowLine.help(row))
            }
            KeyLegendItem(keys: "esc", verb: "cancel")
            Spacer(minLength: 0)
        }
        .background(SettingsTheme.page)
    }
}

/// Why the last key did nothing: a short line at the foot, in the footer's place.
struct KeyNotice: View {
    let text: String

    var body: some View {
        KeyLegend { Text(text).foregroundStyle(GitInk.strong).lineLimit(1) }
            .background(SettingsTheme.page)
    }
}

/// The foot of a surface: the heaviest keys that work now, as many as fit, then ?.
struct KeyFooter: View {
    let desk: KeyDesk

    var body: some View {
        let table = desk.shown
        ViewThatFits(in: .horizontal) {
            ForEach([9, 7, 5, 3, 1], id: \.self) { n in line(table, table.footer(n)) }
        }
    }

    private func line(_ table: KeyTable, _ rows: [KeyRow]) -> some View {
        KeyLegend {
            ForEach(rows) { item($0) }
            Spacer(minLength: 0)
            if let help = table.rows.first(where: { KeyShell.action(of: $0.id, part: $0.id.part) == .help }) { item(help) }
        }
    }

    private func item(_ row: KeyRow) -> some View {
        Button { desk.fire(row) } label: { KeyLegendItem(keys: row.keycap, verb: row.legend) }
            .buttonStyle(.plain)
            .help(KeyRowLine.help(row))
    }
}
