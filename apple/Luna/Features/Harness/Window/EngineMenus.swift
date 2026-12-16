import SwiftUI

/// The engine menu wherever a ticket's or project's engine is picked
/// (`HarnessApple.dc.html` panel 1, drawn by `HarnessEngineMenu`): every
/// ready choice, subscription and API side by side, "Add a key…" opening the
/// Add key sheet, a · API row's spend, Apple's "Lighter model". A ticket's
/// pick is `BoardTask.engine`, a project's `BoardProject.engine`; "Default"
/// clears it, and the chip then shows what it inherits.
enum EngineMenus {
    /// The composer's rows: a session runs on a CLI, so Apple Intelligence
    /// (a ticket's runner, PR 3's) is shown and greyed with why.
    nonisolated static func composerItems(_ items: [HarnessMenuItem]) -> [HarnessMenuItem] {
        items.map { item in
            guard item.choice == .apple else { return item }
            return HarnessMenuItem(choice: .apple, detail: "Tickets only", action: .unavailable, startsEngine: item.startsEngine)
        }
    }
}

/// What a run ran on: the engine's mark and the choice's name, "Claude Code · API".
struct RunEngineLabel: View {
    let choice: HarnessChoice
    var size: CGFloat = 11

    var body: some View {
        HStack(spacing: 4) {
            HarnessMark(engine: choice.engine, size: size)
            Text(choice.name)
            if choice.isLighter { HarnessLighterGlyph() }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Ran on \(choice.name)")
    }
}
