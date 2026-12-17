import AppKit
import LunaDesign

/// Settings → Writing: the polish card, the talk shortcut, the coach. Kept
/// whole as JSON under `Preference.writing`.
struct WritingSettings: Codable, Equatable, Sendable {
    /// The card's look: a piece of the island, or the system's own glass.
    enum Look: String, Codable, CaseIterable, Sendable { case island, glass }
    /// Where a polish shows: next to the text, or in the notch.
    enum ShowIn: String, Codable, CaseIterable, Sendable { case card, notch }
    enum EnglishVariant: String, Codable, CaseIterable, Sendable { case us, uk }

    /// ⌃⌥W.
    var polishShortcut = KeyboardShortcut(keyCode: 13, modifiers: [.control, .option])
    /// ⌃⌥Space, held while talking.
    var speakShortcut = KeyboardShortcut(keyCode: 49, modifiers: [.control, .option])
    var polishOn = true
    var speakOn = true
    var look: Look = .island
    var showIn: ShowIn = .card
    var englishVariant: EnglishVariant = .us
    /// Apps Luna never reads text from, by bundle id.
    var neverRead: [String] = WritingSettings.defaultNeverRead
    /// Rewrite's starting tone per app, over `ToneDefaults`' own.
    var toneByApp: [String: Tone] = [:]
    /// Words the checker never flags.
    var dictionary: [String] = []
    var coachOn = true
    /// Lessons may quote one of the user's own sentences. Off until they say so.
    var keepExamples = false
    /// Rules the user said they know: the coach stops counting them.
    var mutedRules: [String] = []
    /// When Home last offered the weekly recap.
    var lastRecapShown: Date? = nil

    /// Password managers and the system's own: Luna never reads them.
    static let defaultNeverRead = [
        "com.1password.1password", "com.agilebits.onepassword7", "com.bitwarden.desktop",
        "com.apple.Passwords", "com.apple.keychainaccess", "com.dashlane.dashlanephonefinal",
        "org.keepassxc.keepassxc", "com.hicknhacksoftware.MacPass", "me.proton.pass.electron",
        "in.sinew.Enpass-Desktop", "com.markmcguill.strongbox.mac", "com.lastpass.LastPass",
    ]

    init() {}

    /// Every key optional on the way in: a setting added later keeps its default.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = WritingSettings()
        polishShortcut = try c.decodeIfPresent(KeyboardShortcut.self, forKey: .polishShortcut) ?? d.polishShortcut
        speakShortcut = try c.decodeIfPresent(KeyboardShortcut.self, forKey: .speakShortcut) ?? d.speakShortcut
        polishOn = try c.decodeIfPresent(Bool.self, forKey: .polishOn) ?? d.polishOn
        speakOn = try c.decodeIfPresent(Bool.self, forKey: .speakOn) ?? d.speakOn
        look = try c.decodeIfPresent(Look.self, forKey: .look) ?? d.look
        showIn = try c.decodeIfPresent(ShowIn.self, forKey: .showIn) ?? d.showIn
        englishVariant = try c.decodeIfPresent(EnglishVariant.self, forKey: .englishVariant) ?? d.englishVariant
        neverRead = try c.decodeIfPresent([String].self, forKey: .neverRead) ?? d.neverRead
        toneByApp = try c.decodeIfPresent([String: Tone].self, forKey: .toneByApp) ?? d.toneByApp
        dictionary = try c.decodeIfPresent([String].self, forKey: .dictionary) ?? d.dictionary
        coachOn = try c.decodeIfPresent(Bool.self, forKey: .coachOn) ?? d.coachOn
        keepExamples = try c.decodeIfPresent(Bool.self, forKey: .keepExamples) ?? d.keepExamples
        mutedRules = try c.decodeIfPresent([String].self, forKey: .mutedRules) ?? d.mutedRules
        lastRecapShown = try c.decodeIfPresent(Date.self, forKey: .lastRecapShown)
    }

    static func load(from defaults: UserDefaults = .standard) -> WritingSettings {
        Preference.writing.read(json: WritingSettings.self, from: defaults) ?? WritingSettings()
    }
}
