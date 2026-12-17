import Testing
import LunaDesign
import SwiftUI
import AppKit
import QuartzCore
@testable import Luna
import LunaCore
@testable import BuddyEngine

/// The island's motion is named once, in `Motion`. An audit had counted about
/// sixty animation sites with thirty-four curve and duration pairs between
/// them, four drivers for the one morph, and no site that read Reduce Motion.
@MainActor
struct MotionTests {
    // MARK: - The morph has one driver

    private func shell(_ mode: IslandMode, _ view: IslandView = .overview) -> IslandShell {
        IslandShell(mode: mode, view: view)
    }

    private func curve(_ from: IslandShell, _ to: IslandShell) -> Animation? {
        from.animation(to: to, reduceMotion: false)
    }

    @Test func growingOpensAndShrinkingClosesByMode() {
        let open = Motion.open(false), close = Motion.close(false)
        #expect(curve(shell(.hidden), shell(.compact)) == open)
        #expect(curve(shell(.compact), shell(.expanded)) == open)
        #expect(curve(shell(.hidden), shell(.expanded)) == open)
        #expect(curve(shell(.expanded), shell(.compact)) == close)
        #expect(curve(shell(.compact), shell(.hidden)) == close)
        #expect(curve(shell(.expanded), shell(.hidden)) == close)
        #expect(curve(shell(.expanded, .session), shell(.compact, .overview)) == close, "the mode and the view at once")
    }

    /// Every change of view took the open spring, so a session (320) going
    /// back to Home (160) bounced where the island closing did not.
    @Test func growingOpensAndShrinkingClosesByView() {
        let open = Motion.open(false), close = Motion.close(false)
        #expect(curve(shell(.expanded, .overview), shell(.expanded, .session)) == open)
        #expect(curve(shell(.expanded, .session), shell(.expanded, .overview)) == close)
        #expect(curve(shell(.expanded, .claude), shell(.expanded, .overview)) == close)
        #expect(curve(shell(.expanded, .session), shell(.expanded, .claude)) == close)
        #expect(curve(shell(.expanded, .overview), shell(.expanded, .pomodoro)) == open, "the same size: nothing shrinks")
        for from in IslandView.allCases {
            for to in IslandView.allCases where from != to {
                let a = IslandConst.viewLayouts[from]!.height, b = IslandConst.viewLayouts[to]!.height
                #expect(curve(shell(.expanded, from), shell(.expanded, to)) == (b < a ? close : open),
                        "\(from.rawValue) to \(to.rawValue)")
            }
        }
    }

    @Test func nothingToAnimateWhenTheIslandIsWhereItShouldBe() {
        #expect(curve(shell(.expanded, .inbox), shell(.expanded, .inbox)) == nil)
    }

    @Test func noSwiftUILoopIsLeftOnTheIsland() throws {
        for (path, source) in try islandSources() {
            let code = source.split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            #expect(!code.contains { $0.contains("repeatForever") }, "\(path): loops go through LoopLayer")
        }
    }

    // MARK: - The drop zone

    /// The upload tab's dashed border once marched off a 20 fps `Timer`, each tick a SwiftUI frame.
    @Test func theDropZoneHasNoTimer() throws {
        let upload = try source(LunaSources.path("UploadViews.swift"))
        #expect(!upload.contains("Timer"), "no frame-by-frame timer on the drop zone")
    }

    // MARK: - The countdown bar

    /// The bar shows through the last stretch of the wait — ten seconds, or
    /// 60 % of a shorter auto-close — full when that stretch begins and empty
    /// at the deadline, as in the prototype.
    @Test func theBarStartsFullWhenItsWindowBeginsAndEndsOnTheDeadline() throws {
        let whole = try #require(CountdownBar.plan(remaining: 15, autoClose: 15))
        #expect(whole.wait == 6 && whole.from == 1 && whole.duration == 9)
        let long = try #require(CountdownBar.plan(remaining: 60, autoClose: 60))
        #expect(long.wait == 50 && long.from == 1 && long.duration == 10)
        let late = try #require(CountdownBar.plan(remaining: 4.5, autoClose: 15))
        #expect(late.wait == 0 && late.from == 0.5 && late.duration == 4.5, "already inside the window: part of the bar, the rest of the time")
        #expect(CountdownBar.plan(remaining: 0, autoClose: 15) == nil)
        #expect(CountdownBar.plan(remaining: 5, autoClose: 0) == nil, "auto-close off")
        for remaining in stride(from: 0.5, through: 30, by: 0.5) {
            let plan = try #require(CountdownBar.plan(remaining: remaining, autoClose: 15))
            #expect(abs(plan.wait + plan.duration - remaining) < 0.0001, "it runs out when the island closes")
        }
    }

    @Test func theTimeLeftIsNeverNegative() {
        let now = DispatchTime.now()
        #expect(abs(CountdownBar.seconds(until: now + 2.5, from: now) - 2.5) < 0.0001)
        #expect(CountdownBar.seconds(until: now, from: now + 3) == 0)
    }

    /// It redrew from a 0.1 s timer for as long as the island was open, and
    /// counted from `IslandState.lastActivity`, which the collapse does not.
    @Test func theBarFollowsTheStateMachinesDeadlineWithNoTimer() throws {
        let root = try source(LunaSources.path("IslandRootView.swift"))
        let start = try #require(root.range(of: "struct CountdownBar: View"))
        let end = try #require(root.range(of: "// MARK: - Island content"))
        let bar = root[start.lowerBound..<end.lowerBound]
        #expect(!bar.contains("Timer.") && !bar.contains("TimelineView"))
        #expect(!bar.contains("state.lastActivity"))
        #expect(bar.contains("fsm?.homeCollapseDue"))
    }

    // MARK: - The ticker

    private let first = TickerStep(count: 1, text: "Read a.swift")
    private let second = TickerStep(count: 2, text: "Edit a.swift")

    @Test func theTickerRollsToANewStep() {
        #expect(TickerMove.toward(second, shown: first, rolling: false, reduceMotion: false) == .roll)
        #expect(TickerMove.toward(first, shown: nil, rolling: false, reduceMotion: false) == .settle, "the first has nothing to roll from")
        #expect(TickerMove.toward(first, shown: first, rolling: false, reduceMotion: false) == .stay)
        #expect(TickerMove.toward(nil, shown: first, rolling: false, reduceMotion: false) == .stay)
    }

    /// A step that arrived during a roll was dropped, and the one before it
    /// stayed on screen until the next. It waits, and the end of the roll
    /// asks again.
    @Test func aStepThatArrivesDuringARollIsShownWhenTheRollEnds() throws {
        #expect(TickerMove.toward(second, shown: first, rolling: true, reduceMotion: false) == .stay)
        #expect(TickerMove.toward(second, shown: first, rolling: false, reduceMotion: false) == .roll)
        let ticker = try source(LunaSources.path("TickerView.swift"))
        #expect(!ticker.contains("asyncAfter"), "the rows are put back when the roll ends, not on a timer beside it")
        let completion = try #require(ticker.range(of: "} completion: {"))
        #expect(ticker[completion.upperBound...].contains("follow()"))
    }

    @Test func reduceMotionShowsANewStepWithoutTheRoll() {
        #expect(TickerMove.toward(second, shown: first, rolling: false, reduceMotion: true) == .settle)
    }

    // MARK: - Buttons

    /// The prototype's `.btn`: the fill lifts on hover (9 % to 15 % white;
    /// near-white to white on the primary) and the button scales to .96 when
    /// pressed, over 0.15 s. As `.plain` buttons they did neither.
    @Test func theIslandsButtonsAnswerThePointer() throws {
        #expect(IslandButtonStyle.pressedScale == 0.96)
        #expect(abs(IslandButtonStyle.secondaryLift - 0.06) < 0.0001)
        #expect(IslandButtonStyle.primaryFill(lifted: false) == "#F3F7FC")
        #expect(IslandButtonStyle.primaryFill(lifted: true) == "#FFFFFF")
        let components = try source("Packages/LunaDesign/Sources/LunaDesign/Notch/IslandComponents.swift")
        #expect(!components.contains(".buttonStyle(.plain)"))
        #expect(components.contains(".buttonStyle(IslandButtonStyle(kind: .primary))"))
        #expect(components.contains(".buttonStyle(IslandButtonStyle(kind: .secondary))"))
    }

    // MARK: - Sources

    private func source(_ path: String) throws -> String {
        try String(contentsOfFile: path.hasPrefix("/") ? path : "\(repoRoot)/\(path)", encoding: .utf8)
    }

    /// Every Swift file the island is drawn from.
    private func islandSources() throws -> [(String, String)] {
        // The island's views of every feature, and the shared pieces that were Components.
        let shared = ["Composition.swift", "UpdateMenu.swift", "KeyCapture.swift"].map { LunaSources.path($0) }
        var sources: [(String, String)] = try (LunaSources.islandViews.map(\.path) + shared).map { ($0, try String(contentsOfFile: $0, encoding: .utf8)) }
        for directory in ["Packages/LunaDesign/Sources/LunaDesign"] {
            let files = try #require(FileManager.default.enumerator(atPath: "\(repoRoot)/\(directory)"))
            for case let file as String in files where file.hasSuffix(".swift") {
                sources.append(("\(directory)/\(file)", try source("\(directory)/\(file)")))
            }
        }
        #expect(sources.count > 20)
        return sources
    }

    private var repoRoot: String {
        // LunaTests/Views/MotionTests.swift -> apple/, the Xcode project root
        LunaSources.appRoot
            .path
    }
}
