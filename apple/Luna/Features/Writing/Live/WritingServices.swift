import AppKit
import AppIntents

/// Right-click → Services → Polish with Luna: the text the app hands over
/// opens the card. A sandboxed app can't read another app's selection, so
/// this is how the App Store build polishes one; the direct build has it too.
final class WritingServicesProvider: NSObject {
    /// `NSMessage` in the Info.plist's `NSServices` (project.yml).
    static let message = "polishWithLuna"

    @objc func polishWithLuna(_ pboard: NSPasteboard, userData: String?,
                              error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        guard let text = pboard.string(forType: .string) else {
            error.pointee = "There was no text to polish." as NSString
            return
        }
        MainActor.assumeIsolated { WritingController.shared.startPolish(serviceText: text) }
    }
}

// MARK: - Shortcuts and Spotlight

/// The tones, as Shortcuts lists them.
enum ToneOption: String, AppEnum, CaseIterable {
    case friendlier, professional, shorter, clearer, confident, translate

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Tone"
    static let caseDisplayRepresentations: [ToneOption: DisplayRepresentation] = [
        .friendlier: "Friendlier", .professional: "Professional", .shorter: "Shorter",
        .clearer: "Clearer", .confident: "Confident", .translate: "Translate",
    ]

    var tone: Tone { Tone(rawValue: rawValue)! }
}

/// Fixes a text's spelling, grammar and punctuation, on this Mac.
struct PolishTextIntent: AppIntent {
    static let title: LocalizedStringResource = "Polish Text"
    static let description = IntentDescription("Fixes spelling, grammar and punctuation with Apple Intelligence, on this Mac.")

    @Parameter(title: "Text", inputOptions: String.IntentInputOptions(multiline: true))
    var text: String

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        .result(value: await WritingService.shared.autoFix(text))
    }
}

/// Rewrites a text in a tone, adding no facts it didn't have.
struct RewriteTextIntent: AppIntent {
    static let title: LocalizedStringResource = "Rewrite Text"
    static let description = IntentDescription("Rewrites text in a tone with Apple Intelligence. Names, numbers and dates are never added.")

    @Parameter(title: "Text", inputOptions: String.IntentInputOptions(multiline: true))
    var text: String

    @Parameter(title: "Tone", default: .clearer)
    var tone: ToneOption

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        .result(value: await WritingService.shared.autoRewrite(text, tone: tone.tone))
    }
}

struct LunaShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: PolishTextIntent(), phrases: ["Polish text with \(.applicationName)"],
                    shortTitle: "Polish Text", systemImageName: "text.badge.checkmark")
        AppShortcut(intent: RewriteTextIntent(), phrases: ["Rewrite text with \(.applicationName)"],
                    shortTitle: "Rewrite Text", systemImageName: "wand.and.sparkles")
    }
}
