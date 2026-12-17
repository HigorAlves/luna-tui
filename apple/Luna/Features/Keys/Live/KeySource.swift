import Foundation

/// What a view gives its keys: the surfaces in front (the first beats the
/// ones after), what their actions do, and the `:` commands.
///
///     KeySource([
///         .surface(BoardSurface.self, facts: { facts }, run: { action, stroke in … }, prompt: { action in … }),
///         .surface(ViewKeys.self, facts: { views }, run: { action, _ in … }),
///     ], commands: .init(run: { command in … }, ask: { command in … }))
///
/// `run` hears only the keys of no risk. One with a risk asks `prompt` for
/// what to show, and the prompt's own answer acts. The commands are the same:
/// `run` for those of no risk, `ask` for the rest (`PaletteCommand.risk`).
@MainActor
struct KeySource {
    /// One surface with its types erased; `part` is its place in the list.
    struct Part {
        let rows: (_ part: Int) -> [KeyRow]
        let run: (KeyRow.ID, KeyStroke) -> Void
        let prompt: (KeyRow.ID) -> KeyPrompt?

        static func surface<S: KeySurface>(_ surface: S.Type, facts: @escaping () -> S.Facts, run: @escaping (S.Action, KeyStroke) -> Void,
                                           prompt: @escaping (S.Action) -> KeyPrompt? = { _ in nil }) -> Part {
            Part(rows: { S.rows(facts(), part: $0) },
                 run: { id, stroke in S.action(of: id, part: id.part).map { run($0, stroke) } },
                 prompt: { S.action(of: $0, part: $0.part).flatMap(prompt) })
        }
    }

    struct Commands {
        /// A command of no risk; what it can't do is said in the palette.
        let run: (PaletteCommand) -> PaletteProblem?
        /// The prompt a command with a risk asks first.
        let ask: (PaletteCommand) -> Result<KeyPrompt, PaletteProblem>
    }

    let parts: [Part]
    /// Nil: no palette here.
    let commands: Commands?

    init(_ parts: [Part] = [], commands: Commands? = nil) {
        self.parts = parts; self.commands = commands
    }

    /// The keys as they stand now, with the registry's own (? : x) last, and
    /// in Luna's window (`windowModes`) its modes' ⌘1–⌘6 after them.
    /// The keys of a surface outside Luna's window, or before its window is known.
    var table: KeyTable { table(windowModes: false) }

    func table(windowModes: Bool) -> KeyTable {
        let rows = parts.enumerated().map { i, part in part.rows(i) }
        let shell = KeyShell.Facts(hasPalette: commands != nil, hasMenu: !KeyTable(rows).menu.isEmpty)
        let modes = windowModes ? [WindowModeKeys.rows(.init(), part: parts.count + 1)] : []
        return KeyTable(rows + [KeyShell.rows(shell, part: parts.count)] + modes)
    }

    func run(_ id: KeyRow.ID, _ stroke: KeyStroke) {
        if parts.indices.contains(id.part) { parts[id.part].run(id, stroke) }
    }

    func prompt(_ id: KeyRow.ID) -> KeyPrompt? {
        parts.indices.contains(id.part) ? parts[id.part].prompt(id) : nil
    }
}
