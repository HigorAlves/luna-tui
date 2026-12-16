import Testing
import CoreGraphics
@testable import Luna
import LunaCore
import LunaDesign

/// The polish card opens under the selection, or under the pointer, and never
/// leaves the screen it opened on. AppKit's y-up space throughout.
struct CardPlacementTests {
    let main = DesktopSpace.Screen(frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
                                   visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 944))
    let right = DesktopSpace.Screen(frame: CGRect(x: 1512, y: 0, width: 1920, height: 1080),
                                    visibleFrame: CGRect(x: 1512, y: 0, width: 1920, height: 1055))
    let size = CGSize(width: 390, height: 300)

    @Test func underTheSelectionAlignedWithItsFirstWord() {
        let o = CardPlacement.origin(for: size, anchor: .selection(CGRect(x: 200, y: 600, width: 300, height: 18)), screens: [main])
        #expect(o == CGPoint(x: 200, y: 292))
    }

    @Test func aboveTheSelectionWhenThereIsNoRoomBelow() {
        let o = CardPlacement.origin(for: size, anchor: .selection(CGRect(x: 200, y: 100, width: 300, height: 18)), screens: [main])
        #expect(o == CGPoint(x: 200, y: 126))
    }

    @Test func underAndRightOfThePointer() {
        let o = CardPlacement.origin(for: size, anchor: .pointer(CGPoint(x: 400, y: 700)), screens: [main])
        #expect(o == CGPoint(x: 412, y: 384))
    }

    @Test func leftOfThePointerAtTheRightEdge() {
        let o = CardPlacement.origin(for: size, anchor: .pointer(CGPoint(x: 1450, y: 700)), screens: [main])
        #expect(o.x == 1048)
    }

    @Test func aboveThePointerAtTheBottom() {
        let o = CardPlacement.origin(for: size, anchor: .pointer(CGPoint(x: 400, y: 120)), screens: [main])
        #expect(o.y == 136)
    }

    @Test func staysOnTheScreenThatHoldsThePointer() {
        let o = CardPlacement.origin(for: size, anchor: .pointer(CGPoint(x: 3400, y: 40)), screens: [main, right])
        #expect(o.x >= right.visibleFrame.minX)
        #expect(o.x + size.width <= right.visibleFrame.maxX - 8)
        #expect(o.y >= right.visibleFrame.minY + 8)
    }

    @Test func neverOverTheMenuBar() {
        let o = CardPlacement.origin(for: size, anchor: .selection(CGRect(x: 10, y: 930, width: 200, height: 14)), screens: [main])
        #expect(o.y + size.height <= main.visibleFrame.maxY - 8)
        #expect(o.x >= 8)
    }
}
