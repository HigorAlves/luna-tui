import Testing
import LunaDesign
import SwiftUI
import AppKit
@testable import Luna
import LunaCore
@testable import BuddyEngine

/// Renders the recipe sheet in the states `HarnessRecipe.dc.html` draws, and
/// a card and the inspector with Start's line, light and dark. Opt-in:
/// `TEST_RUNNER_LUNA_SNAPSHOT_DIR=/some/dir xcodebuild … test -only-testing:LunaTests/HarnessRecipeSnapshot`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"] != nil), .tags(.snapshot))
struct HarnessRecipeSnapshot {
    private let choices = HarnessChoices(settings: HarnessSettings(),
                                         facts: HarnessFacts(signIn: [.claude: .signedIn(plan: "Claude Max"), .codex: .signedIn(plan: "ChatGPT")],
                                                             keys: [.codex], apple: .available, runsCLIs: true))
    private let installed = ["orc": "0.31.0", "superpowers": "5.2.0", "luna": "0.5.0"]

    private var orcPlugin: HarnessRecipe {
        var r = HarnessRecipe(id: "plugin.orc", name: "orc flow", agent: .claudeCode, needsPlugin: "orc",
                              start: "/orc:flow {{task.title}}\n\n{{task.description}}\n\nAcceptance criteria:\n{{task.criteria}}", source: .plugin("orc"))
        r.phases = ["Plan", "RFC", "Start", "Implement", "QA", "Evidence", "Ship", "Address", "Cleanup"]
        return r
    }

    private var mine: HarnessRecipe {
        var r = HarnessRecipe(id: "user.mine", name: "orc flow, my way", agent: .claudeCode, needsPlugin: "orc",
                              start: "/orc:flow {{task.title}}\n\n{{task.description}}\n\nAcceptance criteria:\n{{task.criteria}}\nProject: {{project.name}}")
        r.phases = ["Plan", "Start", "Implement", "QA", "Ship"]
        return r
    }

    private func board() -> Board {
        let store = BoardStore.shared
        store.update { $0 = Board() }
        let p = store.addProject(named: "luna-notch", folder: URL(fileURLWithPath: "/Users/me/Developer/luna-notch"))
        let t = store.addTask(title: "Board: fixed stages", column: BoardStage.plan.rawValue, project: p.id)
        store.edit(t.id) {
            $0.brief = "Columns become the eight stages; a saved board moves onto them once."
            $0.acceptance = [BoardCheck(text: "Intake stays first"), BoardCheck(text: "Done only hides")]
        }
        return store.board
    }

    private func write(_ view: some View, _ name: String, dark: Bool, width: CGFloat? = nil) throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"]!)
        let root = view.padding(22).background(dark ? Color(hex: "#1C1B22") : Color(hex: "#ECEAF2"))
            .environment(\.colorScheme, dark ? .dark : .light).tint(SettingsTheme.accent)
        let host = NSHostingView(rootView: root.lunaEnvironment())
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let size = host.fittingSize
        host.frame = CGRect(origin: .zero, size: CGSize(width: width ?? size.width, height: size.height))
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = host.appearance
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let png = try #require(rep.representation(using: .png, properties: [:]))
        try png.write(to: dir.appendingPathComponent("recipe-\(name)-\(dark ? "dark" : "light").png"))
    }

    private func sheet(_ r: HarnessRecipe, isNew: Bool = true, engine: HarnessChoice? = nil, plugins: [String: String]? = nil, board b: Board) -> some View {
        HarnessRecipeSheet(recipe: r, isNew: isNew, engine: engine, board: b, choices: choices, plugins: plugins ?? installed,
                           pluginRecipes: [orcPlugin], fullHeight: true, onSave: { _, _ in }, onClose: {})
            .clipShape(.rect(cornerRadius: 14, style: .continuous))
            .shadow(color: .black.opacity(0.18), radius: 18, y: 12)
    }

    @Test func renderTheSheetsStates() throws {
        let b = board()
        for dark in [false, true] {
            NSAppearance.current = NSAppearance(named: dark ? .darkAqua : .aqua)
            try write(sheet(mine, board: b), "new", dark: dark)
            try write(sheet(mine, plugins: ["superpowers": "5.2.0", "luna": "0.5.0"], board: b), "not-installed", dark: dark)
            try write(sheet(mine, engine: .codex, board: b), "codex", dark: dark)
            var typo = mine; typo.start = "/orc:flow {{task.titel}}"
            try write(sheet(typo, board: b), "unknown-placeholder", dark: dark)
            try write(sheet(orcPlugin, isNew: false, board: b), "plugin-read-only", dark: dark)
            let list = PopoverList(title: "Claude Code plugins on this Mac",
                                   rows: RecipeEditing.pluginRows(installed: installed, recipes: [orcPlugin], chosen: "orc"),
                                   chosen: "orc", width: 300, footer: AnyView(Text("Read from Claude Code's installed plugins"))) { _ in }
                .background(WindowChrome.raised, in: .rect(cornerRadius: 12))
            try write(list, "plugins-open", dark: dark)
        }
    }

    @Test func renderStartsLineOnACardAndTheInspector() throws {
        let store = BoardStore.shared
        store.update { $0 = Board() }
        let p = store.addProject(named: "pandacode", folder: URL(fileURLWithPath: "/Users/me/Developer/pandacode"))
        var flow = mine; flow.name = "orc flow"
        store.update { $0.harnesses = [flow] }
        store.editProject(p.id) { $0.harnessId = flow.id }
        let triage = store.addTask(title: "Board: fixed stages", column: BoardStage.triage.rawValue, project: p.id)
        let approved = store.addTask(title: "Capture view in the notch", column: BoardStage.plan.rawValue, project: p.id)
        let build = store.addTask(title: "Hook state hardening", column: BoardStage.build.rawValue, project: p.id)
        store.edit(build.id) { $0.engine = .codexAPI }
        let b = store.board
        let runs = RunController.shared
        for dark in [false, true] {
            NSAppearance.current = NSAppearance(named: dark ? .darkAqua : .aqua)
            let cards = VStack(spacing: 7) {
                ForEach([triage.id, approved.id], id: \.self) { id in
                    let t = store.task(id)!
                    BoardCardView(task: t, context: .init(t, in: b), view: b.view, session: nil, runState: nil, focused: false, canStart: true,
                                  onToggleDone: {}, onStart: {}, onOpenSession: {}, onOpenPullRequest: {})
                }
            }
            .frame(width: 200)
            .padding(10).background(SettingsTheme.tile, in: RoundedRectangle(cornerRadius: 10))
            try write(cards, "start-card", dark: dark)
        }
    }
}
