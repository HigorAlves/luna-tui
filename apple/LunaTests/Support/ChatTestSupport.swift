import Testing
import LunaCore
import Foundation
@testable import Luna
import LunaDesign

/// What a fake service's wire answers, shared by the chat tools' tests (Teams').
enum WireAnswer {
    case json(JSONValue, status: Int = 200, headers: [String: String] = [:])
    case text(String, status: Int, headers: [String: String] = [:])
    case drop(URLError.Code)
}

/// A sorter that answers what the test says, and counts its calls.
final class FakeSorter: ChatSorting, @unchecked Sendable {
    private let lock = NSLock()
    private var calls_: [[ChatSortInput]] = []
    var calls: [[ChatSortInput]] { lock.withLock { calls_ } }
    let verdict: @Sendable (ChatSortInput) -> ChatSortVerdict?

    init(_ verdict: @escaping @Sendable (ChatSortInput) -> ChatSortVerdict?) { self.verdict = verdict }

    func sort(_ items: [ChatSortInput], me: String) async throws -> [String: ChatSortVerdict] {
        lock.withLock { calls_.append(items) }
        var out: [String: ChatSortVerdict] = [:]
        for i in items { if let v = verdict(i) { out[i.id] = v } }
        return out
    }
}

@MainActor
final class NoticeBox {
    var said: [[ChatNotice]] = []
}

@MainActor
final class LogBox {
    var lines: [String] = []
}

@MainActor
final class TestClock {
    var now: Date
    init(_ now: Date) { self.now = now }
}

/// The calendar the chat tools' tests read the day by.
enum ChatTestCalendar {
    static var utc: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }
}
