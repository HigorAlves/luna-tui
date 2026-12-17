import Testing
import CoreGraphics
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The Ask views' pure helpers: which island view a phase is, how many lines
/// a preview shows, the thumbnails' frames.
struct AskViewTests {

    private let plan = ActionPlan(lines: ["Safari → left half"], done: "Safari, left half.")

    @Test func aLongPlanShowsFiveLinesAndHowManyMore() {
        let lines = (1...7).map { "App\($0) → left half" }
        let shown = AskIslandView.shownLines(lines, max: 5)
        #expect(shown.count == 6 && shown.last == "and 2 more")
        #expect(shown.prefix(5) == lines.prefix(5))
        #expect(AskIslandView.shownLines(Array(lines.prefix(5)), max: 5) == Array(lines.prefix(5)), "five fit")
        #expect(AskIslandView.shownLines(Array(lines.prefix(6)), max: 5).last == "and 1 more")
    }

    @Test func eachPhaseIsOneOfTwoViews() {
        let refusal = Refusal(message: "No.", whereToDoIt: "There.")
        let ask: [AskFlow.Phase] = [.listening(settled: "", volatile: ""), .thinking(heard: "x"),
                                    .asking(AskQuestion(title: "?", options: [], request: LunaRequest())),
                                    .preview(plan, others: false), .running(plan)]
        for phase in ask { #expect(phase.islandView == .ask, "\(phase)") }
        for phase in [AskFlow.Phase.done(line: "", undoable: false, canSave: false), .refused(refusal), .failed("x")] {
            #expect(phase.islandView == .askDone, "\(phase)")
        }
        #expect(AskFlow.Phase.idle.islandView == nil)
        // The view's height is the flow's.
        for phase in ask + [.done(line: "", undoable: false, canSave: false)] {
            let height = AskFlow.height(for: phase) == .read ? IslandConst.read : IslandConst.glance
            #expect(IslandConst.viewLayouts[phase.islandView!]?.height == height)
        }
    }

    @Test func aStylesThumbnailIsTheStylesFrames() {
        #expect(ArrangeThumbnail.frames(style: .evenGrid, count: 4, portrait: false)
                == ArrangeStyles.frames(.evenGrid, count: 4, portrait: false))
        #expect(ArrangeThumbnail.frames(style: .oneInFront, count: 3, portrait: true)
                == ArrangeStyles.frames(.oneInFront, count: 3, portrait: true))
    }

    /// A grid frame in a thumbnail: its share of the display, inside a 2 pt edge.
    @Test func aFrameIsItsShareOfTheThumbnail() {
        let display = CGRect(x: 0, y: 0, width: 44, height: 28)
        let half = ArrangeThumbnail.rect(GridFrame(col: 0, row: 0, cols: 12, rows: 12), in: display)
        #expect(half == CGRect(x: 2, y: 2, width: 20, height: 24))
        let whole = ArrangeThumbnail.rect(GridFrame(col: 0, row: 0, cols: 24, rows: 12), in: display)
        #expect(whole == CGRect(x: 2, y: 2, width: 40, height: 24))
    }

    /// A tall display is drawn standing, in the thumbnail's middle.
    @Test func aPortraitDisplayStandsInTheMiddle() {
        let display = ArrangeThumbnail.display(portrait: true, in: CGSize(width: 44, height: 28))
        #expect(display.height == 28 && display.width < 28 && abs(display.midX - 22) < 0.01)
        #expect(ArrangeThumbnail.display(portrait: false, in: CGSize(width: 44, height: 28)) == CGRect(x: 0, y: 0, width: 44, height: 28))
    }

    /// Read like the chat: the ask view fills its island, under the header.
    @MainActor @Test func theAskViewFillsTheIsland() {
        #expect(IslandViewStack.fills.contains(.ask))
        #expect(IslandViewStack.height(of: .ask) == IslandConst.read - IslandContentView.chrome)
    }

    /// The chat's mic: held, a take; clicked, it keeps listening until the next click.
    @Test func theMicTellsAHoldFromAClick() {
        #expect(PromptView.micRelease(heldFor: 1.2, latched: false) == .stop)
        #expect(PromptView.micRelease(heldFor: 0.2, latched: false) == .keepListening)
        #expect(PromptView.micRelease(heldFor: 0.1, latched: true) == .stop, "the second click ends it")
        #expect(PromptView.micRelease(heldFor: AskVoice.shortest, latched: false) == .stop)
    }

    @Test func aLineIsItsAppAndWhereItGoes() {
        #expect(AskIslandView.split("Safari → left half") == ("Safari", "left half"))
        #expect(AskIslandView.split("Stop focus") == ("Stop focus", ""))
    }

    @Test func thePreviewSaysWhatWillMove() {
        let w = WorldSnapshot.Window(pid: 1, windowID: 1, bundleId: nil, appName: "Safari", frame: .zero)
        let move = PlannedMove(window: w, to: .zero)
        #expect(AskIslandView.title(for: ActionPlan(moves: [move, move], done: "")) == "2 windows will move")
        #expect(AskIslandView.title(for: ActionPlan(moves: [move], done: "")) == "1 window will move")
        #expect(AskIslandView.title(for: ActionPlan(lines: ["Focus for 50 minutes"], done: "")) == "Focus for 50 minutes")
        #expect(AskIslandView.confirmTitle(for: ActionPlan(moves: [move], done: "")) == "Move them ⏎")
        #expect(AskIslandView.confirmTitle(for: ActionPlan(lines: ["Stop focus"], done: "")) == "Do it ⏎")
    }
}
