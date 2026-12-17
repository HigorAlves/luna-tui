import SwiftUI
import LunaDesign

/// The ? sheet, as a list: every key of the surface in front by group, the
/// ones that are off dim with why, and the `:` commands. A key pressed here
/// closes it and runs; / searches the window's other surfaces too; ? shows
/// every row of the groups that fold.
struct KeySheet: View {
    let desk: KeyDesk
    let sheet: KeyDesk.Sheet

    var body: some View {
        let sections = desk.sheetSections
        let rows = sections.flatMap(\.rows)
        let current = rows.indices.contains(sheet.cursor) ? rows[sheet.cursor].id : nil
        let commands = desk.source.commands == nil ? [] : Self.commands(matching: sheet.query)
        VStack(alignment: .leading, spacing: 0) {
            PopoverHead(title: "Keys", detail: desk.scopeName)
            Divider()
            search.padding(.horizontal, 10).padding(.vertical, 8)
            // As tall as what it lists, up to 520: a search shrinks to what it found.
            UpToHeight(limit: 520) {
                ViewThatFits(in: .vertical) {
                    list(sections, rows.isEmpty, current, commands)
                    VStack(spacing: 0) {
                        ScrollViewReader { scroller in
                            ScrollView { list(sections, rows.isEmpty, current, commands) }
                                // A mouse's always-shown scroller would lie over the rows' ends.
                                .scrollIndicators(.never)
                                .onChange(of: current, initial: true) { _, id in if let id { scroller.scrollTo(id) } }
                        }
                        // Cut here, with no scroller: there is more.
                        Divider()
                        HStack(spacing: 12) { KeyHint(key: "⌃d", verb: "more below"); KeyHint(key: "⌃u", verb: "back up"); Spacer(minLength: 0) }.popoverFoot()
                    }
                }
            }
            Divider()
            HStack(spacing: 12) {
                KeyHint(key: "↑↓", verb: "move")
                KeyHint(key: "↩", verb: "run")
                KeyHint(key: "?", verb: sheet.long ? "fold" : "every key")
                KeyHint(key: "esc", verb: "close")
            }
            .popoverFoot()
        }
        .frame(maxWidth: 520)
        .keyCard()
    }

    private func list(_ sections: [KeyDesk.SheetSection], _ empty: Bool, _ current: KeyDesk.SheetRow.ID?,
                      _ commands: [PaletteCommands.Entry]) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            ForEach(sections, id: \.heading) { section in
                Text(section.heading).keyHeading()
                if let strip = section.strip { folded(strip) }
                ForEach(section.rows) { row in
                    KeyRowLine(row: row.row, elsewhere: row.elsewhere, lifted: row.id == current) { desk.run(row) }.id(row.id)
                }
            }
            if !commands.isEmpty {
                Text("Commands").keyHeading()
                ForEach(commands, id: \.name, content: command)
            }
            if empty, commands.isEmpty {
                Text("No key matches").font(.system(size: 12)).foregroundStyle(.secondary).padding(10)
            }
        }
        .padding(.horizontal, 6).padding(.bottom, 6)
    }

    /// The field while searching, else its place, with the key that opens it.
    @ViewBuilder private var search: some View {
        if sheet.searching {
            KeyField(symbol: "magnifyingglass", prompt: "Search keys", text: Binding(get: { desk.sheet?.query ?? "" }, set: { desk.search($0) }),
                     onKey: { desk.sheetTake($0); return true })
        } else {
            Button { desk.sheetTake(KeyInput(KeyStroke("/"))) } label: {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass")
                    Text("Search keys")
                    Spacer(minLength: 0)
                    ListKeycap("/")
                }
                .foregroundStyle(.secondary)
                .popoverField().contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
    }

    /// A folded group: each key with its word, in the legend's pairs.
    private func folded(_ rows: [KeyRow]) -> some View {
        WrapLayout(spacing: 8) { ForEach(rows) { KeyLegendItem(keys: $0.keycap, verb: $0.legend) } }
            .font(.system(size: 11)).foregroundStyle(.secondary)
            .padding(.horizontal, 10).padding(.vertical, 6)
    }

    private func command(_ entry: PaletteCommands.Entry) -> some View {
        KeyUsage(usage: entry.usage, label: entry.title, size: 11.5).padding(.horizontal, 10).padding(.vertical, 4)
    }

    nonisolated static func commands(matching query: String) -> [PaletteCommands.Entry] {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        return needle.isEmpty ? PaletteCommands.all : PaletteCommands.all.filter { $0.usage.lowercased().contains(needle) || $0.label.lowercased().contains(needle) }
    }
}
