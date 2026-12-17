import Foundation
import Testing
@testable import LunaCore

extension JSONSpansTests {
    @Test func arrayCutsTakeTheirCommasAndLeaveTheRestReadable() throws {
        let text = Array("[1, 2, 3, 4]".utf8)
        guard case .array(let r, let items) = try JSONSpans.parse(text) else { Issue.record("not an array"); return }
        func cut(_ removed: Set<Int>) -> String {
            String(decoding: JSONSpans.cutting(text, JSONSpans.cuts(container: r, items: items.map(\.range), removed: removed)), as: UTF8.self)
        }
        #expect(cut([0]) == "[2, 3, 4]")
        #expect(cut([1, 2]) == "[1, 4]")
        #expect(cut([2, 3]) == "[1, 2]")
        #expect(cut([0, 3]) == "[2, 3]")
        #expect(cut([0, 1, 2, 3]) == "[]")
        #expect(cut([]) == "[1, 2, 3, 4]")
    }
}
