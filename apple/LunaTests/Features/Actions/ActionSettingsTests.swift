import Testing
import AppKit
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Ask Luna's key: ⌃⌥A by default, held to ask, never one another shortcut
/// of Luna's has, and suspended with the rest while a recorder listens.
@MainActor
@Suite(.serialized)
struct ActionSettingsTests {
    let co: NSEvent.ModifierFlags = [.control, .option]

    @Test func defaults() throws {
        let s = ActionSettings()
        #expect(s.askOn)
        #expect(s.askShortcut == KeyboardShortcut(keyCode: 0, modifiers: co))
        let back = try JSONDecoder().decode(ActionSettings.self, from: Data(#"{"askOn":false}"#.utf8))
        #expect(!back.askOn && back.askShortcut == s.askShortcut)
        var changed = ActionSettings()
        changed.askShortcut = KeyboardShortcut(keyCode: 1, modifiers: [.control, .shift])
        #expect(try JSONDecoder().decode(ActionSettings.self, from: JSONEncoder().encode(changed)) == changed)
        #expect(try JSONDecoder().decode(ActionSettings.self, from: Data("{}".utf8)) == ActionSettings())
    }

    /// Open Chat ⌃⌥O and Talk to Chat ⌃⌥V, both on; saved JSON from before
    /// them reads with them at their defaults.
    @Test func theChatKeysDefaultOn() throws {
        let s = ActionSettings()
        #expect(s.chatOn && s.talkOn)
        #expect(s.chatShortcut == KeyboardShortcut(keyCode: 31, modifiers: co))
        #expect(s.talkShortcut == KeyboardShortcut(keyCode: 9, modifiers: co))
        let old = try JSONDecoder().decode(ActionSettings.self, from: Data(#"{"askOn":true,"askShortcut":{"keyCode":0,"modifiers":786432}}"#.utf8))
        #expect(old == ActionSettings())
        var changed = ActionSettings()
        changed.chatOn = false
        changed.talkShortcut = KeyboardShortcut(keyCode: 35, modifiers: co)
        #expect(try JSONDecoder().decode(ActionSettings.self, from: JSONEncoder().encode(changed)) == changed)
    }

    /// No default of Luna's lands on another's: snapping's, Writing's two,
    /// capture, the board's, the island's, Ask's, Open Chat's and Talk's.
    @Test func everyDefaultShortcutIsUnique() {
        let a = ActionSettings(), w = WritingSettings()
        let island = KeyboardShortcut(keyCode: 45, modifiers: [.command, .shift])
        var all: [KeyboardShortcut] = SnapCommand.defaults.compactMap(\.shortcut)
        all += [w.polishShortcut, w.speakShortcut, PlanHotkeys.capture, BoardHotkey.open, island,
                a.askShortcut, a.chatShortcut, a.talkShortcut]
        #expect(Set(all).count == all.count)
    }

    @Test func whoAlreadyHasAShortcut() {
        let undo = KeyboardShortcut(keyCode: 6, modifiers: co)
        #expect(ActionSettings.owner(of: undo, commands: SnapCommand.defaults, layouts: [], others: []) == "Undo")
        #expect(ActionSettings.owner(of: ActionSettings().askShortcut, commands: SnapCommand.defaults, layouts: [], others: []) == nil)
        let others = SnapService.otherShortcuts(island: nil, writing: WritingSettings(), actions: ActionSettings())
        #expect(ActionSettings.owner(of: KeyboardShortcut(keyCode: 13, modifiers: co), commands: [], layouts: [], others: others)
                == "Writing's Polish")
        var layout = SnapLayout(name: "Coding", zones: [])
        layout.shortcut = KeyboardShortcut(keyCode: 0, modifiers: co)
        #expect(ActionSettings.owner(of: ActionSettings().askShortcut, commands: [], layouts: [layout], others: []) == "Coding")
    }

    @Test func snappingNeverTakesAskLuna() {
        let others = SnapService.otherShortcuts(island: nil, writing: WritingSettings(), actions: ActionSettings())
        #expect(others.contains(NamedShortcut(name: "Ask Luna", shortcut: KeyboardShortcut(keyCode: 0, modifiers: co))))
        var off = ActionSettings(); off.askOn = false
        #expect(!SnapService.otherShortcuts(island: nil, writing: WritingSettings(), actions: off).contains { $0.name == "Ask Luna" })
        // No snapping default arrives on it.
        #expect(!SnapService.merged(stored: [], others: others.map(\.shortcut)).contains { $0.shortcut == ActionSettings().askShortcut })
        // The recorder says whose it is.
        #expect(ShortcutsTab.owner(of: ActionSettings().askShortcut, commands: SnapCommand.defaults, layouts: [],
                                   others: others, except: .command(.left)) == "Ask Luna")
    }

    /// Open Chat and Talk to Chat are Luna's too: no snapping key, Writing's
    /// or Ask's recorder takes them while they are on, and each recorder
    /// names whose they are.
    @Test func snappingNeverTakesTheChatKeys() {
        let others = SnapService.otherShortcuts(island: nil, writing: WritingSettings(), actions: ActionSettings())
        #expect(others.contains(NamedShortcut(name: "Open Chat", shortcut: KeyboardShortcut(keyCode: 31, modifiers: co))))
        #expect(others.contains(NamedShortcut(name: "Talk to Chat", shortcut: KeyboardShortcut(keyCode: 9, modifiers: co))))
        var off = ActionSettings(); off.chatOn = false; off.talkOn = false
        let none = SnapService.otherShortcuts(island: nil, writing: WritingSettings(), actions: off)
        #expect(!none.contains { $0.name == "Open Chat" || $0.name == "Talk to Chat" })
        #expect(none.contains { $0.name == "Ask Luna" })
        #expect(ShortcutsTab.owner(of: ActionSettings().talkShortcut, commands: SnapCommand.defaults, layouts: [],
                                   others: others, except: .command(.left)) == "Talk to Chat")
    }

    @Test(.tags(.ui)) func theHotkeyBindsAndUnbinds() {
        let keys = ActionHotkeys()
        defer { keys.stop() }
        var s = ActionSettings(); s.askShortcut = KeyboardShortcut(keyCode: 50, modifiers: [.control, .option, .shift, .command])
        keys.apply(s)
        #expect(keys.ask.status == .bound)
        s.askOn = false
        keys.apply(s)
        #expect(keys.ask.status == .off)
        // Open Chat and Talk to Chat, each its own key.
        s.chatShortcut = KeyboardShortcut(keyCode: 42, modifiers: [.control, .option, .shift, .command])
        s.talkShortcut = KeyboardShortcut(keyCode: 39, modifiers: [.control, .option, .shift, .command])
        keys.apply(s)
        #expect(keys.chat.status == .bound && keys.talk.status == .bound)
        s.chatOn = false; s.talkOn = false
        keys.apply(s)
        #expect(keys.chat.status == .off && keys.talk.status == .off)
    }

    @Test(.tags(.ui)) func aRecorderSuspendsIt() {
        let suspension = ShortcutSuspension.shared
        suspension.begin()
        #expect(ActionHotkeys.shared.isSuspended)
        #expect(ActionHotkeys.shared.chat.isSuspended && ActionHotkeys.shared.talk.isSuspended)
        suspension.end()
        #expect(!ActionHotkeys.shared.isSuspended)
    }

    /// The test host runs as Luna.app: a change is kept in memory, never written over the user's.
    @Test(.tags(.ui)) func theStateNeverWritesFromTheTestHost() {
        let state = IslandState.shared, saved = state.actions
        defer { state.actions = saved }
        let before = UserDefaults.standard.data(forKey: Preference.actions.rawValue)
        state.actions.askOn.toggle()
        #expect(UserDefaults.standard.data(forKey: Preference.actions.rawValue) == before)
    }
}
