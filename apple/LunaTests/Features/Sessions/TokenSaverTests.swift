import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// PandaCode's token saver (token-saver.ts): prompt text only, folded into
/// a message when it changes, on the first message and every eighth.
struct TokenSaverTests {
    @Test func nothingOnIsNothingSaid() {
        var s = TokenSaver.State()
        #expect(s.context() == "")
        #expect(s.context() == "")
    }

    @Test func turningAPackOnSaysItOnceThenEveryEighth() {
        var s = TokenSaver.State(packs: [.leanCode])
        let first = s.context()
        #expect(first.hasPrefix("\n\nResponse style (Luna token saver, applies to this whole thread until changed; reader pays per token):"))
        #expect(first.contains("Write the least code that fully solves the task."))
        for _ in 1..<TokenSaver.remindEvery { #expect(s.context() == "") }
        #expect(!s.context().isEmpty, "restated after eight messages")
    }

    @Test func turningAllOffIsSaidOnce() {
        var s = TokenSaver.State(packs: [.quietTools])
        _ = s.context()
        s.packs = []
        #expect(s.context().contains("off. Answer in your normal style again."))
        #expect(s.context() == "")
    }

    @Test func cavemanHasItsLevelsAndItsExceptions() {
        let full = TokenSaver.guidance([.caveman], level: .full)
        #expect(full.contains("Respond like smart caveman.") && full.contains("Use plain full sentences for security warnings"))
        #expect(TokenSaver.guidance([.caveman], level: .lite).contains("Answer first. No greeting"))
        #expect(TokenSaver.guidance([.caveman], level: .ultra).contains("Telegraphic."))
    }

    @Test func thereIsNoRTKPack() {
        #expect(TokenSaver.Pack.allCases == [.caveman, .leanCode, .quietTools], "it relied on an outside tool")
    }

    @Test func theEstimateCompounds() {
        #expect(TokenSaver.estimate([], level: .full) == 0)
        #expect(TokenSaver.estimate([.caveman], level: .full) == 25)
        #expect(TokenSaver.estimate([.caveman, .leanCode], level: .full) == 34)
    }
}
