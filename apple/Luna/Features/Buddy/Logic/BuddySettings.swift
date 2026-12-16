import Foundation
import LunaDesign
import BuddyEngine

/// How often the buddy comes out of the notch on its own.
enum SceneFrequency: String, CaseIterable, Codable, Sendable {
    case off, nowAndThen, often

    var label: String {
        switch self {
        case .off:        "Never"
        case .nowAndThen: "Now and then"
        case .often:      "Often"
        }
    }

    /// The wait between two random scenes, in seconds of idle time.
    var interval: ClosedRange<TimeInterval>? {
        switch self {
        case .off:        nil
        case .nowAndThen: (20 * 60)...(40 * 60)
        case .often:      (5 * 60)...(10 * 60)
        }
    }
}

/// The user's buddy choices, stored as one JSON value.
struct BuddySettings: Codable, Equatable, Sendable {
    static let defaultsKey = "buddySettings"
    /// Where the same value lived while buddies were called characters.
    static let legacyDefaultsKey = "characterSettings"

    var buddy: BuddyID = .luna
    var stateCue: StateCue = .ringPip
    /// Wash the body with the state colour, as the original Luna did.
    var tintBody = false
    /// Colour overrides: buddy → palette key → hex.
    var palettes: [BuddyID: [String: String]] = [:]
    var sceneFrequency: SceneFrequency = .nowAndThen
    /// Whether events (morning hello, a long task done, GitHub, focus breaks)
    /// come with a scene and a message.
    var eventScenes = true

    init() {}

    // MARK: Colours

    func color(for key: String, of id: BuddyID) -> String? { palettes[id]?[key] }

    mutating func setColor(_ hex: String, for key: String, of id: BuddyID) {
        palettes[id, default: [:]][key] = hex
    }

    mutating func resetColors(of id: BuddyID) { palettes[id] = nil }

    /// What the buddy engine and its moments draw from.
    var look: BuddyLook { BuddyLook(stateCue: stateCue, tintBody: tintBody, palettes: palettes) }

    /// The chosen buddy's theme, recoloured with it.
    @MainActor var theme: BuddyTheme { BuddyTheme.of(buddy, overrides: palettes[buddy] ?? [:]) }

    // MARK: Persistence

    static func load(from ud: UserDefaults) -> BuddySettings {
        guard let data = ud.data(forKey: defaultsKey) ?? ud.data(forKey: legacyDefaultsKey),
              let s = try? JSONDecoder().decode(BuddySettings.self, from: data) else { return BuddySettings() }
        return s
    }

    func save(to ud: UserDefaults) {
        if let data = try? JSONEncoder().encode(self) { ud.set(data, forKey: Self.defaultsKey) }
    }

    // MARK: Codable — every field optional, so an unknown value costs only itself

    private enum Keys: String, CodingKey { case buddy, stateCue, tintBody, palettes, sceneFrequency, eventScenes
        /// The buddy's key while buddies were called characters.
        case legacyBuddy = "character"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        let stored = (try? c.decode(String.self, forKey: .buddy)) ?? (try? c.decode(String.self, forKey: .legacyBuddy))
        if let v = stored.flatMap(BuddyID.init(stored:)) { buddy = v }
        if let v = try? c.decode(StateCue.self, forKey: .stateCue) { stateCue = v }
        if let v = try? c.decode(Bool.self, forKey: .tintBody) { tintBody = v }
        if let raw = try? c.decode([String: [String: String]].self, forKey: .palettes) {
            for (k, v) in raw { if let id = BuddyID(stored: k) { palettes[id] = v } }
        }
        if let v = try? c.decode(SceneFrequency.self, forKey: .sceneFrequency) { sceneFrequency = v }
        if let v = try? c.decode(Bool.self, forKey: .eventScenes) { eventScenes = v }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(buddy, forKey: .buddy)
        try c.encode(stateCue, forKey: .stateCue)
        try c.encode(tintBody, forKey: .tintBody)
        try c.encode(Dictionary(uniqueKeysWithValues: palettes.map { ($0.key.rawValue, $0.value) }), forKey: .palettes)
        try c.encode(sceneFrequency, forKey: .sceneFrequency)
        try c.encode(eventScenes, forKey: .eventScenes)
    }
}
