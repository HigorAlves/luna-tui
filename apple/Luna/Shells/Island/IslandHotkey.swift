import AppKit
import Carbon.HIToolbox

/// The shortcut that opens the island (Settings → General → Shortcut).
///
/// A Carbon hotkey, not an `NSEvent` global monitor: macOS hands a global
/// monitor key presses only when the app is trusted for Accessibility, so the
/// shortcut did nothing in the App Store build, nothing in the direct one until
/// Snapping had asked, and nothing while a Luna window was in front.
/// `RegisterEventHotKey` needs no permission, works in the sandbox, and takes
/// the keystroke so the focused app doesn't also get it.
@MainActor
@Observable
final class IslandHotkey {

    enum Status: Equatable {
        case off
        case bound
        /// Snapping, macOS or another app already has the combination.
        case taken
    }

    static let shared = IslandHotkey()

    private(set) var status: Status = .off

    /// While a shortcut recorder listens, the bound keys must reach it, not
    /// open the island.
    var isSuspended = false {
        didSet { if isSuspended != oldValue { apply() } }
    }

    /// Called on the main actor when the shortcut is pressed.
    @ObservationIgnored var onFire: (() -> Void)?
    /// Called when it is let go: hold-to-talk's end.
    @ObservationIgnored var onRelease: (() -> Void)?

    /// A press or a release, as Carbon's event kind says.
    enum Edge: Equatable {
        case pressed, released

        init?(kind: UInt32) {
            switch kind {
            case UInt32(kEventHotKeyPressed): self = .pressed
            case UInt32(kEventHotKeyReleased): self = .released
            default: return nil
            }
        }
    }

    @ObservationIgnored private var shortcut: KeyboardShortcut?
    @ObservationIgnored private var ref: EventHotKeyRef?
    @ObservationIgnored private var handler: EventHandlerRef?
    /// Each instance its own id, so one handler never answers for another's key.
    @ObservationIgnored private let carbonID: UInt32

    private static var nextID: UInt32 = 1

    init() {
        carbonID = Self.nextID
        Self.nextID += 1
    }

    isolated deinit {
        if let ref { UnregisterEventHotKey(ref) }
        if let handler { RemoveEventHandler(handler) }
    }

    /// Binds `shortcut`, replacing the last one; nil unbinds.
    func bind(_ shortcut: KeyboardShortcut?) {
        self.shortcut = shortcut
        apply()
    }

    private func apply() {
        if let ref { UnregisterEventHotKey(ref) }
        ref = nil
        guard let shortcut else { status = .off; return }
        // Suspended keeps the status: the shortcut is still the user's.
        guard !isSuspended else { return }
        installHandlerIfNeeded()
        var newRef: EventHotKeyRef?
        let result = RegisterEventHotKey(UInt32(shortcut.keyCode),
                                         KeyboardShortcut.carbonModifiers(shortcut.modifiers),
                                         EventHotKeyID(signature: Self.signature, id: carbonID),
                                         GetEventDispatcherTarget(), 0, &newRef)
        ref = result == noErr ? newRef : nil
        status = ref == nil ? .taken : .bound
    }

    // MARK: - Carbon plumbing

    /// 'LUNI' — not Snapping's 'LUNA', so each handler knows its own presses.
    nonisolated static let signature: OSType = "LUNI".utf8.reduce(0) { ($0 << 8) | OSType($1) }

    private func installHandlerIfNeeded() {
        guard handler == nil else { return }
        var specs = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                     EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
        InstallEventHandler(GetEventDispatcherTarget(), { _, event, userData in
            guard let event, let userData else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &id)
            // Someone else's hotkey: pass it on to the next handler.
            guard status == noErr, id.signature == IslandHotkey.signature else { return OSStatus(eventNotHandledErr) }
            let hotkey = Unmanaged<IslandHotkey>.fromOpaque(userData).takeUnretainedValue()
            let edge = Edge(kind: GetEventKind(event))
            // Carbon calls back on the main thread.
            return MainActor.assumeIsolated {
                guard id.id == hotkey.carbonID else { return OSStatus(eventNotHandledErr) }
                switch edge {
                case .pressed: hotkey.onFire?()
                case .released: hotkey.onRelease?()
                case nil: break
                }
                return noErr
            }
        }, specs.count, &specs, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }
}

extension KeyboardShortcut {
    /// `NSEvent.ModifierFlags` are not Carbon's masks; they have to be mapped.
    static func carbonModifiers(_ flags: NSEvent.ModifierFlags) -> UInt32 {
        var out: UInt32 = 0
        if flags.contains(.command) { out |= UInt32(cmdKey) }
        if flags.contains(.option)  { out |= UInt32(optionKey) }
        if flags.contains(.control) { out |= UInt32(controlKey) }
        if flags.contains(.shift)   { out |= UInt32(shiftKey) }
        return out
    }
}
