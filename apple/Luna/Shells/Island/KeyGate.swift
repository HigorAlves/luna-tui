import AppKit
import LunaDesign

/// Whether the island's panel gives the keyboard back to the app in front,
/// once the keys are given back or the island closes: only while it has the
/// keyboard (the user may have clicked into their app already), no taker
/// holds the keys (Fill takes them straight after the palette), and no view
/// open is typed into (the chat, Writing).
enum KeyHandback {
    enum Action: Equatable, Sendable {
        case keep, letGo
    }

    /// The views with a field the panel is made key for.
    static let typedInto: Set<IslandView> = [.prompt, .conversation, .write, .speak, .coach, .capture]

    /// `tabClicked`: the user's own click on a tab just changed the view
    /// (`IslandTabClick`).
    static func action(panelIsKey: Bool, keysHeld: Bool, mode: IslandMode, view: IslandView,
                       tabClicked: Bool = false) -> Action {
        guard panelIsKey, !keysHeld else { return .keep }
        if mode == .expanded, typedInto.contains(view) { return .keep }
        // A tab the user clicked, leaving one that had the keys (the Inbox's
        // let go on the way): giving the keyboard back would order the panel
        // out and in under their eyes, a blink, and they are at the island.
        // It waits for the island to close (`setMode`). A view that changed
        // by itself — the Inbox putting a card away — lets go at once, or
        // typing would go to Luna until the island closed.
        if mode == .expanded, tabClicked, IslandTab.of(view) != nil { return .keep }
        return .letGo
    }
}

/// The user's own click on a tab (`IslandState.open`), read once by the next
/// handback (`KeyHandback`): only that keeps the keyboard on a tab switch.
@MainActor
enum IslandTabClick {
    private static var at: CFTimeInterval?
    /// A click newer than this is the one the handback answers.
    static let within: CFTimeInterval = 1

    static func note(now: CFTimeInterval = CACurrentMediaTime()) { at = now }

    /// Whether a tab was just clicked; forgotten once read.
    static func take(now: CFTimeInterval = CACurrentMediaTime()) -> Bool {
        defer { at = nil }
        return at.map { now - $0 <= within } ?? false
    }
}

/// Which keys reach the island's takers (`IslandWindowController.takeKeys`).
enum IslandKeyGate {
    /// Typed into the island's panel while it has the keyboard: a key typed
    /// in Luna's window, once the panel lost the keyboard to it, never is.
    nonisolated static func reaches(eventInPanel: Bool, panelIsKey: Bool) -> Bool {
        eventInPanel && panelIsKey
    }

    /// The Focus tab's ↩ and space: also only while the tab shows, open.
    nonisolated static func focusKeys(panelIsKey: Bool, mode: IslandMode, view: IslandView) -> Bool {
        panelIsKey && mode == .expanded && view == .pomodoro
    }
}

/// Who has the island's keys (`IslandWindowController.takeKeys`): one taker
/// at a time — the keyboard palette, Fill the rest — each given a number to
/// let go with. A taker letting go late, after another took the keys from
/// it, lets go of nothing.
struct IslandKeys: Equatable, Sendable {
    private(set) var owner = 0
    private(set) var held = false

    /// A new taker: the keys are its now, whoever had them.
    mutating func take() -> Int {
        owner += 1
        held = true
        return owner
    }

    /// Lets go for `owner`, or for whoever has them with nil; false when
    /// that is not who has them, and nothing is to be let go.
    mutating func release(_ owner: Int?) -> Bool {
        guard held, owner == nil || owner == self.owner else { return false }
        held = false
        return true
    }

    func holds(_ owner: Int) -> Bool { held && owner == self.owner }
}

// MARK: - KeyGate

/// The island's key taker: one monitor and one observer between `take` and
/// `release`, and who holds the keys (`IslandKeys`).
@MainActor
final class KeyGate {
    private var monitor: Any?
    private var lost: NSObjectProtocol?
    private(set) var owner = IslandKeys()

    var held: Bool { owner.held }
    func holds(_ id: Int) -> Bool { owner.holds(id) }

    /// A new taker. `handle` gets each key typed into `panel` while it has the
    /// keyboard; `lost` runs if the panel stops being key first.
    func take(panel: NSPanel,
              handle: @escaping @MainActor (UInt16, NSEvent.ModifierFlags, Bool) -> Bool,
              lost: (@MainActor () -> Void)?) -> Int {
        release(nil)
        let id = owner.take()
        panel.makeKey()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let code = event.keyCode, modifiers = event.modifierFlags, isRepeat = event.isARepeat
            let taken = MainActor.assumeIsolated {
                // Only what is typed into the island while it has the
                // keyboard: a key in Luna's window (its composer, a sheet)
                // is that window's, whoever still holds the island's keys.
                IslandKeyGate.reaches(eventInPanel: event.window === panel, panelIsKey: panel.isKeyWindow)
                    && handle(code, modifiers, isRepeat)
            }
            return taken ? nil : event
        }
        if let lost {
            self.lost = NotificationCenter.default.addObserver(
                forName: NSWindow.didResignKeyNotification, object: panel, queue: .main
            ) { _ in
                MainActor.assumeIsolated { lost() }
            }
        }
        return id
    }

    /// Lets go for `id` only, or for whoever has them with nil; false when
    /// there was nothing to let go.
    @discardableResult
    func release(_ id: Int?) -> Bool {
        guard owner.release(id) else { return false }
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if let lost { NotificationCenter.default.removeObserver(lost) }
        lost = nil
        return true
    }
}
