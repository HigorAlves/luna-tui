import Testing
@testable import Luna
import LunaCore
import LunaDesign

/// "Open terminal" for a session Luna runs has no terminal to raise: it is
/// the Agents window.
struct TerminalOpenerTests {
    @Test func aSessionLunaRunsOpensTheAgentsWindow() {
        let luna = "dev.higoralves.Luna"
        #expect(TerminalOpener.destination(own: luna, lunaBundleId: luna, running: ["com.mitchellh.ghostty"]) == .agentsWindow)
        #expect(TerminalOpener.destination(own: "com.mitchellh.ghostty", lunaBundleId: luna, running: ["com.mitchellh.ghostty"]) == .app("com.mitchellh.ghostty"))
        #expect(TerminalOpener.destination(own: "com.mitchellh.ghostty", lunaBundleId: luna, running: ["com.apple.Terminal"]) == .app("com.apple.Terminal"),
                "its own terminal gone: the first known one that runs")
        #expect(TerminalOpener.destination(own: nil, lunaBundleId: luna, running: []) == .none)
    }
}

/// Open terminal, beside the editor: with an editor chosen in Settings and
/// running, the terminal is opened as it always was and then handed to the
/// tiler; with the setting off or the editor not running, it is opened as
/// it always was and nothing else happens.
@MainActor
@Suite(.serialized)
struct TerminalOpenerTilingTests {

    private let luna = "dev.higoralves.Luna", ghostty = "com.mitchellh.ghostty"
    private let cursor = "com.todesktop.230313mzl4w4u92", vscode = "com.microsoft.VSCode"

    final class FakeTiler: SessionTiler {
        var asked: [String] = []
        func tile(editor: String, beside destination: TerminalOpener.Destination) {
            asked.append("\(editor) beside \(destination)")
        }
    }

    /// What opening did, in order, and what the tiler was asked.
    private func open(own: String?, running: [String], editor: String?) -> (did: [String], tiled: [String]) {
        let did = Box<[String]>([])
        let tiler = FakeTiler()
        let world = TerminalOpener.World(running: { running }, lunaBundleId: luna,
                                         raise: { did.value.append("raise \($0)") },
                                         openAgents: { did.value.append("Agents window") },
                                         openTerminal: { did.value.append("Terminal.app") },
                                         editor: { editor }, tiler: tiler)
        TerminalOpener.open(own: own, in: world)
        return (did.value, tiler.asked)
    }

    @Test func withTheSettingOffOpenTerminalIsWhatItWas() {
        #expect(open(own: ghostty, running: [ghostty, cursor], editor: nil) == (["raise \(ghostty)"], []))
        #expect(open(own: luna, running: [cursor], editor: nil) == (["Agents window"], []))
        #expect(open(own: nil, running: [cursor], editor: nil) == (["Terminal.app"], []))
    }

    @Test func withTheEditorNotRunningNothingIsTiled() {
        #expect(open(own: ghostty, running: [ghostty], editor: cursor) == (["raise \(ghostty)"], []))
        #expect(open(own: luna, running: [ghostty], editor: cursor) == (["Agents window"], []))
    }

    @Test func withTheEditorRunningTheTerminalIsRaisedThenTiledBesideIt() {
        #expect(open(own: ghostty, running: [ghostty, cursor], editor: cursor)
                == (["raise \(ghostty)"], ["\(cursor) beside app(\"\(ghostty)\")"]))
    }

    @Test func aSessionLunaRunsPutsTheAgentsWindowBesideTheEditor() {
        #expect(open(own: luna, running: [cursor], editor: cursor) == (["Agents window"], ["\(cursor) beside agentsWindow"]))
    }

    /// No terminal running: Terminal.app is opened, and there is no window
    /// of it yet to put anywhere.
    @Test func withNoTerminalRunningNothingIsTiled() {
        #expect(open(own: nil, running: [cursor], editor: cursor) == (["Terminal.app"], []))
    }

    /// A session in VS Code's own terminal is beside its code already.
    @Test func aTerminalThatIsTheEditorIsLeftWhereItIs() {
        #expect(open(own: vscode, running: [vscode], editor: vscode) == (["raise \(vscode)"], []))
    }
}
