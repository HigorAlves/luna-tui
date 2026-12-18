import Testing
import SwiftUI
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// What every buddy must do.
@MainActor
@Suite(.tags(.heavy))
struct BuddyPortTests {

    nonisolated static let ported: [BuddyID] = BuddyID.allCases

    /// How much of the canvas a buddy at rest covers, at least: Memo is a
    /// wire, so far less than the solid ones.
    private func minimumCoverage(_ id: BuddyID) -> Double { id == .memo ? 0.05 : 0.12 }

    @Test(arguments: ported) func itDrawsItsOwnDesign(_ id: BuddyID) {
        #expect(Buddies.design(id).id == id)
    }

    @Test(arguments: ported) func itDrawsAtTheNotchTheIslandAndSettingsSizes(_ id: BuddyID) throws {
        for size: CGFloat in [33, 76, 160] {
            let img = try #require(BuddyRendering.image(id, size: size))
            let c = BuddyRendering.coverage(img)
            #expect(c > minimumCoverage(id) && c < 0.7, "\(id) at \(size)pt covers \(c)")
        }
    }

    @Test(arguments: ported) func everyStateAndCueDraws(_ id: BuddyID) throws {
        for s in BotState.allCases {
            for cue in StateCue.allCases {
                let img = try #require(BuddyRendering.image(id, state: s, cue: cue))
                #expect(BuddyRendering.coverage(img) > minimumCoverage(id) * 0.8, "\(id) \(s) \(cue)")
            }
        }
    }

    @Test(arguments: ported) func everyEmotePlaysAndDraws(_ id: BuddyID) throws {
        let d = Buddies.design(id)
        for emote in BotEmote.shared + d.signatureEmotes {
            let e = BuddyRendering.engine(id)
            e.triggerEmote(emote, silent: true)
            #expect(e.emoteNow?.emote == emote, "\(id) plays \(emote)")
            for _ in 0..<40 { e.update(dt: 1.0 / 60) }
            let img = try #require(BuddyRendering.image(of: e))
            #expect(BuddyRendering.coverage(img) > minimumCoverage(id) * 0.6, "\(id) \(emote) mid-way")
        }
        for other in BotEmote.allCases where !other.isShared && !d.signatureEmotes.contains(other) {
            let e = BuddyRendering.engine(id)
            e.triggerEmote(other, silent: true)
            #expect(e.emoteNow == nil, "\(id) does not play \(other)")
        }
    }

    @Test(arguments: ported) func itsPaletteIsComplete(_ id: BuddyID) {
        let p = Buddies.design(id).palette
        #expect(!p.isEmpty)
        #expect(Set(p.map(\.key)).count == p.count, "no duplicate keys")
        for entry in p { #expect(entry.hex.count == 7 && entry.hex.hasPrefix("#") && UInt64(entry.hex.dropFirst(), radix: 16) != nil, "\(id).\(entry.key)") }
    }

    @Test(arguments: ported) func itsSilhouetteCoversTheBody(_ id: BuddyID) throws {
        let e = BuddyRendering.engine(id)
        let (frame, _) = try #require(e.buddyFrame(size: CGSize(width: 160, height: 160), at: CACurrentMediaTime()))
        let body = frame.geometry.path.boundingRect, sil = Buddies.design(id).silhouette(frame).boundingRect
        #expect(sil.insetBy(dx: -0.5, dy: -0.5).contains(body), "\(id)")
    }

    // MARK: Parts the ring must go round

    private func silhouetteAndBody(_ id: BuddyID) throws -> (CGRect, CGRect, CGFloat) {
        let e = BuddyRendering.engine(id)
        let (frame, _) = try #require(e.buddyFrame(size: CGSize(width: 160, height: 160), at: CACurrentMediaTime()))
        return (Buddies.design(id).silhouette(frame).boundingRect, frame.geometry.path.boundingRect, frame.R)
    }

    @Test func buddysRingGoesRoundItsAntenna() throws {
        let (sil, body, R) = try silhouetteAndBody(.chip)
        #expect(sil.minY < body.minY - R * 0.25)
    }

    @Test func misosRingGoesRoundItsEars() throws {
        let (sil, body, R) = try silhouetteAndBody(.miso)
        #expect(sil.minY < body.minY - R * 0.2)
    }

    @Test func wispsRingGoesRoundItsArms() throws {
        let (sil, body, R) = try silhouetteAndBody(.wisp)
        #expect(sil.minX < body.minX - R * 0.1 && sil.maxX > body.maxX + R * 0.1)
    }

    @Test func solsRingGoesRoundItsRays() throws {
        let (sil, body, R) = try silhouetteAndBody(.sol)
        #expect(sil.width > body.width + R * 0.6)
    }

    @Test func hootsRingGoesRoundItsTufts() throws {
        let (sil, body, R) = try silhouetteAndBody(.hoot)
        #expect(sil.minY < body.minY - R * 0.15)
    }

    @Test func sproutsRingGoesRoundItsArmsAndPot() throws {
        let (sil, body, R) = try silhouetteAndBody(.sprout)
        #expect(sil.maxY > body.maxY + R * 0.2 && sil.width > body.width + R * 0.4)
    }

    @Test func kaisRingGoesRoundHisWig() throws {
        let (sil, body, R) = try silhouetteAndBody(.kai)
        #expect(sil.minY < body.minY - R * 0.15 && sil.width > body.width + R * 0.2)
    }

    @Test func memosRingWrapsTheWholeClipNotItsLoops() throws {
        let e = BuddyRendering.engine(.memo)
        let (frame, _) = try #require(e.buddyFrame(size: CGSize(width: 160, height: 160), at: CACurrentMediaTime()))
        let sil = Buddies.design(.memo).silhouette(frame)
        #expect(sil.contains(CGPoint(x: 0, y: frame.R * 0.3)), "the inside of the loops is part of the clip")
    }

    @Test func pixelsRingGoesRoundItsStand() throws {
        let (sil, body, R) = try silhouetteAndBody(.pixel)
        #expect(sil.maxY > body.maxY + R * 0.15)
    }
}
