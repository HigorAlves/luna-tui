import SwiftUI
import LunaDesign

/// The `:` palette, a list with a search. Not `CommandPalette`, which is a
/// session's slash menu: this one is the app's, its lines `PaletteCommands`'.
/// ⇥ and the arrows walk what the text could become, ↩ runs it, and a line
/// that can't run says why.
struct KeyPalette: View {
    let desk: KeyDesk
    let state: PaletteState

    var body: some View {
        let rows = state.rows
        VStack(alignment: .leading, spacing: 0) {
            KeyField(symbol: "chevron.right", prompt: "Command", text: Binding(get: { desk.palette?.text ?? "" }, set: { desk.type($0) }),
                     keys: FieldKeys.palette, onKey: { input in
                         // ⌫ is the field's while it has a letter to take.
                         guard input.stroke != KeyStroke(.delete) || state.text.isEmpty else { return false }
                         desk.paletteTake(input)
                         return true
                     })
                .padding(.horizontal, 10).padding(.vertical, 8)
            if state.problem != nil {
                GitSheetFailure(text: state.problem).padding(.horizontal, 14).padding(.bottom, 8)
            }
            if !rows.isEmpty {
                Divider()
                UpToHeight(limit: CommandPalette.listHeight(rows: CommandPalette.visibleRows)) {
                    ViewThatFits(in: .vertical) {
                        list(rows)
                        ScrollViewReader { scroller in
                            ScrollView { list(rows) }
                            // A mouse's always-shown scroller would lie over the rows' ends.
                            .scrollIndicators(.never)
                                .onChange(of: state.pick) { _, pick in if let pick { scroller.scrollTo(pick) } }
                        }
                    }
                }
            }
            Divider()
            HStack(spacing: 12) {
                KeyHint(key: "⇥", verb: "next")
                KeyHint(key: "↩", verb: "run")
                KeyHint(key: "esc", verb: "close")
            }
            .popoverFoot()
        }
        .frame(maxWidth: 520)
        .keyCard()
    }

    private func list(_ rows: [PaletteState.Row]) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { i, row in line(row, on: i == state.pick).id(i) }
        }
        .padding(6)
    }

    private func line(_ row: PaletteState.Row, on: Bool) -> some View {
        Button { desk.run(line: row.id) } label: {
            KeyUsage(usage: row.usage, label: row.label)
                .padding(.horizontal, 10).frame(minHeight: CommandPalette.rowHeight)
            .background(PopoverList<EmptyView>.rowFill(on: on, highlighted: false), in: .rect(cornerRadius: 8, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
