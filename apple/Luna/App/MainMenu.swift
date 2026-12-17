import AppKit

/// The menu bar Luna shows while it is a regular app (`DockPresence`): its
/// own menu, Edit (⌘X, ⌘C, ⌘V in Settings' fields), Window.
///
/// Only then. As an accessory app Luna has no menu bar, so a key-capable island
/// panel never answers ⌘H, ⌘W or ⌘Q by hiding, closing or quitting.
@MainActor
enum MainMenu {
    private static var bar: NSMenu?

    /// Builds the menu bar once, at launch; `show` puts it up and takes it down.
    static func prepare(target: AnyObject, settings: Selector, about: Selector, updates: Selector? = nil) {
        bar = make(target: target, settings: settings, about: about, updates: updates)
    }

    static func show(_ visible: Bool) {
        NSApp.mainMenu = visible ? bar : nil
        // The Window menu is the one macOS lists the open windows in.
        NSApp.windowsMenu = visible ? bar?.items.last?.submenu : nil
    }

    /// `updates` puts "Check for Updates…" after About, as macOS apps do (the direct build's).
    static func make(target: AnyObject, settings: Selector, about: Selector, updates: Selector? = nil) -> NSMenu {
        let bar = NSMenu()
        func menu(_ title: String, _ items: [NSMenuItem]) {
            let m = NSMenu(title: title)
            items.forEach(m.addItem)
            let host = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            host.submenu = m
            bar.addItem(host)
        }
        // No target: the responder chain finds the window, the field or NSApp.
        func item(_ title: String, _ action: Selector, _ key: String,
                  _ modifiers: NSEvent.ModifierFlags = .command, target: AnyObject? = nil) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
            i.keyEquivalentModifierMask = modifiers
            i.target = target
            return i
        }
        menu("Luna", [item("About Luna", about, "", target: target)]
                     + (updates.map { [UpdateMenu.item(target: target, action: $0)] } ?? [])
                     + [.separator(),
                        item("Settings…", settings, ",", target: target), .separator(),
                        item("Hide Luna", #selector(NSApplication.hide(_:)), "h"), .separator(),
                        item("Quit Luna", #selector(NSApplication.terminate(_:)), "q")])
        menu("Edit", [item("Undo", Selector(("undo:")), "z"),
                      item("Redo", Selector(("redo:")), "z", [.command, .shift]), .separator(),
                      item("Cut", #selector(NSText.cut(_:)), "x"),
                      item("Copy", #selector(NSText.copy(_:)), "c"),
                      item("Paste", #selector(NSText.paste(_:)), "v"),
                      item("Select All", #selector(NSText.selectAll(_:)), "a")])
        menu("Window", [item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
                        item("Close", #selector(NSWindow.performClose(_:)), "w")])
        return bar
    }
}
