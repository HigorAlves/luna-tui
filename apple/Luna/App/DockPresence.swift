import AppKit

/// Luna lives in the menu bar and the notch, with no Dock icon. While one of
/// its windows is open (Settings, Agents) it is a regular app: in the Dock and
/// ⌘-Tab, wearing the chosen icon (`AppIcons`), with a menu bar (`MainMenu`).
/// It goes back to an accessory app when the last one closes.
///
/// A window Luna opens calls `opened` and, from `windowWillClose`, `closed`;
/// one that doesn't never puts Luna in the Dock. The owner can be anything that
/// stands for a window Luna doesn't open itself: `Updater` for Sparkle's.
@MainActor
final class DockPresence {
    static let shared = DockPresence(apply: Composition.applyActivationPolicy)

    nonisolated static func policy(openWindows: Int) -> NSApplication.ActivationPolicy {
        openWindows > 0 ? .regular : .accessory
    }

    private var owners: Set<ObjectIdentifier> = []
    /// What `applicationDidFinishLaunching` sets.
    private var current: NSApplication.ActivationPolicy = .accessory
    private let apply: @MainActor (NSApplication.ActivationPolicy) -> Void

    init(apply: @escaping @MainActor (NSApplication.ActivationPolicy) -> Void) {
        self.apply = apply
    }

    func opened(_ owner: AnyObject) {
        owners.insert(ObjectIdentifier(owner))
        update()
    }

    func closed(_ owner: AnyObject) {
        owners.remove(ObjectIdentifier(owner))
        update()
    }

    private func update() {
        let policy = Self.policy(openWindows: owners.count)
        guard policy != current else { return }
        current = policy
        apply(policy)
    }
}
