import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// ⌘S in the box puts the draft aside and clears it; the Stashed chip brings one back. Per session, in memory.
struct DraftStashTests {
    private let a = UUID().uuidString, b = UUID().uuidString

    @Test func stashingKeepsTheTextAndClearsTheBox() {
        var stash = DraftStash()
        let kept = stash.stash("first try", row: a)
        #expect(kept)
        #expect(stash.list(row: a).map(\.text) == ["first try"])
        let blank = stash.stash("   ", row: a)
        #expect(!blank, "a blank box stashes nothing")
        #expect(stash.list(row: a).count == 1)
    }

    @Test func theListIsNewestFirstAndPerSession() {
        var stash = DraftStash()
        _ = stash.stash("one", row: a)
        _ = stash.stash("two", row: a)
        _ = stash.stash("elsewhere", row: b)
        #expect(stash.list(row: a).map(\.text) == ["two", "one"])
        #expect(stash.list(row: b).map(\.text) == ["elsewhere"])
        #expect(stash.list(row: nil).isEmpty)
    }

    @Test func aPickRestoresAndRemovesIt() {
        var stash = DraftStash()
        _ = stash.stash("one", row: a)
        _ = stash.stash("two", row: a)
        let one = stash.list(row: a)[1]
        let back = stash.restore(one.id, row: a, current: "")
        #expect(back == "one")
        #expect(stash.list(row: a).map(\.text) == ["two"])
    }

    @Test func restoringOverWordsStashesThemFirst() {
        var stash = DraftStash()
        _ = stash.stash("old", row: a)
        let old = stash.list(row: a)[0]
        let back = stash.restore(old.id, row: a, current: "typed meanwhile")
        #expect(back == "old")
        #expect(stash.list(row: a).map(\.text) == ["typed meanwhile"], "nothing typed is lost")
    }

    @Test func anUnknownPickDoesNothing() {
        var stash = DraftStash()
        let back = stash.restore(UUID(), row: a, current: "x")
        #expect(back == nil)
    }

    @Test func theChipSaysHowMany() {
        #expect(DraftStash.chip(2) == "Stashed · 2")
    }
}
