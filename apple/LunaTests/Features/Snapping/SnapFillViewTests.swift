import Testing
import LunaDesign
import SwiftUI
import AppKit
@testable import Luna
import LunaCore
@testable import BuddyEngine

/// Fill the rest in the island: drawn on the palette's origin with its own
/// header in the tabs' place, its chips sharing one row under it.
@MainActor
@Suite
struct SnapFillViewTests {

    @Test func fillDrawsItsOwnHeaderOnThePalettesOrigin() {
        #expect(IslandViewStack.fills.contains(.snapFill), "placed from constants, like the palette")
        #expect(!IslandContentView.showsHeader(.snapFill), "its header takes the tabs' place")
        #expect(IslandConst.viewLayouts[.snapFill]?.height == IslandConst.glance)
    }

    /// The row runs from where content starts to inside the island's right
    /// edge, chips alike and the same gap apart.
    @Test func theChipsShareTheRow() {
        let four = (0..<4).map { SnapFillView.chipRect($0, of: 4) }
        #expect(four.first?.minX == IslandConst.contentLeading)
        #expect(four.last!.maxX < IslandConst.expandedWidth)
        #expect(Set(four.map(\.minY)).count == 1 && Set(four.map(\.height)).count == 1, "one row")
        #expect(Set(four.map { $0.width.rounded() }).count == 1, "chips alike")
        let gaps = zip(four, four.dropFirst()).map { $1.minX - $0.maxX }
        #expect(gaps.allSatisfy { $0 > 0 && abs($0 - gaps[0]) < 0.001 }, "equal gaps: \(gaps)")
        let two = (0..<2).map { SnapFillView.chipRect($0, of: 2) }
        #expect(two[0].width == two[1].width && two[0].width > four[0].width, "fewer chips are wider")
        #expect(abs(two.last!.maxX - four.last!.maxX) < 0.001, "the row ends where it ended")
        #expect(four.allSatisfy { $0.maxY < IslandConst.glance }, "inside the glance island")
    }

    @Test func theCheckIsASymbolNotText() {
        let offer = FillController.Offer(
            window: DraggedWindow(id: 1, frame: .zero), screen: 0, placed: "Left Two Thirds",
            gap: .init(frame: GridFrame(col: 16, row: 0, cols: 8, rows: 12),
                       rect: CGRect(x: 1008, y: 38, width: 504, height: 944), name: "the right third"),
            later: [], candidates: [])
        #expect(SnapFillView.header(offer).title == "Left Two Thirds")
    }
}

/// Fill the rest drawn on the island's black, read back pixel by pixel.
@MainActor
@Suite(.tags(.heavy))
struct SnapFillColourTests {
    /// The pointer on the second chip: it washes in the buddy's island
    /// colour, the first stays grey, and the title's check is the same colour.
    @Test func theCheckAndTheHoveredChipAreTheBuddysColour() throws {
        let id = BuddyID.ember
        let theme = BuddyTheme.of(id, overrides: [:])
        let fill = offered(["com.apple.Safari", "com.apple.Terminal", "com.apple.Notes"])
        fill.hover(1, true)
        let picture = try IslandPicture(SnapFillView(fill: fill, accent: SnapAccent(theme), icon: { _ in nil })
            .frame(width: IslandConst.expandedWidth - 2 * SnapIslandView.origin.x,
                   height: IslandConst.glance - IslandContentView.chrome)
            .offset(x: SnapIslandView.origin.x, y: SnapIslandView.origin.y), height: IslandConst.glance)
        // Low on the chip's right, clear of its icon, digit and name.
        func floor(_ chip: CGRect) -> CGPoint { CGPoint(x: chip.maxX - 0.2 * chip.width, y: chip.maxY - 6) }
        let hovered = picture.rgb(floor(SnapFillView.chipRect(1, of: 3)))
        #expect(SnapPaletteColourTests.near(hovered, theme.island, alpha: 0.22), "\(id): its wash, got \(hovered)")
        let still = picture.rgb(floor(SnapFillView.chipRect(0, of: 3)))
        #expect(abs(still.r - still.g) < 4 && abs(still.g - still.b) < 4, "the chip not hovered stays grey, got \(still)")
        // The check: the first glyph of the title's line.
        let head = SnapFillView.headerRect
        let check = CGRect(x: head.minX, y: head.minY, width: 16, height: head.height / 2 + 2)
        #expect(picture.count(in: check) { SnapPaletteColourTests.near($0, theme.island, alpha: 1) } > 6, "\(id): the check")
        #expect(picture.count { SnapPaletteColourTests.isOldBlue($0) } == 0, "no old blue anywhere")
    }

    /// Fill the rest after a window went to the left two thirds of a 14-inch
    /// MacBook Pro, with `bundles`' windows to offer for the right third.
    private func offered(_ bundles: [String]) -> FillController {
        let usable = CGRect(x: 0, y: 38, width: 1512, height: 944)
        let controller = SnapController(mover: { _, t in .success(t) }, displays: { [usable] })
        let listed = bundles.enumerated().map { i, bundle in
            CandidateWindow(pid: pid_t(100 + i), windowID: CGWindowID(1000 + i), bundleId: bundle,
                            ownerName: String(bundle.split(separator: ".").last ?? ""),
                            bounds: CGRect(x: 300 + i * 40, y: 200, width: 700, height: 500), layer: 0)
        }
        let fill = FillController(
            candidates: { listed },
            displays: { [usable] },
            rect: { frame, window, screen in controller.rect(for: frame, of: window, display: screen) },
            apply: { rect, window in controller.apply(rect: rect, to: window) },
            island: .init(open: {}, close: {}, takeKeys: { _, _ in 1 }, releaseKeys: { _ in }),
            footprint: { _ in })
        fill.offer(after: DraggedWindow(id: 1, frame: CGRect(x: 0, y: 38, width: 1008, height: 944), windowID: 1),
                   frame: GridFrame(col: 0, row: 0, cols: 16, rows: 12), screen: 0, keyed: true)
        return fill
    }
}
