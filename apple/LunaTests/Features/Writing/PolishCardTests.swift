import Testing
import Foundation
import AppKit
import SwiftUI
@testable import Luna
import LunaCore
import LunaDesign

/// The card's keys, and its picture of the text: what goes, struck; what
/// comes, marked; a dropped fix leaves the words as they were.
struct PolishCardTests {

    // MARK: - Keys

    @Test func fixesModeKeys() {
        let k = { (code: UInt16, mods: NSEvent.ModifierFlags) in PolishKey.from(keyCode: code, modifiers: mods, rewriting: false) }
        #expect(k(36, []) == .replace)
        #expect(k(76, []) == .replace)
        #expect(k(36, .command) == .pasteHere)
        #expect(k(126, []) == .up)
        #expect(k(125, []) == .down)
        #expect(k(51, []) == .toggle)
        #expect(k(48, []) == .switchMode)
        #expect(k(8, .command) == .copy)
        #expect(k(53, []) == .close)
        #expect(k(18, []) == nil)        // digits pick a tone only while rewriting
        #expect(k(8, []) == nil)         // a plain C is nothing
    }

    @Test func rewriteModeKeys() {
        let k = { (code: UInt16) in PolishKey.from(keyCode: code, modifiers: [], rewriting: true) }
        #expect(k(18) == .tone(0))
        #expect(k(19) == .tone(1))
        #expect(k(20) == .tone(2))
        #expect(k(21) == .tone(3))
        #expect(k(23) == .tone(4))
        #expect(k(22) == .tone(5))
        #expect(k(123) == .previousVersion)
        #expect(k(124) == .nextVersion)
        #expect(k(15) == .anotherVersion)
        #expect(k(51) == nil)            // nothing to drop in a rewrite
        #expect(k(36) == .replace)
    }

    // MARK: - The text's picture

    private let text = "it should of been in yesterdays build"

    private func fixes() -> [Fix] {
        [Fix(range: NSRange(location: 10, length: 2), original: "of", replacement: "have", kind: .grammar,
             why: "", rule: "", source: .model),
         Fix(range: NSRange(location: 21, length: 10), original: "yesterdays", replacement: "yesterday's", kind: .spelling,
             why: "", rule: "", source: .checker)]
    }

    @Test func onFixesShowWhatGoesAndWhatComes() {
        let picture = DiffText.runs(text, fixes: fixes())
        #expect(picture.map(\.text) == ["it should ", "of", "have", " been in ", "yesterdays", "yesterday's", " build"])
        #expect(picture.map(\.role) == [.plain, .removed, .inserted, .plain, .removed, .inserted, .plain])
    }

    @Test func aDroppedFixLeavesTheWords() {
        var f = fixes()
        f[0].isOn = false
        let picture = DiffText.runs(text, fixes: f)
        #expect(picture.map(\.text).joined() == "it should of been in yesterdaysyesterday's build")
        #expect(picture.filter { $0.role == .removed }.map(\.text) == ["yesterdays"])
    }

    @Test func theAttributedStringStrikesTheRemovedWords() {
        let attributed = DiffText.attributed(text, fixes: fixes(), removed: .red, inserted: .green, insertedWash: .clear)
        let struck = attributed.runs.filter { $0.strikethroughStyle != nil }.map { String(attributed[$0.range].characters) }
        #expect(struck == ["of", "yesterdays"])
    }
}
