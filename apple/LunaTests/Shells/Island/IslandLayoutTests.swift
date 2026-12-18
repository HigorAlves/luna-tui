import Testing
import LunaDesign
import Foundation
@testable import Luna
import LunaCore
@testable import BuddyEngine

/// `islandSize` and `botPosition` both force-unwrap
/// `IslandConst.viewLayouts[view]!`, so a view added without a layout entry is
/// not a layout glitch — it is a crash the moment that tab is opened. Nothing
/// pinned that before the Pomodoro tab was added.
@Suite
struct IslandLayoutTests {

    @Test func everyIslandViewHasALayout() {
        let missing = IslandView.allCases.filter { IslandConst.viewLayouts[$0] == nil }
        #expect(missing.isEmpty, "no layout for: \(missing.map(\.rawValue).joined(separator: ", "))")
    }

    @Test func everyIslandViewCanBeSizedWithoutCrashing() {
        for view in IslandView.allCases {
            let (w, h) = islandSize(mode: .expanded, view: view)
            #expect(w > 0 && h > 0, "\(view.rawValue) sized to \(w)x\(h)")
        }
    }

    @Test func everyIslandViewCanPlaceTheBuddyWithoutCrashing() {
        for view in IslandView.allCases {
            let (w, h) = islandSize(mode: .expanded, view: view)
            let (cx, cy, d, _) = botPosition(mode: .expanded, view: view,
                                             islandW: w, islandH: h, uploadProgress: 0)
            #expect(cx >= 0 && cy >= 0 && d >= 0, "\(view.rawValue) placed the buddy at \(cx),\(cy)")
        }
    }

    // MARK: - The header around the camera

    /// The gap is the notch and 12 points either side; with no camera the
    /// two halves of the header meet.
    @Test func theHeaderLeavesTheCameraItsOwnWidth() {
        #expect(IslandConst.headerGap(notchWidth: 200, hasCamera: true) == 224)
        #expect(IslandConst.headerGap(notchWidth: 200, hasCamera: false) == 0)
    }

    /// Six tabs, one of them named ("Sessions", 85 points with its icon and
    /// padding), fit left of a 16" MacBook Pro's 200-point notch; what needs
    /// you ("12 need you", 74 with its dot), Drop and a named Settings fit
    /// right of it. The island opens at 780: the boards drew 820, kept at 780 by decision.
    @Test func everyTabFitsLeftOfTheCamera() {
        #expect(IslandConst.expandedWidth == 780)
        let side = (IslandConst.expandedWidth - IslandConst.headerGap(notchWidth: 200, hasCamera: true)) / 2
        let tabs: CGFloat = 12 + CGFloat(IslandTab.allCases.count - 1) * (NotchTab.iconWidth + 4) + 85
        #expect(tabs <= side, "the tabs need \(tabs) of \(side) points")
        #expect(74 + 8 + NotchTab.iconWidth + 4 + 82 + 12 <= side)
    }

    /// The moments keep their studies' 640 points, centred in the open island.
    @Test func theMomentsAreCentredInTheWiderIsland() {
        #expect(IslandConst.momentInset * 2 + IslandConst.momentWidth == IslandConst.expandedWidth)
        #expect(IslandConst.viewLayouts[.greeting]?.bot?.x == IslandConst.expandedWidth / 2)
        let (start, _, _, _) = botPosition(mode: .expanded, view: .uploading, islandW: IslandConst.expandedWidth,
                                           islandH: 176, uploadProgress: 0)
        #expect(start == IslandConst.momentInset + 36)
    }

    // MARK: - The rail

    /// Views that draw the buddy themselves (the drop's canvas, the greeting,
    /// a scene), or carry it along a bar.
    private static let offRail: Set<IslandView> = [.greeting, .scene, .uploading, .upload, .choose]

    /// The buddy is centred in the space under the header at every height:
    /// y = 32 + (h − 32) / 2, so 96 · 140 · 176. Its x never changes
    /// (docs/design/island/island-redesign.html, "The buddy's place").
    @Test func theRailIsCentredUnderTheHeader() {
        #expect(IslandConst.rail(height: IslandConst.glance) == CGPoint(x: 56, y: 96))
        #expect(IslandConst.rail(height: IslandConst.read) == CGPoint(x: 56, y: 140))
        #expect(IslandConst.rail(height: 320) == CGPoint(x: 56, y: 176))
        #expect(IslandConst.railDiameter == 48)
        #expect(IslandConst.contentLeading == 106)
    }

    /// Every tab puts the buddy on the rail for its own height.
    @Test func theBuddySitsOnTheRailOnEveryTab() {
        for view in IslandView.allCases where !Self.offRail.contains(view) {
            let (w, h) = islandSize(mode: .expanded, view: view)
            let (cx, cy, d, _) = botPosition(mode: .expanded, view: view, islandW: w, islandH: h, uploadProgress: 0)
            let rail = IslandConst.rail(height: h)
            #expect(cx == rail.x && cy == rail.y && d == IslandConst.railDiameter,
                    "\(view.rawValue) put the buddy at \(cx),\(cy) Ø\(d)")
        }
    }

    /// The drop's canvas draws the buddy itself, at its study's place.
    @Test func theDropKeepsItsOwnPlace() {
        for view in [IslandView.upload, .choose] {
            let (_, cy, d, _) = botPosition(mode: .expanded, view: view, islandW: IslandConst.expandedWidth, islandH: 176, uploadProgress: 0)
            #expect(cy == 96 && d == IslandConst.railDiameter, "\(view.rawValue)")
        }
    }

    /// Under Reduce Motion the buddy fades between places rather than gliding.
    @Test func reduceMotionFadesTheBuddyBetweenPlaces() {
        #expect(BotPlacement.place(mode: .expanded, y: 96, reduceMotion: false) == BotPlacement.place(mode: .expanded, y: 140, reduceMotion: false))
        #expect(BotPlacement.place(mode: .expanded, y: 96, reduceMotion: true) != BotPlacement.place(mode: .expanded, y: 140, reduceMotion: true))
        #expect(BotPlacement.place(mode: .expanded, y: 96, reduceMotion: true) == BotPlacement.place(mode: .expanded, y: 96, reduceMotion: true))
    }

    @Test func contentStartsClearOfTheRail() {
        #expect(IslandConst.contentLeading > IslandConst.rail(height: IslandConst.glance).x + IslandConst.railDiameter / 2)
    }

    // MARK: - Heights

    /// Two heights: one for what is glanced at, one for what is read. The
    /// session is read like a terminal, a finished one at read height; the upload canvas keeps its own. The
    /// snapping palette is read: its eight cards take two rows.
    @Test func everyViewHasItsHeight() {
        let glance: [IslandView] = [.overview, .empty, .inboxZero, .error, .finished, .confused,
                                    .note, .settings, .integration, .snapFill, .parked, .askDone, .capture]
        let read: [IslandView] = [.claude, .sessionDone, .inbox, .prompt, .mail, .snapping, .ask, .plan, .pomodoro]
        for v in glance { #expect(IslandConst.viewLayouts[v]!.height == IslandConst.glance, "\(v.rawValue)") }
        for v in read { #expect(IslandConst.viewLayouts[v]!.height == IslandConst.read, "\(v.rawValue)") }
        #expect(IslandConst.viewLayouts[.session]!.height == 320 && IslandConst.session == 320)
        #expect(IslandConst.viewLayouts[.conversation]!.height == IslandConst.session, "a chat going reads like a session")
        for v in [IslandView.upload, .uploading, .choose] { #expect(IslandConst.viewLayouts[v]!.height == 176) }
        #expect(IslandConst.glance == 160 && IslandConst.read == 248)
    }

    /// The chat used to grow by 40 points a message up to 300, with the
    /// formula copied in four places. It now has two heights, each laid out
    /// once: fresh at the read height, and the session's once a
    /// conversation is going, however long it gets.
    @MainActor @Test(.tags(.ui)) func theChatHasTwoHeights() {
        let state = IslandState.shared, saved = (state.chatHistory, state.view, state.mode)
        defer { state.chatHistory = saved.0; state.setView(saved.1); state.setMode(saved.2) }
        state.chatHistory = []
        state.setView(.prompt)
        #expect(state.view == .prompt)
        #expect(islandSize(mode: .expanded, view: state.view) == (IslandConst.expandedWidth, IslandConst.read))
        state.chatHistory = (0..<6).map { ChatMessage(role: $0 % 2 == 0 ? .user : .assistant, content: "m\($0)") }
        #expect(state.view == .conversation, "the first message grows it")
        #expect(islandSize(mode: .expanded, view: state.view) == (IslandConst.expandedWidth, IslandConst.session))
        state.chatHistory.append(ChatMessage(role: .user, content: "more"))
        #expect(islandSize(mode: .expanded, view: state.view) == (IslandConst.expandedWidth, IslandConst.session))
        state.chatHistory = []
        #expect(state.view == .prompt, "a new chat takes it back")
    }
}
