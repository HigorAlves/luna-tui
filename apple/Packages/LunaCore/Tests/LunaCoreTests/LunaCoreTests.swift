import Foundation
import Testing
@testable import LunaCore

@Suite struct JSONValueTests {
    @Test func everyShapeRoundTrips() throws {
        let text = #"{"a":[1,2.5,"x",null,true],"b":{"c":false}}"#
        let value = try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
        #expect(value["a"] == .array([.number(1), .number(2.5), .string("x"), .null, .bool(true)]))
        #expect(value["b"]?["c"] == .bool(false))
        let back = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(value))
        #expect(back == value)
    }

    @Test func aWholeNumberGoesBackWithoutADecimalPoint() throws {
        let data = try JSONEncoder().encode(JSONValue.number(3))
        #expect(String(decoding: data, as: UTF8.self) == "3")
    }

    @Test func accessorsAnswerOnlyTheirOwnShape() {
        #expect(JSONValue.string("x").string == "x")
        #expect(JSONValue.number(1).string == nil)
        #expect(JSONValue.number(4).int == 4)
        #expect(JSONValue.bool(true).bool == true)
        #expect(JSONValue.array([1]).array == [.number(1)])
        #expect(JSONValue.string("x")["field"] == nil)
    }

    @Test func aTextBlockHasTheMessagesShape() {
        #expect(JSONValue.text("hi") == ["type": "text", "text": "hi"])
    }

    @Test func anyIsWrappedDeeply() {
        let value = JSONValue(any: ["k": [1, "two"], "n": NSNull()] as [String: Any])
        #expect(value["k"]?.array?.count == 2)
        #expect(value["n"] == .null)
    }
}

@Suite struct JSONSpansTests {
    private func cut(_ text: String, removing keys: Set<String>) throws -> String {
        let bytes = Array(text.utf8)
        guard case .object(let range, let members) = try JSONSpans.parse(bytes) else { Issue.record("not an object"); return "" }
        let removed = Set(members.indices.filter { keys.contains(members[$0].key) })
        let cuts = JSONSpans.cuts(container: range, items: members.map(\.range), removed: removed)
        return String(decoding: JSONSpans.cutting(bytes, cuts), as: UTF8.self)
    }

    @Test func cuttingAMemberKeepsEveryOtherByte() throws {
        let text = "{\n  \"z\": \"a\\/b\",\n  \"drop\": [1, 2],\n  \"a\":   {\"k\": 1}\n}"
        #expect(try cut(text, removing: ["drop"]) == "{\n  \"z\": \"a\\/b\",\n  \"a\":   {\"k\": 1}\n}")
    }

    @Test func cuttingTheLastMemberTakesItsCommaToo() throws {
        #expect(try cut(#"{"a": 1, "b": 2}"#, removing: ["b"]) == #"{"a": 1}"#)
    }

    @Test func cuttingEverythingLeavesAnEmptyContainer() throws {
        #expect(try cut(#"{"a": 1, "b": 2}"#, removing: ["a", "b"]) == "{}")
    }

    @Test func nothingRemovedMeansNoCuts() throws {
        let text = #"{"a": 1}"#
        #expect(try cut(text, removing: []) == text)
    }

    @Test func malformedTextIsRefused() {
        #expect(throws: JSONSpans.Malformed.self) { try JSONSpans.parse(Array(#"{"a": 1"#.utf8)) }
        #expect(throws: JSONSpans.Malformed.self) { try JSONSpans.parse(Array(#"{"a": 1} x"#.utf8)) }
    }

    @Test func membersCarryTheirKeysAndPositions() throws {
        let bytes = Array(#"{"a": [1, 2], "b": "x"}"#.utf8)
        guard case .object(_, let members) = try JSONSpans.parse(bytes) else { Issue.record("not an object"); return }
        #expect(members.map(\.key) == ["a", "b"])
        #expect(String(decoding: bytes[members[0].range], as: UTF8.self) == #""a": [1, 2]"#)
    }
}

@Suite struct KeychainStoreTests {
    @Test func aMemoryStoreServesAndForgets() {
        let store = KeychainStore(persists: false, keys: ["a"])
        #expect(store.get("a") == nil)
        store.set("a", value: "1")
        #expect(store.get("a") == "1")
        store.remove("a")
        #expect(store.get("a") == nil)
    }

    @Test func aSeededStoreAnswersWhatItWasGiven() {
        let store = KeychainStore(memory: ["token": "secret"])
        #expect(store.get("token") == "secret")
        #expect(store.get("other") == nil)
    }
}
