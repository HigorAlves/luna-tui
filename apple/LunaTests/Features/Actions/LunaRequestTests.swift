import Testing
import FoundationModels
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

struct LunaRequestTests {
    @Test func zonesAreTheEighteenGridSizes() {
        #expect(LunaRequest.Zone.allCases.map(\.command) == SnapCommand.ID.allCases.filter(\.isGridMove))
        #expect(LunaRequest.Zone.allCases.count == 18)
    }

    @Test func decodesWithoutAModel() throws {
        let r = try LunaRequest(GeneratedContent(json: #"{"intent":"snap","app":"Safari","zone":"left"}"#))
        #expect(r == LunaRequest(intent: .snap, app: "Safari", zone: .left))
        #expect(r.style == nil && r.desk == nil && r.minutes == nil && r.apps == nil)
    }

    @Test func anAnswerFillsWhatWasOpen() {
        let asked = LunaRequest(intent: .arrange, scope: .thisDisplay)
        let merged = asked.merging(LunaRequest(intent: .question, style: .sideBySide))
        #expect(merged == LunaRequest(intent: .arrange, scope: .thisDisplay, style: .sideBySide))
        #expect(LunaRequest(intent: nil).merging(LunaRequest(intent: .park, apps: ["Slack"])).intent == .park)
    }

    @Test func whatCountsAsAnAction() {
        #expect(!LunaRequest(intent: nil).isAction)
        #expect(!LunaRequest(intent: .question).isAction)
        #expect(!LunaRequest(intent: .forbidden, forbidden: .email).isAction)
        #expect(LunaRequest(intent: .undo).isAction)
    }
}
