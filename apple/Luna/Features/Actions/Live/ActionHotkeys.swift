import AppKit
import Observation

/// Ask Luna's key and Chat's two, Carbon hotkeys (no permission, both
/// builds): ⌃⌥A, held, is a spoken request, as Writing's ⌃⌥Space is a take;
/// ⌃⌥O opens Chat; ⌃⌥V, held, types what is said into Chat's field. No
/// monitor, no timer: Carbon calls on the press and the release.
@MainActor
@Observable
final class ActionHotkeys {
    static let shared = ActionHotkeys()

    let ask = IslandHotkey()
    /// Open Chat.
    let chat = IslandHotkey()
    /// Talk to Chat, held.
    let talk = IslandHotkey()

    /// Wires the keys and keeps them bound to Settings → Assistant.
    func start(onDown: @escaping () -> Void, onUp: @escaping () -> Void,
               onChat: @escaping () -> Void = {},
               onTalkDown: @escaping () -> Void = {}, onTalkUp: @escaping () -> Void = {},
               state: IslandState = .shared,
               settings: (@MainActor () -> ActionSettings)? = nil) {
        ask.onFire = onDown
        ask.onRelease = onUp
        chat.onFire = onChat
        talk.onFire = onTalkDown
        talk.onRelease = onTalkUp
        follow(settings ?? { state.actions })
    }

    /// Binds what `settings` asks for; a key turned off is unbound.
    func apply(_ settings: ActionSettings) {
        ask.bind(settings.askOn ? settings.askShortcut : nil)
        chat.bind(settings.chatOn ? settings.chatShortcut : nil)
        talk.bind(settings.talkOn ? settings.talkShortcut : nil)
    }

    func stop() {
        ask.bind(nil)
        chat.bind(nil)
        talk.bind(nil)
    }

    /// While a shortcut recorder listens, the bound keys must reach it.
    var isSuspended: Bool {
        get { ask.isSuspended }
        set {
            ask.isSuspended = newValue
            chat.isSuspended = newValue
            talk.isSuspended = newValue
        }
    }

    private func follow(_ settings: @escaping @MainActor () -> ActionSettings) {
        withObservationTracking {
            apply(settings())
        } onChange: { [weak self] in
            Task { @MainActor in self?.follow(settings) }
        }
    }
}
