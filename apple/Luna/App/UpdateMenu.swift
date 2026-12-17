import AppKit

/// Menu items that wear an SF Symbol, as macOS's own menus do: the menu bar
/// icon's menu and "Check for Updates…" in both menus.
@MainActor
enum UpdateMenu {
    static let title = "Check for Updates…"
    static let symbol = "arrow.down.circle"

    /// "Check for Updates…": `Updater` decides whether it is enabled (`AppDelegate.validateMenuItem`).
    static func item(target: AnyObject?, action: Selector) -> NSMenuItem {
        let item = symbolItem(title, symbol: symbol, action: action)
        item.target = target
        return item
    }

    /// macOS 27 hides item images unless asked to show them (NSMenuItem.h:
    /// "AppKit determines the visibility of menu item images, and will
    /// typically hide images"); without the ask, only the gear it infers
    /// from a "Settings…" title would show.
    static func symbolItem(_ title: String, symbol: String, action: Selector?, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        if let image = NSImage(systemSymbolName: symbol, accessibilityDescription: title) {
            image.isTemplate = true
            item.image = image
            if #available(macOS 27, *) { item.preferredImageVisibility = .visible }
        }
        return item
    }
}
