import Foundation

/// The ways Rewrite can turn a text.
enum Tone: String, Codable, CaseIterable, Sendable {
    case friendlier, professional, shorter, clearer, confident, translate

    var label: String {
        switch self {
        case .friendlier:   "Friendlier"
        case .professional: "Professional"
        case .shorter:      "Shorter"
        case .clearer:      "Clearer"
        case .confident:    "Confident"
        case .translate:    "Translate"
        }
    }

    var symbol: String {
        switch self {
        case .friendlier:   "face.smiling"
        case .professional: "briefcase"
        case .shorter:      "arrow.down.right.and.arrow.up.left"
        case .clearer:      "text.magnifyingglass"
        case .confident:    "bolt"
        case .translate:    "character.bubble"
        }
    }

    /// What the model is asked to do. Translate's target is added by the caller.
    var instruction: String {
        switch self {
        case .friendlier:   "Make it warmer and friendlier, still natural for the situation."
        case .professional: "Make it professional and polite, as for a client or a manager."
        case .shorter:      "Make it shorter: say the same thing in fewer words."
        case .clearer:      "Make it clearer: simpler words, shorter sentences, the point first."
        case .confident:    "Make it more confident: remove hedging and apologies, keep it polite."
        case .translate:    "Translate it."
        }
    }
}

/// Rewrite's starting tone for the app the text came from.
enum ToneDefaults {
    static let builtIn: [String: Tone] = [
        "com.apple.mail": .professional,
        "com.microsoft.Outlook": .professional,
        "com.readdle.smartemail-Mac": .professional,
        "com.superhuman.electron": .professional,
        "com.tinyspeck.slackmacgap": .friendlier,
        "com.hnc.Discord": .friendlier,
        "com.apple.MobileSMS": .friendlier,
        "net.whatsapp.WhatsApp": .friendlier,
    ]

    static func tone(forApp bundleId: String?, overrides: [String: Tone]) -> Tone {
        guard let bundleId else { return .clearer }
        return overrides[bundleId] ?? builtIn[bundleId] ?? .clearer
    }
}

/// Which language Translate writes in: English for anything else, and for
/// English the user's other language, when the Mac lists one.
enum TranslateTarget {
    static func pick(textLanguage: String?, preferred: [String]) -> String? {
        guard let textLanguage else { return nil }
        let text = code(textLanguage)
        if text != "en" { return "en" }
        return preferred.map(code).first { $0 != "en" }
    }

    static func code(_ identifier: String) -> String {
        Locale(identifier: identifier).language.languageCode?.identifier ?? identifier
    }
}
