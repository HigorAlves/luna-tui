import Testing
import Foundation
import AppKit
import Carbon.HIToolbox
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

#if !APPSTORE
/// Carbon hotkeys are registered against the real system, so these tests bind
/// and unbind for real. They use deliberately obscure combinations so a
/// half-finished run cannot leave something bound over a key anyone uses.
@MainActor
@Suite(.serialized, .tags(.process))
struct GlobalHotkeyCenterTests {

    /// ⌃⌥⇧ plus a function-row key — nothing claims these.
    private func odd(_ keyCode: UInt16) -> KeyboardShortcut {
        KeyboardShortcut(keyCode: keyCode, modifiers: [.control, .option, .shift])
    }

    private func center() -> GlobalHotkeyCenter {
        let c = GlobalHotkeyCenter()
        c.unregisterAll()
        return c
    }

    // MARK: - Modifier mapping

    @Test func appKitModifiersMapOntoCarbonMasks() {
        #expect(GlobalHotkeyCenter.carbonModifiers([.command]) == UInt32(cmdKey))
        #expect(GlobalHotkeyCenter.carbonModifiers([.option])  == UInt32(optionKey))
        #expect(GlobalHotkeyCenter.carbonModifiers([.control]) == UInt32(controlKey))
        #expect(GlobalHotkeyCenter.carbonModifiers([.shift])   == UInt32(shiftKey))
        #expect(GlobalHotkeyCenter.carbonModifiers([]) == 0)
    }

    @Test func theControlOptionPrefixMapsToBothMasks() {
        // The default prefix for every command, so getting this wrong would
        // silently bind everything to the wrong keys.
        let both = GlobalHotkeyCenter.carbonModifiers([.control, .option])
        #expect(both == UInt32(controlKey) | UInt32(optionKey))
    }

    // MARK: - Registration

    @Test func aShortcutBindsAndReportsItself() {
        let c = center()
        defer { c.unregisterAll() }
        let s = odd(122)   // F1
        #expect(c.register(s, for: .command(.left)).isSuccess)
        #expect(c.shortcut(for: .command(.left)) == s)
        #expect(c.boundCount == 1)
    }

    @Test func reRegisteringACommandReplacesItsBindingRatherThanStacking() {
        let c = center()
        defer { c.unregisterAll() }
        #expect(c.register(odd(122), for: .command(.left)).isSuccess)
        #expect(c.register(odd(120), for: .command(.left)).isSuccess)   // F2
        #expect(c.boundCount == 1, "the old binding must be gone, or the handler fires twice")
        #expect(c.shortcut(for: .command(.left)) == odd(120))
    }

    @Test func aCombinationTakenByAnotherCommandIsRefusedAndNamesTheOwner() {
        let c = center()
        defer { c.unregisterAll() }
        let s = odd(122)
        #expect(c.register(s, for: .command(.left)).isSuccess)
        let result = c.register(s, for: .command(.right))
        guard case .failure(.alreadyBound(let owner)) = result else {
            Issue.record("expected a conflict, got \(result)"); return
        }
        #expect(owner == .command(.left))
        #expect(c.shortcut(for: .command(.right)) == nil, "a refused binding must not be half-applied")
    }

    @Test func rebindingACommandToItsOwnShortcutIsNotAConflict() {
        let c = center()
        defer { c.unregisterAll() }
        let s = odd(122)
        #expect(c.register(s, for: .command(.left)).isSuccess)
        #expect(c.register(s, for: .command(.left)).isSuccess, "a command cannot conflict with itself")
    }

    // MARK: - Layouts beside commands

    /// A custom layout has its own shortcut, bound in the same center as the
    /// commands so one press cannot fire both.
    @Test func aLayoutBindsBesideACommand() {
        let c = center()
        defer { c.unregisterAll() }
        let layout = UUID()
        #expect(c.register(odd(122), for: .command(.left)).isSuccess)
        #expect(c.register(odd(120), for: .layout(layout)).isSuccess)
        #expect(c.boundCount == 2)
        #expect(c.shortcut(for: .layout(layout)) == odd(120))
        #expect(c.shortcut(for: .command(.left)) == odd(122))
    }

    @Test func aLayoutCannotTakeACommandsKeyAndTheRefusalNamesTheCommand() {
        let c = center()
        defer { c.unregisterAll() }
        let layout = UUID()
        #expect(c.register(odd(122), for: .command(.left)).isSuccess)
        let result = c.register(odd(122), for: .layout(layout))
        guard case .failure(.alreadyBound(let owner)) = result else {
            Issue.record("expected a conflict, got \(result)"); return
        }
        #expect(owner == .command(.left))
        #expect(c.shortcut(for: .layout(layout)) == nil)
    }

    @Test func aCommandCannotTakeALayoutsKeyAndTheRefusalNamesTheLayout() {
        let c = center()
        defer { c.unregisterAll() }
        let layout = UUID()
        #expect(c.register(odd(122), for: .layout(layout)).isSuccess)
        let result = c.register(odd(122), for: .command(.right))
        guard case .failure(.alreadyBound(let owner)) = result else {
            Issue.record("expected a conflict, got \(result)"); return
        }
        #expect(owner == .layout(layout))
    }

    @Test func applyBindsCommandsAndLayoutsTogether() {
        let c = center()
        defer { c.unregisterAll() }
        let a = UUID(), b = UUID()
        let failures = c.apply(
            commands: [.init(id: .left, label: "L", target: .init(col: 0, row: 0, cols: 12, rows: 12),
                             shortcut: odd(122), group: .halves)],
            layouts: [(id: a, shortcut: odd(120)), (id: b, shortcut: odd(122))])
        #expect(c.boundCount == 2)
        #expect(c.shortcut(for: .layout(a)) == odd(120))
        #expect(failures.count == 1)
        #expect(failures.first?.0 == .layout(b), "commands bind first, so the layout is the one refused")
    }

    // MARK: - While a recorder listens

    private func left(_ shortcut: KeyboardShortcut) -> SnapCommand {
        .init(id: .left, label: "L", target: .init(col: 0, row: 0, cols: 12, rows: 12), shortcut: shortcut, group: .halves)
    }

    /// A shortcut recorder in Settings: every snapping key lets go so the
    /// combination pressed reaches the recorder, and what was asked for in
    /// the meantime is what is bound once it stops.
    @Test func suspendingUnbindsEverythingAndResumingBindsWhatWasLastAsked() {
        let c = center()
        defer { c.isSuspended = false; c.unregisterAll() }
        _ = c.apply(commands: [left(odd(122))])
        #expect(c.boundCount == 1)

        c.isSuspended = true
        #expect(c.boundCount == 0, "the recorder hears ⌃⌥⇧F1, not Left Half")
        #expect(c.shortcut(for: .command(.left)) == nil)
        // The combination is free while suspended, the real proof: another
        // center can take it from Carbon.
        let other = center()
        #expect(other.register(odd(122), for: .command(.right)).isSuccess)
        other.unregisterAll()

        let failures = c.apply(commands: [left(odd(120))])
        #expect(failures.isEmpty)
        #expect(c.boundCount == 0, "a shortcut recorded is not bound until the recorder stops")

        c.isSuspended = false
        #expect(c.boundCount == 1)
        #expect(c.shortcut(for: .command(.left)) == odd(120))
    }

    /// What Carbon refused, as the service keeps it for the rows.
    @Test func whatCouldNotBeBoundIsKeptAsARefusal() {
        let refusals = SnapService.refusals([(.command(.left), .rejected(-9878)),
                                             (.layout(UUID(uuidString: "00000000-0000-0000-0000-000000000001")!),
                                              .alreadyBound(to: .command(.right)))])
        #expect(refusals[.command(.left)] == .system)
        #expect(refusals[.layout(UUID(uuidString: "00000000-0000-0000-0000-000000000001")!)] == .snapping)
        #expect(refusals.count == 2)
    }

    // MARK: - Unregistration

    @Test func unregisteringLeavesNothingBehind() {
        let c = center()
        let s = odd(122)
        #expect(c.register(s, for: .command(.left)).isSuccess)
        c.unregister(.command(.left))
        #expect(c.boundCount == 0)
        #expect(c.shortcut(for: .command(.left)) == nil)
        // The combination is free again, which is the real proof.
        #expect(c.register(s, for: .command(.right)).isSuccess)
        c.unregisterAll()
    }

    @Test func unregisteringSomethingUnboundIsHarmless() {
        let c = center()
        c.unregister(.command(.maximize))
        #expect(c.boundCount == 0)
    }

    // MARK: - Applying a whole catalogue

    @Test func applyBindsEveryCommandThatHasAShortcut() {
        let c = center()
        defer { c.unregisterAll() }
        let commands: [SnapCommand] = [
            .init(id: .left,  label: "L", target: .init(col: 0, row: 0, cols: 12, rows: 12),
                  shortcut: odd(122), group: .halves),
            .init(id: .right, label: "R", target: .init(col: 12, row: 0, cols: 12, rows: 12),
                  shortcut: odd(120), group: .halves),
            .init(id: .top,   label: "T", target: .init(col: 0, row: 0, cols: 24, rows: 6),
                  shortcut: nil, group: .halves),
        ]
        let failures = c.apply(commands: commands)
        #expect(failures.isEmpty)
        #expect(c.boundCount == 2, "the unbound command must not take a slot")
    }

    @Test func applyReplacesEverythingSoRemovedShortcutsStopFiring() {
        let c = center()
        defer { c.unregisterAll() }
        _ = c.apply(commands: [.init(id: .left, label: "L", target: .init(col: 0, row: 0, cols: 12, rows: 12),
                           shortcut: odd(122), group: .halves)])
        #expect(c.boundCount == 1)
        _ = c.apply(commands: [])
        #expect(c.boundCount == 0, "clearing a shortcut must actually unbind it")
    }

    @Test func applyReportsTheCommandsItCouldNotBind() {
        let c = center()
        defer { c.unregisterAll() }
        let same = odd(122)
        let failures = c.apply(commands: [
            .init(id: .left,  label: "L", target: .init(col: 0, row: 0, cols: 12, rows: 12),
                  shortcut: same, group: .halves),
            .init(id: .right, label: "R", target: .init(col: 12, row: 0, cols: 12, rows: 12),
                  shortcut: same, group: .halves),
        ])
        #expect(failures.count == 1)
        #expect(failures.first?.0 == .command(.right))
    }

    // MARK: - The defaults

    /// Uses the shared center, not a fresh one, deliberately. The test host app
    /// binds the defaults at launch through SnapService, so a second center
    /// asking for the same combinations gets eventHotKeyExistsErr (-9878) from
    /// its own process. `apply` unregisters before it rebinds, so going through
    /// the real object asks the question that was meant: does macOS allow these?
    @Test func everyDefaultShortcutCanActuallyBeRegistered() {
        // Catches a default that macOS has reserved — it would otherwise look
        // bound in Settings and quietly never fire.
        let c = GlobalHotkeyCenter.shared
        defer { _ = c.apply(commands: SnapCommand.defaults) }   // leave the app as we found it
        let failures = c.apply(commands: SnapCommand.defaults)
        let rejected = failures.filter { if case .rejected = $0.1 { return true } else { return false } }
        #expect(rejected.isEmpty,
                "macOS refused: \(rejected.map { "\($0.0)" }.joined(separator: ", "))")
    }
}

private extension Result {
    var isSuccess: Bool { if case .success = self { true } else { false } }
}
#endif
