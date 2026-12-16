import Testing
import LunaCore
import Foundation
import FoundationModels
@testable import Luna
import LunaDesign
@testable import BuddyEngine

@MainActor
struct RequestModelTests {
    let vocabulary = RequestVocabulary(apps: ["Safari", "Xcode"], desks: ["Writing"])

    // MARK: - Apple's model

    @Test func theSchemaNamesOnlyWhatIsThere() throws {
        let schema = try AppleRequestModel.schema(for: vocabulary)
        let text = schema.debugDescription
        for name in ["Safari", "Xcode", "Writing"] { #expect(text.contains(name)) }
        let empty = try AppleRequestModel.schema(for: RequestVocabulary(apps: [], desks: []))
        #expect(!empty.debugDescription.contains("Safari"))
    }

    @Test func noModelAnswersInTests() async {
        let model = AppleRequestModel()
        await #expect(throws: ChatEngineError.noModelInTests) {
            _ = try await model.understand("put Safari on the left", vocabulary: .init(apps: ["Safari"], desks: []))
        }
        #expect(model.sessionsMade == 0)
    }

    // MARK: - Claude

    @Test func claudeIsToldOnlyTheWordsAndTheNames() throws {
        let body = ClaudeRequestModel.body(for: "put Safari on the left", vocabulary: vocabulary)
        let json = String(decoding: try JSONEncoder().encode(body), as: UTF8.self)
        #expect(json.contains("\"luna_request\""))
        for name in ["Safari", "Xcode", "Writing", "put Safari on the left"] { #expect(json.contains(name)) }
        #expect(!json.contains("title") && !json.contains("frame"))

        #expect(body["tool_choice"] == ["type": "tool", "name": "luna_request"])
        let tools = try #require(body["tools"]?.array)
        #expect(tools.count == 1)
        let properties = try #require(tools[0]["input_schema"]?["properties"])
        #expect(properties["app"]?["enum"] == ["Safari", "Xcode"])
        #expect(properties["apps"]?["items"]?["enum"] == ["Safari", "Xcode"])
        #expect(properties["desk"]?["enum"] == ["Writing"])
        #expect(properties["zone"]?["enum"]?.array?.count == LunaRequest.Zone.allCases.count)
        let messages = try #require(body["messages"]?.array)
        #expect(messages.count == 1 && messages[0]["role"] == "user")
    }

    @Test func noNamesMeansPlainStrings() throws {
        let body = ClaudeRequestModel.body(for: "arrange my windows", vocabulary: .init(apps: [], desks: []))
        let properties = try #require(body["tools"]?.array?.first?["input_schema"]?["properties"])
        #expect(properties["app"]?["type"] == "string" && properties["app"]?["enum"] == nil)
        #expect(properties["desk"]?["type"] == "string" && properties["desk"]?["enum"] == nil)
    }

    @Test func aToolCallBecomesARequestAndNoCallIsAQuestion() throws {
        let call: [JSONValue] = [.object(["type": .string("tool_use"), "name": .string("luna_request"),
                                          "input": .object(["intent": .string("snap"), "app": .string("Safari"), "zone": .string("leftHalf")])])]
        let r = try ClaudeRequestModel.request(from: call)
        #expect(r.intent == .snap && r.app == "Safari")
        #expect(r.zone == nil, "a value outside the enum is left open, not guessed")
        #expect(try ClaudeRequestModel.request(from: [.object(["type": .string("text"), "text": .string("hi")])]).intent == .question)

        let full: [JSONValue] = [["type": "tool_use", "name": "luna_request",
                                  "input": ["intent": "startFocus", "minutes": 50, "desk": "Writing", "apps": ["Slack"]]]]
        #expect(try ClaudeRequestModel.request(from: full)
                == LunaRequest(intent: .startFocus, desk: "Writing", apps: ["Slack"], minutes: 50))
    }

    @Test func claudeIsNeverAskedInTests() async {
        let model = ClaudeRequestModel(key: { "sk-test" })
        await #expect(throws: ChatEngineError.noModelInTests) {
            _ = try await model.understand("put Safari on the left", vocabulary: vocabulary)
        }
        #expect(model.requestsSent == 0)
    }

    // MARK: - Which one

    @Test func eachEngineHasItsUnderstander() {
        #expect(RequestModels.pick(engine: .onDevice) is AppleRequestModel)
        #expect(RequestModels.pick(engine: .privateCloud) is AppleRequestModel)
        #expect(RequestModels.pick(engine: .claude, claudeOnKey: true) is ClaudeRequestModel, "Claude on its key; said here, not read from this Mac's settings")
        #expect(RequestModels.pick(engine: nil) == nil)
        // Actions are Apple's or Claude's API: Codex, or Claude on a subscription, hands them to Apple.
        #expect(RequestModels.pick(engine: .codex, claudeOnKey: true, appleReady: true) is AppleRequestModel)
        #expect(RequestModels.pick(engine: .codex, claudeOnKey: true, appleReady: false) == nil)
        #expect(RequestModels.pick(engine: .claude, claudeOnKey: false, appleReady: true) is AppleRequestModel)
        #expect(RequestModels.pick(engine: .claude, claudeOnKey: false, appleReady: false) == nil)
    }

    @Test func aFakeCanUnderstand() async throws {
        final class Fake: RequestModel {
            func understand(_ utterance: String, vocabulary: RequestVocabulary) async throws -> LunaRequest {
                LunaRequest(intent: .question)
            }
        }
        let model: RequestModel = Fake()
        #expect(try await model.understand("hi", vocabulary: vocabulary).intent == .question)
    }
}
