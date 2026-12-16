import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// Shortcuts' and Spotlight's "Polish Text": the fixes, applied, with no card.
@MainActor
struct WritingIntentsTests {

    @Test func autoFixAppliesTheCheckerAndTheModel() async {
        let model = WritingServiceTests.FakeModel()
        model.corrections = ["I receive it. It should have been here."]
        let service = WritingService(model: model, bridge: WritingServiceTests.FakeBridge(),
                                     system: WritingServiceTests.FakeSystem(), settings: { WritingSettings() },
                                     preference: { .auto }, privateCloudOn: { true })
        #expect(await service.autoFix("I recieve it. it should of been here.") == "I receive it. It should have been here.")
        #expect(service.session == nil)
    }

    @Test func everyToneHasAnIntentOption() {
        #expect(ToneOption.allCases.map(\.tone) == Tone.allCases)
    }

    @Test func theServiceIsDeclaredForTheServicesMenu() {
        #expect(WritingServicesProvider.message == "polishWithLuna")
        #expect(WritingServicesProvider.instancesRespond(to: NSSelectorFromString("polishWithLuna:userData:error:")))
    }

    @Test func shortcutsNeverTouchTheOpenCard() async {
        let model = WritingServiceTests.FakeModel()
        let service = WritingService(model: model, bridge: WritingServiceTests.FakeBridge(),
                                     system: WritingServiceTests.FakeSystem(), settings: { WritingSettings() },
                                     preference: { .auto }, privateCloudOn: { true })
        service.polish(SourcedText(text: "the card's own text", origin: .selection))
        _ = await service.autoFix("I recieve it.")
        #expect(service.session?.source.text == "the card's own text")
    }
}
