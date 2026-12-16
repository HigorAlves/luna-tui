import AppKit
import Observation

/// Write with Luna's two shortcuts, both Carbon hotkeys (no permission, both
/// builds): ⌃⌥W opens the polish card; ⌃⌥Space, held, is a take.
@MainActor
@Observable
final class WritingHotkeys {
    static let shared = WritingHotkeys()

    let polish = IslandHotkey()
    let speak = IslandHotkey()

    /// Wires the shortcuts and keeps them bound to Settings → Writing.
    func start(onPolish: @escaping () -> Void, onSpeakDown: @escaping () -> Void, onSpeakUp: @escaping () -> Void,
               state: IslandState = .shared,
               settings: (@MainActor () -> WritingSettings)? = nil) {
        polish.onFire = onPolish
        speak.onFire = onSpeakDown
        speak.onRelease = onSpeakUp
        follow(settings ?? { state.writing })
    }

    /// Binds what `settings` asks for; a part turned off is unbound.
    func apply(_ settings: WritingSettings) {
        polish.bind(settings.polishOn ? settings.polishShortcut : nil)
        speak.bind(settings.speakOn ? settings.speakShortcut : nil)
    }

    func stop() {
        polish.bind(nil)
        speak.bind(nil)
    }

    /// While a shortcut recorder listens, the bound keys must reach it.
    var isSuspended: Bool {
        get { polish.isSuspended }
        set {
            polish.isSuspended = newValue
            speak.isSuspended = newValue
        }
    }

    private func follow(_ settings: @escaping @MainActor () -> WritingSettings) {
        withObservationTracking {
            apply(settings())
        } onChange: { [weak self] in
            Task { @MainActor in self?.follow(settings) }
        }
    }
}
