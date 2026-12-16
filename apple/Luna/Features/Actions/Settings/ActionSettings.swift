import AppKit

/// Settings → Assistant → Ask Luna: the key held to ask, Open Chat's key and
/// Talk to Chat's held key, and whether each is bound. Kept whole as JSON
/// under `Preference.actions`.
struct ActionSettings: Codable, Equatable, Sendable {
    var askOn = true
    /// ⌃⌥A, held while talking, as Writing's ⌃⌥Space is.
    var askShortcut = KeyboardShortcut(keyCode: 0, modifiers: [.control, .option])
    var chatOn = true
    /// ⌃⌥O: the island opens on Chat, ready to type.
    var chatShortcut = KeyboardShortcut(keyCode: 31, modifiers: [.control, .option])
    var talkOn = true
    /// ⌃⌥V, held while talking: the words are typed into Chat's field, never sent.
    var talkShortcut = KeyboardShortcut(keyCode: 9, modifiers: [.control, .option])

    /// The three keys, by the name Settings and every recorder's refusal show.
    enum Key: CaseIterable, Sendable {
        case ask, chat, talk

        var name: String {
            switch self {
            case .ask: "Ask Luna"
            case .chat: "Open Chat"
            case .talk: "Talk to Chat"
            }
        }

        var on: WritableKeyPath<ActionSettings, Bool> {
            switch self {
            case .ask: \.askOn
            case .chat: \.chatOn
            case .talk: \.talkOn
            }
        }

        var shortcut: WritableKeyPath<ActionSettings, KeyboardShortcut> {
            switch self {
            case .ask: \.askShortcut
            case .chat: \.chatShortcut
            case .talk: \.talkShortcut
            }
        }
    }

    init() {}

    /// Every key optional on the way in: a setting added later keeps its default.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ActionSettings()
        askOn = try c.decodeIfPresent(Bool.self, forKey: .askOn) ?? d.askOn
        askShortcut = try c.decodeIfPresent(KeyboardShortcut.self, forKey: .askShortcut) ?? d.askShortcut
        chatOn = try c.decodeIfPresent(Bool.self, forKey: .chatOn) ?? d.chatOn
        chatShortcut = try c.decodeIfPresent(KeyboardShortcut.self, forKey: .chatShortcut) ?? d.chatShortcut
        talkOn = try c.decodeIfPresent(Bool.self, forKey: .talkOn) ?? d.talkOn
        talkShortcut = try c.decodeIfPresent(KeyboardShortcut.self, forKey: .talkShortcut) ?? d.talkShortcut
    }

    static func load(from defaults: UserDefaults = .standard) -> ActionSettings {
        Preference.actions.read(json: ActionSettings.self, from: defaults) ?? ActionSettings()
    }

    /// Who already has `shortcut`, by the name Settings shows; nil when it is
    /// free. A snapping command's label first, then a layout's name, then one
    /// of `others` (the island's shortcut, Writing's: `SnapService.otherShortcuts`),
    /// so Ask Luna's, Open Chat's and Talk to Chat's recorders refuse a key
    /// and say whose it is.
    static func owner(of shortcut: KeyboardShortcut, commands: [SnapCommand], layouts: [SnapLayout],
                      others: [NamedShortcut]) -> String? {
        commands.first { $0.shortcut == shortcut }?.label
            ?? layouts.first { $0.shortcut == shortcut }?.name
            ?? others.first { $0.shortcut == shortcut }?.name
    }
}
