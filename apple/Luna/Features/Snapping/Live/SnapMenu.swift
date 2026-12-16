import AppKit

/// The menu bar icon's snapping items: "Desks ▸" — each desk, then "Save
/// Current Windows as Desk…" — "Park Window", and, while a window is
/// parked, "Parked Windows ▸" — each one, then "Put All Back": the way back
/// that does not wait for the closed island's rung to come round.
///
/// The submenus are filled each time they open (`menuNeedsUpdate`), from the
/// desks and the shelf as they are then: nothing is kept in step between
/// opens. Each item wears an SF Symbol — a parked window its app's icon —
/// which macOS 27 hides unless asked to show it.
@MainActor
final class SnapMenu: NSObject, NSMenuDelegate {

    static let shared = SnapMenu()

    static let parkedTitle = "Parked Windows"

    /// The line above the items, hidden with them.
    let separator = NSMenuItem.separator()
    /// The items handed out, to hide while snapping is off.
    private var handedOut: [NSMenuItem] = []
    /// Parked Windows ▸, handed out: shown only while a window is parked.
    private var parkedItems: [NSMenuItem] = []
    /// The shelf the parked windows are put back from.
    var shelf: @MainActor () -> ParkedShelf?

    private let snapping: SnapService

    init(snapping: SnapService = .shared) {
        self.snapping = snapping
        self.shelf = { [snapping] in snapping.shelf }
        super.init()
    }

    /// The items the menu bar icon's menu shows, in order.
    func items() -> [NSMenuItem] {
        let desks = Self.item("Desks", symbol: "rectangle.3.group", action: nil, target: nil)
        let submenu = NSMenu(title: "Desks")
        submenu.delegate = self
        desks.submenu = submenu
        let park = Self.item("Park Window", symbol: "dock.arrow.down.rectangle",
                             action: #selector(SnapMenu.parkWindow(_:)), target: self)
        let parked = Self.item(Self.parkedTitle, symbol: "dock.arrow.up.rectangle", action: nil, target: nil)
        let shelf = NSMenu(title: Self.parkedTitle)
        shelf.delegate = self
        parked.submenu = shelf
        handedOut += [desks, park]
        parkedItems.append(parked)
        return [desks, park, parked]
    }

    /// Shows the items, and the line above them, only while `isOn` says
    /// window snapping is: off, the menu offers no desk and no parking.
    /// Parked Windows ▸ shows only while `parked` counts a window too.
    func follow(_ isOn: @escaping @MainActor () -> Bool, parked: @escaping @MainActor () -> Int) {
        withObservationTracking {
            let on = isOn()
            for item in handedOut + [separator] where item.isHidden == on { item.isHidden = !on }
            let shown = on && parked() > 0
            for item in parkedItems where item.isHidden == shown { item.isHidden = !shown }
        } onChange: { [weak self] in
            // Fired before the write lands: read it on the next turn.
            Task { @MainActor in self?.follow(isOn, parked: parked) }
        }
    }

    /// Each desk, by key then by name as the palette lists them, then saving.
    static func deskItems(_ desks: [DeskSummary], target: AnyObject) -> [NSMenuItem] {
        var items = desks.map { desk in
            let item = item(desk.name, symbol: "macwindow.on.rectangle", action: #selector(SnapMenu.putBack(_:)),
                            target: target)
            item.representedObject = desk.id
            return item
        }
        if !items.isEmpty { items.append(.separator()) }
        items.append(item("Save Current Windows as Desk…", symbol: "plus.rectangle.on.rectangle",
                          action: #selector(SnapMenu.saveDesk(_:)), target: target))
        return items
    }

    /// Each parked window, in the order they were parked — "Safari · parked
    /// 10:12", by its app and never a title, wearing its app's icon while the
    /// app runs — then Put All Back.
    static func parkedItems(_ parked: [ParkedShelf.Parked], target: AnyObject,
                            icon: @MainActor (ParkedShelf.Parked) -> NSImage? = { ParkedView.runningIcon($0) },
                            locale: Locale = .autoupdatingCurrent,
                            timeZone: TimeZone = .autoupdatingCurrent) -> [NSMenuItem] {
        var items = parked.map { window in
            let name = window.appName.isEmpty ? "Window" : window.appName
            let item = item("\(name) · " + ParkedView.parkedLabel(window.parkedAt, locale: locale, timeZone: timeZone),
                            symbol: "macwindow", action: #selector(SnapMenu.putBackParked(_:)), target: target)
            if let app = icon(window)?.copy() as? NSImage {
                app.size = NSSize(width: 16, height: 16)
                item.image = app
            }
            item.representedObject = window
            return item
        }
        if !items.isEmpty { items.append(.separator()) }
        items.append(item("Put All Back", symbol: "arrow.uturn.backward",
                          action: #selector(SnapMenu.putAllBack(_:)), target: target))
        return items
    }

    static func item(_ title: String, symbol: String, action: Selector?, target: AnyObject?) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = target
        if let image = NSImage(systemSymbolName: symbol, accessibilityDescription: title) {
            image.isTemplate = true
            item.image = image
            if #available(macOS 27, *) { item.preferredImageVisibility = .visible }
        }
        return item
    }

    /// What the save alert says: the key the desk will come back with as
    /// it is bound (`key`), or that it has none.
    nonisolated static func saveMessage(slot: Int, key: String?) -> String {
        let all = "Every window on every display, by app."
        guard slot > 0 else { return all }
        guard let key else { return all + " Desk \(slot) has no shortcut set: put it back from here or the palette." }
        return all + " \(key) puts them back."
    }

    /// The shortcut desk `slot` comes back with, as Settings has it; nil
    /// for none, or no slot.
    nonisolated static func deskKey(slot: Int, commands: [SnapCommand]) -> String? {
        guard let id = SnapCoordinator.deskCommand(slot) else { return nil }
        return commands.first { $0.id == id }?.shortcut?.display
    }

    // MARK: - NSMenuDelegate

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if menu.title == Self.parkedTitle {
            Self.parkedItems(shelf()?.parked ?? [], target: self).forEach(menu.addItem)
        } else {
            Self.deskItems(snapping.desks?.desks ?? [], target: self).forEach(menu.addItem)
        }
    }

    // MARK: - Actions

    /// The window in front goes to the notch. The menu bar's menu leaves the
    /// app in front where it was, so its focused window is the one meant.
    @objc func parkWindow(_ sender: NSMenuItem) {
        snapping.coordinator?.performOnFocusedWindow(.park)
    }

    /// That window back where it was, in front; nothing if it was put back
    /// since the menu opened.
    @objc func putBackParked(_ sender: NSMenuItem) {
        guard let window = sender.representedObject as? ParkedShelf.Parked, let shelf = shelf(),
              let index = shelf.parked.firstIndex(where: { $0 === window }) else { return }
        shelf.putBack(index)
    }

    @objc func putAllBack(_ sender: NSMenuItem) {
        shelf()?.putBackAll()
    }

    @objc func putBack(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        snapping.desks?.startPutBack(id)
    }

    /// Asks for a name — "Desk 2" unless another is typed — and saves the
    /// windows as they are on the next free key.
    @objc func saveDesk(_ sender: NSMenuItem) {
        guard let desks = snapping.desks else { return }
        let slot = desks.nextFreeSlot
        let alert = NSAlert()
        alert.messageText = "Save Current Windows as a Desk"
        alert.informativeText = Self.saveMessage(slot: slot, key: Self.deskKey(slot: slot, commands: snapping.commands))
        let field = NSTextField(string: desks.nextName)
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        // An accessory app's alert opens behind the app in front unless Luna comes forward.
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        desks.save(name: name.isEmpty ? desks.nextName : name, slot: slot)
    }
}
