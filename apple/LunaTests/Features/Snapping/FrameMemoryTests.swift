import Testing
import Foundation
import CoreGraphics
@testable import Luna
import LunaCore
import LunaDesign

/// Restore goes back to before the first snap; undo goes back one move. The
/// two are kept apart so neither changes what the other means.
@MainActor
@Suite
struct FrameMemoryTests {

    private func rect(_ n: Int) -> CGRect { CGRect(x: n, y: n, width: 100, height: 100) }

    // MARK: - Restore, unchanged

    @Test func theFirstFrameWinsSoRestoreMeansOriginal() {
        let m = FrameMemory()
        let first = CGRect(x: 1, y: 2, width: 3, height: 4)
        m.remember(first, for: .app(7))
        m.remember(CGRect(x: 9, y: 9, width: 9, height: 9), for: .app(7))
        #expect(m.restore(for: .app(7)) == first)
    }

    @Test func restoringClearsTheMemorySoTheNextSnapRecordsAfresh() {
        let m = FrameMemory()
        m.remember(CGRect(x: 1, y: 1, width: 1, height: 1), for: .app(7))
        _ = m.restore(for: .app(7))
        #expect(m.hasOriginal(for: .app(7)) == false)
        #expect(m.restore(for: .app(7)) == nil)

        let second = CGRect(x: 5, y: 5, width: 5, height: 5)
        m.remember(second, for: .app(7))
        #expect(m.restore(for: .app(7)) == second)
    }

    @Test func forgettingOneWindowLeavesTheOthers() {
        let m = FrameMemory()
        m.remember(.zero, for: .app(1))
        m.remember(.zero, for: .app(2))
        m.forget(.app(1))
        #expect(m.hasOriginal(for: .app(1)) == false)
        #expect(m.hasOriginal(for: .app(2)))
        #expect(m.count == 1)
    }

    // MARK: - Undo

    @Test func undoReturnsTheLastFrameFirst() {
        let m = FrameMemory()
        m.pushUndo(rect(1), for: .app(7))
        m.pushUndo(rect(2), for: .app(7))
        #expect(m.popUndo(for: .app(7)) == rect(2))
        #expect(m.popUndo(for: .app(7)) == rect(1))
        #expect(m.popUndo(for: .app(7)) == nil)
    }

    @Test func eachWindowHasItsOwnHistory() {
        let m = FrameMemory()
        m.pushUndo(rect(1), for: .app(7))
        m.pushUndo(rect(2), for: .app(8))
        #expect(m.popUndo(for: .app(7)) == rect(1))
        #expect(m.popUndo(for: .app(8)) == rect(2))
    }

    @Test func historyKeepsTheLastTwentyMoves() {
        let m = FrameMemory()
        for n in 1...25 { m.pushUndo(rect(n), for: .app(7)) }
        var popped: [CGRect] = []
        while let r = m.popUndo(for: .app(7)) { popped.append(r) }
        #expect(popped.count == 20)
        #expect(popped.first == rect(25))
        #expect(popped.last == rect(6), "the oldest five went")
    }

    @Test func undoAndRestoreDoNotTouchEachOther() {
        let m = FrameMemory()
        m.remember(rect(1), for: .app(7))
        m.pushUndo(rect(1), for: .app(7))
        m.pushUndo(rect(2), for: .app(7))
        #expect(m.popUndo(for: .app(7)) == rect(2))
        #expect(m.hasOriginal(for: .app(7)), "undo leaves restore's frame alone")
        #expect(m.restore(for: .app(7)) == rect(1))
        #expect(m.popUndo(for: .app(7)) == rect(1), "restore leaves the history alone")
    }

    /// Two windows of one app, told apart by the window server's numbers.
    @Test func twoWindowsOfOneAppKeepTheirOwnMemory() {
        let m = FrameMemory()
        m.remember(rect(1), for: .window(101))
        m.remember(rect(2), for: .window(102))
        m.pushUndo(rect(3), for: .window(101))
        #expect(m.restore(for: .window(102)) == rect(2))
        #expect(m.restore(for: .window(101)) == rect(1))
        #expect(m.popUndo(for: .window(102)) == nil)
        #expect(m.popUndo(for: .window(101)) == rect(3))
    }

    @Test func aWindowIsKeptByItsNumberAndByItsAppWithoutOne() {
        #expect(DraggedWindow(id: 7, frame: .zero, windowID: 101).key == .window(101))
        #expect(DraggedWindow(id: 7, frame: .zero).key == .app(7))
        #expect(DraggedWindow(id: 7, frame: .zero, windowID: kCGNullWindowID).key == .app(7),
                "the null window is no window")
    }

    @Test func forgettingAWindowDropsItsHistoryToo() {
        let m = FrameMemory()
        m.pushUndo(rect(1), for: .app(7))
        m.forget(.app(7))
        #expect(m.popUndo(for: .app(7)) == nil)
        m.pushUndo(rect(1), for: .app(8))
        m.forgetAll()
        #expect(m.popUndo(for: .app(8)) == nil)
    }
}
