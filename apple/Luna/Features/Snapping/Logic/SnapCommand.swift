import Foundation
import AppKit
import BuddyEngine

// MARK: - Shortcut

/// A key combination, stored the way Carbon wants it back.
///
/// `keyCode` is a virtual key code, which is layout-independent — the physical
/// key matters, not the character printed on it, so a binding survives switching
/// to a different keyboard layout.
struct KeyboardShortcut: Equatable, Hashable, Codable, Sendable {
    var keyCode: UInt16
    var modifiers: NSEvent.ModifierFlags

    init(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    // ModifierFlags is an OptionSet of UInt, not Codable; store the raw value.
    private enum CodingKeys: String, CodingKey { case keyCode, modifiers }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        keyCode = try c.decode(UInt16.self, forKey: .keyCode)
        modifiers = NSEvent.ModifierFlags(rawValue: try c.decode(UInt.self, forKey: .modifiers))
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(keyCode, forKey: .keyCode)
        try c.encode(modifiers.rawValue, forKey: .modifiers)
    }

    /// `NSEvent.ModifierFlags` is an OptionSet whose Hashable conformance is not
    /// synthesised through, so hash on the raw value.
    func hash(into hasher: inout Hasher) {
        hasher.combine(keyCode)
        hasher.combine(modifiers.rawValue)
    }

    /// `⌃⌥←`. Modifier order follows macOS's own convention, so a recorded
    /// shortcut reads the same here as it does in a menu.
    var display: String {
        var s = ""
        if modifiers.contains(.control) { s += "⌃" }
        if modifiers.contains(.option)  { s += "⌥" }
        if modifiers.contains(.shift)   { s += "⇧" }
        if modifiers.contains(.command) { s += "⌘" }
        return s + Self.keyName(keyCode)
    }

    static func keyName(_ code: UInt16) -> String {
        switch code {
        case 123: "←"; case 124: "→"; case 125: "↓"; case 126: "↑"
        case 36:  "↩"; case 49:  "Space"; case 51: "⌫"; case 53: "⎋"
        case 0: "A"; case 11: "B"; case 8: "C"; case 2: "D"; case 14: "E"
        case 3: "F"; case 5: "G"; case 4: "H"; case 34: "I"; case 38: "J"
        case 40: "K"; case 37: "L"; case 46: "M"; case 45: "N"; case 31: "O"
        case 35: "P"; case 12: "Q"; case 15: "R"; case 1: "S"; case 17: "T"
        case 32: "U"; case 9: "V"; case 13: "W"; case 7: "X"; case 16: "Y"
        case 6: "Z"
        case 18: "1"; case 19: "2"; case 20: "3"; case 21: "4"; case 23: "5"
        case 22: "6"; case 26: "7"; case 28: "8"; case 25: "9"; case 29: "0"
        case 27: "-"; case 24: "="; case 50: "`"
        default: "#\(code)"
        }
    }
}

// MARK: - Command

/// One tiling action: where the window lands, and what fires it.
///
/// This is Magnet's command object minus the activation strip. Magnet paints a
/// screen-edge area per command; Luna's drag target is the notch, and the choice
/// is made from the palette, so a command only needs a target and a shortcut.
struct SnapCommand: Equatable, Codable, Sendable, Identifiable {

    enum ID: String, Codable, Sendable, CaseIterable {
        case left, right, top, bottom
        case topLeft, topRight, bottomLeft, bottomRight
        case leftThird, centerThird, rightThird
        case leftTwoThirds, rightTwoThirds
        case wideCenter, leftSidebar, rightSidebar
        case maximize, center, restore
        // Snapping 2: the keyboard palette and parking, moves between displays
        // and sizes, undo, and the nine desks.
        case palette, park
        case nextDisplay, previousDisplay, larger, smaller, undo
        case desk1, desk2, desk3, desk4, desk5, desk6, desk7, desk8, desk9

        /// Whether the command lands the window on its grid frame. The rest
        /// carry a placeholder target: restore replays a remembered frame, and
        /// the Snapping 2 commands move, resize, open the palette or put a desk
        /// back, each by its own route.
        var isGridMove: Bool {
            switch self {
            case .restore, .palette, .park, .nextDisplay, .previousDisplay, .larger, .smaller, .undo,
                 .desk1, .desk2, .desk3, .desk4, .desk5, .desk6, .desk7, .desk8, .desk9:
                false
            default:
                true
            }
        }
    }

    var id: ID
    var label: String
    /// Where the window lands. `nil` for commands that are not a grid rect —
    /// `restore` returns a window to the frame it had before its first snap.
    var target: GridFrame
    var shortcut: KeyboardShortcut?

    /// Grouping for the settings list, mirroring Magnet's sidebar.
    var group: Group

    enum Group: String, Codable, Sendable, CaseIterable {
        // The raw values are stored with the commands, so `halves` keeps its name.
        case halves, quarters, thirds, twoThirds, centerAndSidebars, screen
        case moveAndSize, palette, desks
        var label: String {
            switch self {
            case .halves:            "Half Screen"
            case .quarters:          "Quarters"
            case .thirds:            "Thirds"
            case .twoThirds:         "Two Thirds"
            case .centerAndSidebars: "Center & Sidebars"
            case .screen:            "Screen"
            case .moveAndSize:       "Move & Size"
            case .palette:           "Palette"
            case .desks:             "Desks"
            }
        }
    }

    // MARK: - Defaults

    /// Shortcuts match Magnet's, so a Magnet user's muscle memory transfers
    /// intact; the Center & Sidebars commands are Luna's own. Every one is ⌃⌥
    /// and one key, except the display moves, which add ⌘ because ⌃⌥ and the
    /// arrows are already the halves. The tradeoff is recorded in the plan:
    /// both apps installed at once would fight over every binding.
    static let defaults: [SnapCommand] = tiling + snapping2

    private static let tiling: [SnapCommand] = [
        .init(id: .left,   label: "Left Half",   target: .init(col: 0,  row: 0, cols: 12, rows: 12),
              shortcut: .init(keyCode: 123, modifiers: [.control, .option]), group: .halves),
        .init(id: .right,  label: "Right Half",  target: .init(col: 12, row: 0, cols: 12, rows: 12),
              shortcut: .init(keyCode: 124, modifiers: [.control, .option]), group: .halves),
        .init(id: .top,    label: "Top Half",    target: .init(col: 0,  row: 0, cols: 24, rows: 6),
              shortcut: .init(keyCode: 126, modifiers: [.control, .option]), group: .halves),
        .init(id: .bottom, label: "Bottom Half", target: .init(col: 0,  row: 6, cols: 24, rows: 6),
              shortcut: .init(keyCode: 125, modifiers: [.control, .option]), group: .halves),

        .init(id: .topLeft,     label: "Top Left",     target: .init(col: 0,  row: 0, cols: 12, rows: 6),
              shortcut: .init(keyCode: 32, modifiers: [.control, .option]), group: .quarters),
        .init(id: .topRight,    label: "Top Right",    target: .init(col: 12, row: 0, cols: 12, rows: 6),
              shortcut: .init(keyCode: 34, modifiers: [.control, .option]), group: .quarters),
        .init(id: .bottomLeft,  label: "Bottom Left",  target: .init(col: 0,  row: 6, cols: 12, rows: 6),
              shortcut: .init(keyCode: 38, modifiers: [.control, .option]), group: .quarters),
        .init(id: .bottomRight, label: "Bottom Right", target: .init(col: 12, row: 6, cols: 12, rows: 6),
              shortcut: .init(keyCode: 40, modifiers: [.control, .option]), group: .quarters),

        .init(id: .leftThird,   label: "Left Third",   target: .init(col: 0,  row: 0, cols: 8, rows: 12),
              shortcut: .init(keyCode: 2,  modifiers: [.control, .option]), group: .thirds),
        .init(id: .centerThird, label: "Center Third", target: .init(col: 8,  row: 0, cols: 8, rows: 12),
              shortcut: .init(keyCode: 3,  modifiers: [.control, .option]), group: .thirds),
        .init(id: .rightThird,  label: "Right Third",  target: .init(col: 16, row: 0, cols: 8, rows: 12),
              shortcut: .init(keyCode: 5,  modifiers: [.control, .option]), group: .thirds),

        .init(id: .leftTwoThirds,  label: "Left Two Thirds",  target: .init(col: 0, row: 0, cols: 16, rows: 12),
              shortcut: .init(keyCode: 14, modifiers: [.control, .option]), group: .twoThirds),
        .init(id: .rightTwoThirds, label: "Right Two Thirds", target: .init(col: 8, row: 0, cols: 16, rows: 12),
              shortcut: .init(keyCode: 17, modifiers: [.control, .option]), group: .twoThirds),

        // 7/12 of the width in the middle, and 5/24 at either edge: a wide
        // working window between two sidebars.
        .init(id: .wideCenter,   label: "Wide Center",   target: .init(col: 5,  row: 0, cols: 14, rows: 12),
              shortcut: .init(keyCode: 45, modifiers: [.control, .option]), group: .centerAndSidebars),
        .init(id: .leftSidebar,  label: "Left Sidebar",  target: .init(col: 0,  row: 0, cols: 5,  rows: 12),
              shortcut: .init(keyCode: 11, modifiers: [.control, .option]), group: .centerAndSidebars),
        .init(id: .rightSidebar, label: "Right Sidebar", target: .init(col: 19, row: 0, cols: 5,  rows: 12),
              shortcut: .init(keyCode: 46, modifiers: [.control, .option]), group: .centerAndSidebars),

        .init(id: .maximize, label: "Maximize", target: .init(col: 0, row: 0, cols: 24, rows: 12),
              shortcut: .init(keyCode: 36, modifiers: [.control, .option]), group: .screen),
        .init(id: .center,   label: "Center",   target: .init(col: 4, row: 2, cols: 16, rows: 8),
              shortcut: .init(keyCode: 8,  modifiers: [.control, .option]), group: .screen),
        // restore has no meaningful grid target; it replays a remembered frame.
        .init(id: .restore,  label: "Restore",  target: .init(col: 0, row: 0, cols: 24, rows: 12),
              shortcut: .init(keyCode: 51, modifiers: [.control, .option]), group: .screen),
    ]

    /// Commands that are not a grid frame: their target is the full-screen
    /// placeholder `restore` already uses, never read.
    private static let snapping2: [SnapCommand] = {
        let co: NSEvent.ModifierFlags = [.control, .option]
        let screen = GridFrame(col: 0, row: 0, cols: 24, rows: 12)
        func make(_ id: ID, _ label: String, _ key: UInt16?, _ group: Group,
                  _ modifiers: NSEvent.ModifierFlags = co) -> SnapCommand {
            .init(id: id, label: label, target: screen,
                  shortcut: key.map { KeyboardShortcut(keyCode: $0, modifiers: modifiers) }, group: group)
        }
        let cmd: NSEvent.ModifierFlags = [.control, .option, .command]
        var list: [SnapCommand] = [
            make(.nextDisplay, "Next Display", 124, .moveAndSize, cmd),
            make(.previousDisplay, "Previous Display", 123, .moveAndSize, cmd),
            make(.larger, "Larger", 24, .moveAndSize),          // =
            make(.smaller, "Smaller", 27, .moveAndSize),        // -
            make(.undo, "Undo", 6, .moveAndSize),               // Z
            make(.palette, "Open Palette", 1, .palette),        // S
            // Parking a window has no key until the user gives it one.
            make(.park, "Park Window", nil, .palette),
        ]
        // The digit row, 1 to 9: the key codes are not in order on the keyboard.
        let digits: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25]
        let desks: [ID] = [.desk1, .desk2, .desk3, .desk4, .desk5, .desk6, .desk7, .desk8, .desk9]
        for (n, (id, key)) in zip(desks, digits).enumerated() {
            list.append(make(id, "Desk \(n + 1)", key, .desks))
        }
        return list
    }()

    /// Defaults Luna once shipped and has since changed: a saved list still
    /// carrying one moves to today's default. The thirds were bound to the
    /// digit keys 3 and 5 instead of Magnet's F and G.
    static let retiredDefaults: [ID: KeyboardShortcut] = [
        .centerThird: .init(keyCode: 20, modifiers: [.control, .option]),
        .rightThird:  .init(keyCode: 23, modifiers: [.control, .option]),
    ]
}
