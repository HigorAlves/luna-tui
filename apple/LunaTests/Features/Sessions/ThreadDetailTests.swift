import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// How much of the thread shows: Summary (your prompts, the final replies, the markers; work on
/// one line), Normal (as it always was), Detailed (every tool row and every thought open).
struct ThreadDetailTests {
    @Test func summaryKeepsPromptsFinalRepliesAndMarkers() {
        let s = ThreadDetail.Level.summary
        #expect(ThreadDetail.keeps(.user, isFinal: false, s))
        #expect(ThreadDetail.keeps(.assistant, isFinal: true, s))
        #expect(!ThreadDetail.keeps(.assistant, isFinal: false, s), "a note before the answer goes")
        #expect(ThreadDetail.keeps(.marker, isFinal: false, s))
        #expect(!ThreadDetail.keeps(.thought, isFinal: false, s))
        #expect(!ThreadDetail.keeps(.tool, isFinal: false, s), "work folds to its one line")
        #expect(ThreadDetail.workOpen(s, running: true) == false, "even while it runs")
    }

    @Test func normalIsTheThreadAsItWas() {
        let n = ThreadDetail.Level.normal
        for role in [AgentMessage.Role.user, .assistant, .tool, .thought, .marker] {
            #expect(ThreadDetail.keeps(role, isFinal: false, n))
        }
        #expect(ThreadDetail.workOpen(n, running: true) && !ThreadDetail.workOpen(n, running: false))
        #expect(ThreadDetail.toolsOpen(n) == nil && ThreadDetail.thoughtsOpen(n) == nil, "left to your click")
    }

    @Test func detailedOpensEveryToolRowAndThought() {
        let d = ThreadDetail.Level.detailed
        #expect(ThreadDetail.workOpen(d, running: false))
        #expect(ThreadDetail.toolsOpen(d) == true)
        #expect(ThreadDetail.thoughtsOpen(d) == true)
        #expect(ThreadDetail.keeps(.thought, isFinal: false, d))
    }

    @Test func controlCommandOneToThreePickTheLevel() {
        #expect(ThreadDetail.level(forKey: "1", controlCommand: true) == .summary)
        #expect(ThreadDetail.level(forKey: "2", controlCommand: true) == .normal)
        #expect(ThreadDetail.level(forKey: "3", controlCommand: true) == .detailed)
        #expect(ThreadDetail.level(forKey: "1", controlCommand: false) == nil, "a plain 1 is typing, ⌘1 the window's Board")
        #expect(ThreadDetail.level(forKey: "4", controlCommand: true) == nil)
        #expect(ThreadDetail.Level.allCases.map(\.label) == ["Summary", "Normal", "Detailed"])
    }

    @Test func aMarkerRowSaysItsWordsAndTime() {
        var m = AgentMessage(marker: .stopped)
        m.sentAt = nil
        #expect(ThreadDetail.markerLine(m) == "You stopped the turn")
        #expect(ThreadDetail.markerSymbol(.stopped) == "stop.circle")
        #expect(ThreadDetail.markerSymbol(nil) == "minus")
    }
}
