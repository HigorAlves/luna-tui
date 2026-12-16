import Testing
import Foundation
import CoreGraphics
@testable import Luna
import LunaCore
import LunaDesign

/// Open terminal can put the session's terminal beside the editor: the editor
/// on the left two thirds, the terminal on the right third, on the editor's
/// display. Off unless the user picks an editor.
@Suite
struct SessionTilingTests {

    // MARK: - Known editors

    @Test func theKnownEditorsAreListedByBundle() {
        #expect(SessionTiling.knownEditors.map(\.bundleId) == [
            "com.apple.dt.Xcode", "com.todesktop.230313mzl4w4u92", "com.microsoft.VSCode", "dev.zed.Zed",
            "com.jetbrains.intellij", "com.jetbrains.WebStorm", "com.panic.Nova",
        ])
        #expect(SessionTiling.knownEditors.map(\.name) == [
            "Xcode", "Cursor", "VS Code", "Zed", "IntelliJ IDEA", "WebStorm", "Nova",
        ])
    }

    // MARK: - The plan

    private let builtIn = DeskScreen(frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
                                     usable: CGRect(x: 0, y: 25, width: 1512, height: 944))
    private let studio = DeskScreen(frame: CGRect(x: 1512, y: -458, width: 2560, height: 1440),
                                    usable: CGRect(x: 1512, y: -433, width: 2560, height: 1400))

    @Test func theEditorTakesTwoThirdsAndTheTerminalTheLastThird() throws {
        let plan = try #require(SessionTiling.plan(editorWindow: CGRect(x: 100, y: 100, width: 900, height: 700),
                                                   screens: [builtIn, studio]))
        #expect(plan.editor == CGRect(x: 0, y: 25, width: 1008, height: 944))
        #expect(plan.terminal == CGRect(x: 1008, y: 25, width: 504, height: 944))
    }

    @Test func theyTileOnTheDisplayTheEditorIsOn() throws {
        let plan = try #require(SessionTiling.plan(editorWindow: CGRect(x: 2000, y: 0, width: 900, height: 700),
                                                   screens: [builtIn, studio]))
        // 2560 wide: two thirds is 1707 (1706.67 rounded), the rest 853.
        #expect(plan.editor == CGRect(x: 1512, y: -433, width: 1707, height: 1400))
        #expect(plan.terminal == CGRect(x: 3219, y: -433, width: 853, height: 1400))
    }

    @Test func anEditorOnNoDisplayHasNoPlan() {
        #expect(SessionTiling.plan(editorWindow: CGRect(x: 9000, y: 0, width: 900, height: 700), screens: [builtIn]) == nil)
    }

    // MARK: - Whether to tile

    private let xcode = "com.apple.dt.Xcode"

    @Test func offByDefault() {
        #expect(!SessionTiling.shouldTile(setting: nil, editorRunning: true, destination: .app("com.apple.Terminal")))
    }

    @Test func notWhenTheEditorIsNotRunning() {
        #expect(!SessionTiling.shouldTile(setting: xcode, editorRunning: false, destination: .app("com.apple.Terminal")))
    }

    @Test func notWhenThereIsNoTerminal() {
        #expect(!SessionTiling.shouldTile(setting: xcode, editorRunning: true, destination: .none))
    }

    @Test func aTerminalBesideARunningEditorTiles() {
        #expect(SessionTiling.shouldTile(setting: xcode, editorRunning: true, destination: .app("com.apple.Terminal")))
    }

    /// A session Luna runs has no terminal: its window is the Agents window,
    /// and that is what goes beside the editor.
    @Test func lunasOwnSessionsTileTheAgentsWindow() {
        #expect(SessionTiling.shouldTile(setting: xcode, editorRunning: true, destination: .agentsWindow))
    }

    /// VS Code is both an editor and one of the known terminals: a session in
    /// its own terminal is already beside the code.
    @Test func notWhenTheTerminalIsTheEditor() {
        let code = "com.microsoft.VSCode"
        #expect(!SessionTiling.shouldTile(setting: code, editorRunning: true, destination: .app(code)))
    }
}

/// The tiler Open terminal hands a session to, on fakes: it waits for the
/// terminal to come forward (a second at most), reads the editor's and the
/// terminal's front windows — frames only — and moves both through the one
/// apply path; the Agents window, Luna's own, is framed directly.
@MainActor
@Suite(.serialized)
struct EditorTilerTests {

    private let builtIn = DeskScreen(frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
                                     usable: CGRect(x: 0, y: 25, width: 1512, height: 944))
    private let studio = DeskScreen(frame: CGRect(x: 1512, y: -458, width: 2560, height: 1440),
                                    usable: CGRect(x: 1512, y: -433, width: 2560, height: 1400))
    private let cursor = "com.todesktop.230313mzl4w4u92", ghostty = "com.mitchellh.ghostty"

    private let cursorWindow = DraggedWindow(id: 10, frame: CGRect(x: 100, y: 100, width: 900, height: 700), windowID: 100)
    private let ghosttyWindow = DraggedWindow(id: 20, frame: CGRect(x: 300, y: 200, width: 600, height: 400), windowID: 200)

    private struct Rig {
        let tiler: EditorTiler
        /// Everything it did, in order.
        let log: Box<[String]>
        let waits: Box<[Duration]>
        let moves: Box<[CGRect]>
        let agents: Box<[CGRect]>
    }

    private func rig(_ windows: [String: DraggedWindow]) -> Rig {
        let log = Box<[String]>([]), waits = Box<[Duration]>([])
        let moves = Box<[CGRect]>([]), agents = Box<[CGRect]>([])
        let tiler = EditorTiler(
            activation: { bundle, limit in
                log.value.append("wait for \(bundle)")
                waits.value.append(limit)
            },
            frontWindow: { bundle in
                log.value.append("front window of \(bundle)")
                return windows[bundle]
            },
            screens: { [builtIn, studio] },
            apply: { rect, window in
                log.value.append("move \(window.id)")
                moves.value.append(rect)
                return .applied(.init(rect: rect, frame: nil, screen: nil))
            },
            frameAgents: { rect in
                log.value.append("frame the Agents window")
                agents.value.append(rect)
            })
        return Rig(tiler: tiler, log: log, waits: waits, moves: moves, agents: agents)
    }

    @Test func theTerminalComesForwardThenSitsBesideTheEditor() async {
        let r = rig([cursor: cursorWindow, ghostty: ghosttyWindow])
        await r.tiler.place(editor: cursor, beside: .app(ghostty))
        #expect(r.log.value == ["wait for \(ghostty)", "front window of \(cursor)", "front window of \(ghostty)",
                                "move 10", "move 20"])
        #expect(r.waits.value == [.seconds(1)])
        #expect(r.moves.value == [CGRect(x: 0, y: 25, width: 1008, height: 944),
                                  CGRect(x: 1008, y: 25, width: 504, height: 944)])
        #expect(r.agents.value.isEmpty)
    }

    @Test func theyTileOnTheDisplayTheEditorIsOn() async {
        var onStudio = cursorWindow
        onStudio.frame = CGRect(x: 2000, y: 0, width: 900, height: 700)
        let r = rig([cursor: onStudio, ghostty: ghosttyWindow])
        await r.tiler.place(editor: cursor, beside: .app(ghostty))
        #expect(r.moves.value == [CGRect(x: 1512, y: -433, width: 1707, height: 1400),
                                  CGRect(x: 3219, y: -433, width: 853, height: 1400)])
    }

    @Test func theAgentsWindowIsFramedAtTheRightThird() async {
        let r = rig([cursor: cursorWindow])
        await r.tiler.place(editor: cursor, beside: .agentsWindow)
        #expect(r.waits.value.isEmpty, "Luna's own window is open already")
        #expect(r.moves.value == [CGRect(x: 0, y: 25, width: 1008, height: 944)])
        #expect(r.agents.value == [CGRect(x: 1008, y: 25, width: 504, height: 944)])
    }

    @Test func anEditorWithNoWindowLeavesEverythingWhereItIs() async {
        let r = rig([ghostty: ghosttyWindow])
        await r.tiler.place(editor: cursor, beside: .app(ghostty))
        await r.tiler.place(editor: cursor, beside: .agentsWindow)
        #expect(r.moves.value.isEmpty)
        #expect(r.agents.value.isEmpty)
    }

    /// Half a pair is not beside anything: the editor stays where it is.
    @Test func aTerminalWithNoWindowLeavesTheEditorWhereItIs() async {
        let r = rig([cursor: cursorWindow])
        await r.tiler.place(editor: cursor, beside: .app(ghostty))
        #expect(r.moves.value.isEmpty)
    }

    /// The Agents window cannot be narrower than its own minimum: on a
    /// display whose third is narrower, it keeps that width, flush right.
    @Test func aThirdTooNarrowForTheAgentsWindowKeepsItsMinimumFlushRight() {
        let third = CGRect(x: 1008, y: 25, width: 504, height: 944)
        #expect(EditorTiler.agentsFrame(third, minWidth: 400) == third)
        #expect(EditorTiler.agentsFrame(third, minWidth: 1100) == CGRect(x: 412, y: 25, width: 1100, height: 944))
    }
}
