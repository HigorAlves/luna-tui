import Testing
@testable import Luna
import LunaCore
import LunaDesign

/// Rewrite starts in the tone the app calls for, translates to the language the
/// user needs, and never keeps a version that adds something they didn't write.
struct RewriteTests {

    @Test func toneByApp() {
        #expect(ToneDefaults.tone(forApp: "com.apple.mail", overrides: [:]) == .professional)
        #expect(ToneDefaults.tone(forApp: "com.tinyspeck.slackmacgap", overrides: [:]) == .friendlier)
        #expect(ToneDefaults.tone(forApp: "com.example.x", overrides: [:]) == .clearer)
        #expect(ToneDefaults.tone(forApp: nil, overrides: [:]) == .clearer)
        #expect(ToneDefaults.tone(forApp: "com.apple.mail", overrides: ["com.apple.mail": .shorter]) == .shorter)
    }

    @Test func translateTarget() {
        #expect(TranslateTarget.pick(textLanguage: "pt", preferred: ["pt-BR", "en-US"]) == "en")
        #expect(TranslateTarget.pick(textLanguage: "en", preferred: ["en-US", "pt-BR"]) == "pt")
        #expect(TranslateTarget.pick(textLanguage: "en", preferred: ["en-GB"]) == nil)
        #expect(TranslateTarget.pick(textLanguage: nil, preferred: ["pt-BR"]) == nil)
    }

    @Test func aFaithfulRewriteAddsNothing() {
        let o = "we cant do friday, the API isnt ready, maybe next week?"
        #expect(FactGuard.addedFacts(original: o,
                                     rewrite: "Unfortunately, Friday won't work for us: the API isn't ready yet. Could we look at next week instead?").isEmpty)
    }

    @Test func anAddedDayNameOrNumberIsCaught() {
        let o = "we cant do friday, the API isnt ready, maybe next week?"
        #expect(FactGuard.addedFacts(original: o, rewrite: "Friday won't work. I'll confirm by Wednesday.") == ["wednesday"])
        #expect(FactGuard.addedFacts(original: o, rewrite: "Friday won't work, Sam says.").contains("sam"))
        #expect(FactGuard.addedFacts(original: o, rewrite: "Friday won't work; 3 tests fail.") == ["3"])
        #expect(FactGuard.addedFacts(original: o, rewrite: "See https://example.com for Friday.") == ["https://example.com"])
    }

    @Test func translationsSkipTheDayNames() {
        let o = "não dá na sexta, a API não está pronta"
        #expect(FactGuard.addedFacts(original: o, rewrite: "Friday doesn't work, the API isn't ready", dates: false).isEmpty)
    }
}
