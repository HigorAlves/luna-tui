import Foundation

/// What a snapping hotkey fires: a catalogue command, or one of the user's own
/// layouts. Both live in one center so a combination can only belong to one.
enum SnapHotkey: Hashable, Sendable {
    case command(SnapCommand.ID)
    case layout(UUID)
}

#if !APPSTORE
import AppKit
import Carbon.HIToolbox

/// Registers system-wide hotkeys that **consume** the keystroke.
///
/// Luna's existing hotkey uses `NSEvent.addGlobalMonitorForEvents`, which can
/// observe a key press but cannot swallow it — the focused app receives it too.
/// That is fine for "show the island" and wrong for `⌃⌥←`, which would tile the
/// window *and* move the insertion point in whatever editor is focused. Carbon's
/// `RegisterEventHotKey` is the only API that takes the keystroke, and it is
/// what Magnet itself uses: its stored shortcuts are `carbonKeyCode` /
/// `carbonModifiers`.
@MainActor
final class GlobalHotkeyCenter {

    enum RegistrationError: Error, Equatable {
        /// Another command or layout in this app already owns the combination.
        case alreadyBound(to: SnapHotkey)
        /// Carbon refused it — usually because macOS or another app has it.
        case rejected(OSStatus)
    }

    static let shared = GlobalHotkeyCenter()

    // Carbon's ref and the Swift value are kept in two dictionaries rather than
    // one struct, deliberately.
    //
    // A `struct Binding { let ref: EventHotKeyRef; let shortcut: KeyboardShortcut }`
    // in a dictionary miscompiles: `bindings[id]?.shortcut` returns a garbage
    // KeyboardShortcut for a key that is not present, reading the payload without
    // checking the optional's tag, while `if let b = bindings[id]` on the same
    // dictionary correctly yields nil. `EventHotKeyRef` is an imported opaque
    // pointer, and burying one inside a struct that Optional then wraps is what
    // triggers it. Two plain dictionaries have no such layout and are clearer
    // anyway. Do not merge them back.
    private var refs: [SnapHotkey: EventHotKeyRef] = [:]
    private var shortcuts: [SnapHotkey: KeyboardShortcut] = [:]
    private var handler: EventHandlerRef?
    private var nextCarbonID: UInt32 = 1
    private var byCarbonID: [UInt32: SnapHotkey] = [:]

    /// Fired on the main actor when a registered combination is pressed.
    var onFire: ((SnapHotkey) -> Void)?

    /// While a shortcut recorder listens (`ShortcutSuspension`): nothing is
    /// bound, so the combination pressed reaches the recorder instead of
    /// moving a window. What `apply` is asked for meanwhile is kept, and
    /// bound when it ends.
    var isSuspended = false {
        didSet {
            guard isSuspended != oldValue else { return }
            if isSuspended { unregisterAll() } else { failures = bind(wanted) }
        }
    }
    /// What `apply` was last asked to bind.
    private var wanted: [(SnapHotkey, KeyboardShortcut?)] = []
    /// What the last bind could not bind, with why.
    private(set) var failures: [(SnapHotkey, RegistrationError)] = []

    // MARK: - Registration

    /// Binds `shortcut` to `hotkey`, replacing any binding it already had.
    /// Returns the conflicting owner when the combination is taken.
    @discardableResult
    func register(_ shortcut: KeyboardShortcut, for hotkey: SnapHotkey) -> Result<Void, RegistrationError> {
        if let (owner, _) = shortcuts.first(where: { $0.value == shortcut }), owner != hotkey {
            return .failure(.alreadyBound(to: owner))
        }
        // Re-registering replaces the binding rather than stacking a second
        // one, which would fire the handler twice.
        unregister(hotkey)
        installHandlerIfNeeded()

        let carbonID = nextCarbonID
        nextCarbonID += 1
        var ref: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: Self.signature, id: carbonID)
        let status = RegisterEventHotKey(UInt32(shortcut.keyCode),
                                         Self.carbonModifiers(shortcut.modifiers),
                                         hotKeyID,
                                         GetEventDispatcherTarget(),
                                         0,
                                         &ref)
        guard status == noErr, let ref else { return .failure(.rejected(status)) }
        refs[hotkey] = ref
        shortcuts[hotkey] = shortcut
        byCarbonID[carbonID] = hotkey
        return .success(())
    }

    func unregister(_ hotkey: SnapHotkey) {
        shortcuts[hotkey] = nil
        guard let ref = refs.removeValue(forKey: hotkey) else { return }
        UnregisterEventHotKey(ref)
        byCarbonID = byCarbonID.filter { $0.value != hotkey }
    }

    func unregisterAll() {
        // Over a snapshot of the keys: unregister mutates both dictionaries.
        for hotkey in Array(refs.keys) { unregister(hotkey) }
    }

    /// Rebinds everything in one pass, which is what Settings and launch both
    /// want: the commands first, then the user's layouts, so a layout that
    /// repeats a command's key is the one refused. Returns what could not be
    /// bound, with why; while suspended nothing is bound, and nothing refused.
    @discardableResult
    func apply(commands: [SnapCommand],
               layouts: [(id: UUID, shortcut: KeyboardShortcut?)] = []) -> [(SnapHotkey, RegistrationError)] {
        wanted = commands.map { (SnapHotkey.command($0.id), $0.shortcut) }
               + layouts.map { (SnapHotkey.layout($0.id), $0.shortcut) }
        guard !isSuspended else { return [] }
        failures = bind(wanted)
        return failures
    }

    private func bind(_ wanted: [(SnapHotkey, KeyboardShortcut?)]) -> [(SnapHotkey, RegistrationError)] {
        unregisterAll()
        var failures: [(SnapHotkey, RegistrationError)] = []
        for (hotkey, shortcut) in wanted {
            guard let shortcut else { continue }
            if case .failure(let why) = register(shortcut, for: hotkey) {
                failures.append((hotkey, why))
            }
        }
        return failures
    }

    func shortcut(for hotkey: SnapHotkey) -> KeyboardShortcut? {
        shortcuts[hotkey]
    }

    var boundCount: Int { refs.count }

    // MARK: - Carbon plumbing

    nonisolated private static let signature: OSType = {
        // 'LUNA' as a four-char code.
        let chars: [UInt8] = Array("LUNA".utf8)
        return chars.reduce(0) { ($0 << 8) | OSType($1) }
    }()

    static func carbonModifiers(_ flags: NSEvent.ModifierFlags) -> UInt32 {
        KeyboardShortcut.carbonModifiers(flags)
    }

    private func installHandlerIfNeeded() {
        guard handler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                 eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetEventDispatcherTarget(), { _, event, userData in
            guard let event, let userData else { return OSStatus(eventNotHandledErr) }
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            // The island's shortcut (`IslandHotkey`) has its own handler: pass it on.
            guard status == noErr, hotKeyID.signature == GlobalHotkeyCenter.signature else {
                return OSStatus(eventNotHandledErr)
            }
            let center = Unmanaged<GlobalHotkeyCenter>.fromOpaque(userData).takeUnretainedValue()
            // Carbon calls back on the main thread; assumeIsolated states that
            // rather than hopping through a Task, which would let the keystroke
            // and the tile land in different turns.
            MainActor.assumeIsolated { center.fire(carbonID: hotKeyID.id) }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }

    private func fire(carbonID: UInt32) {
        guard let hotkey = byCarbonID[carbonID] else { return }
        onFire?(hotkey)
    }
}
#endif
