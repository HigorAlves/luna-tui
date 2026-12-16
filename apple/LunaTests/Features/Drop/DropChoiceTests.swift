import Testing
import CoreGraphics
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// What can happen to a dropped file: one list for the canvas and the
/// SwiftUI fallback, which used to disagree (docs/design/island/island-redesign.html, "Drop").
@Suite
struct DropChoiceTests {

    @Test func aRunningSessionComesFirst() {
        let options = DropChoice.options(session: "luna", buddy: .wisp)
        #expect(options == [.sendTo("luna"), .ask(BuddyID.wisp.displayName), .email])
        #expect(options.map(\.label) == ["Send to luna", "Ask \(BuddyID.wisp.displayName) about it", "Email it"])
    }

    @Test func withoutASessionAskingLeads() {
        #expect(DropChoice.options(session: nil, buddy: .luna) == [.ask("Luna"), .email])
    }

    /// The canvas draws the pills and lays invisible buttons over them, so
    /// both must come from the same rectangles.
    @Test func thePillsSitInARowInsideTheCard() {
        let rects = DropChoice.layout(DropChoice.options(session: "a-long-project-name", buddy: .sprout))
        #expect(rects.count == 3)
        #expect(rects.first?.minX == 114)
        for (a, b) in zip(rects, rects.dropFirst()) { #expect(b.minX >= a.maxX + 8) }
        #expect(rects.allSatisfy { $0.minY == 113 && $0.height == 26 && $0.maxX <= 618 })
    }
}
