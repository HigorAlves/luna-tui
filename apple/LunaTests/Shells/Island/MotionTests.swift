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

    // MARK: - The tokens

    @Test func theTokensAreTheValuesTheIslandMovesOn() {
        #expect(Motion.open(false) == .spring(duration: 0.5, bounce: 0.28))
        #expect(Motion.close(false) == .spring(duration: 0.35, bounce: 0))
        #expect(Motion.contentOut(false) == .easeIn(duration: 0.16))
        #expect(Motion.contentIn(false) == .spring(duration: 0.4, bounce: 0.2).delay(0.16))
        #expect(Motion.select(false) == .spring(duration: 0.3, bounce: 0.2))
        #expect(Motion.pop(false) == .spring(duration: 0.25, bounce: 0.4))
        #expect(Motion.fade(false) == .easeInOut(duration: 0.25))
        #expect(Motion.press(false) == .snappy(duration: 0.15))
        #expect(Motion.tick(false) == .snappy(duration: 0.28))
        #expect(Motion.follow(false) == .easeOut(duration: 0.2))
    }

    /// The incoming view waits exactly as long as the outgoing one takes.
    @Test func anArrivalWaitsOutTheLeave() {
        #expect(Motion.contentLeave(false) == 0.16)
        #expect(Motion.contentIn(false) == Motion.contentIn(false, waits: false).delay(Motion.contentLeave(false)))
    }

    /// The loops keep the study's values (docs/design/island/island-redesign.html):
    /// `rot 0.9s linear`, `pulse 1.6s ease-out`, `shimmer 2.4s linear`.
    @Test func theLoopsRunAtTheStudysValues() {
        #expect(Motion.Loop.spin == 0.9)
        #expect(Motion.Loop.pulse == 1.6)
        #expect(Motion.Loop.shimmer == 2.4)
    }

    // MARK: - Reduce Motion

    private static let tokens: [(String, (Bool) -> Animation)] = [
        ("open", Motion.open), ("close", Motion.close),
        ("contentOut", Motion.contentOut), ("contentIn", { Motion.contentIn($0) }),
        ("contentIn, back", { Motion.contentIn($0, waits: false) }),
        ("select", Motion.select), ("pop", Motion.pop), ("fade", Motion.fade),
        ("press", Motion.press), ("tick", Motion.tick), ("follow", Motion.follow),
    ]

    @Test func reduceMotionMakesEveryTokenTheSameShortEase() {
        #expect(Motion.reduced == .easeInOut(duration: 0.2))
        for (name, token) in Self.tokens {
            #expect(token(true) == Motion.reduced, "\(name)")
            #expect(token(false) != Motion.reduced, "\(name) has a value of its own without it")
        }
        let small = CGSize(width: 344, height: 32), large = CGSize(width: 640, height: 160)
        #expect(Motion.morph(from: small, to: large, true) == Motion.reduced)
        #expect(Motion.morph(from: large, to: small, true) == Motion.reduced)
    }

    @Test func reduceMotionTakesTheScaleOutOfAGesture() {
        for scale: CGFloat in [0.35, 0.94, 0.96, 0.97, 1.06, 1.07] {
            #expect(Motion.scale(scale, true) == 1)
            #expect(Motion.scale(scale, false) == scale)
        }
    }

    /// Nothing in the app read the setting. A file that names a token has to
    /// know it: the tokens take it as their argument.
    @Test func everySiteThatMovesReadsReduceMotion() throws {
        var readers = 0
        for (path, source) in try islandSources() where source.contains("reduceMotion)") && !path.hasSuffix("Motion.swift") {
            #expect(source.contains("accessibilityReduceMotion"), "\(path) passes a setting it never reads")
            readers += 1
        }
        #expect(readers >= 10)
        let toast = try String(contentsOfFile: LunaSources.path("SettingsView.swift"), encoding: .utf8)
        #expect(toast.contains("@Environment(\\.accessibilityReduceMotion)"))
    }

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

    @Test func aShrinkIsNothingGrowingAndSomethingGettingSmaller() {
        let size = CGSize(width: 640, height: 248)
        #expect(Motion.shrinks(from: size, to: CGSize(width: 640, height: 160)))
        #expect(Motion.shrinks(from: size, to: CGSize(width: 344, height: 32)))
        #expect(!Motion.shrinks(from: size, to: size))
        #expect(!Motion.shrinks(from: size, to: CGSize(width: 640, height: 320)))
        #expect(!Motion.shrinks(from: size, to: CGSize(width: 700, height: 160)), "one side growing is not a shrink")
    }

    @Test func nothingToAnimateWhenTheIslandIsWhereItShouldBe() {
        #expect(curve(shell(.expanded, .inbox), shell(.expanded, .inbox)) == nil)
    }

    /// The controller, the container's two `onChange`s and the buddy each
    /// brought an animation to the same morph. One is left: the container's.
    @Test func theMorphIsAnimatedInOnePlace() throws {
        // The controller is split: itself, its pointer loop and its key gate (the
        // placement, once the middle of its file, is PanelHost's and isn't scanned).
        for name in ["IslandWindowController", "PointerPoll", "KeyGate", "BuddyDrag", "BuddyPetting", "IslandMonitors", "IslandSnapWiring", "IslandFocusWiring", "IslandDropZone"] {
            let file = try source(LunaSources.path("\(name).swift"))
            // The ghost bot's view below BuddyDrag animates its own arrival.
            let controller = file.range(of: "// MARK: - Ghost bot view").map { file[..<$0.lowerBound] } ?? file[...]
            #expect(!controller.contains("withAnimation("), "\(name): the controller says the mode; the island animates it")
        }
        let root = try source(LunaSources.path("IslandRootView.swift"))
        #expect(root.components(separatedBy: "withAnimation(animation)").count - 1 == 1)
        #expect(!root.contains("value: cx)") && !root.contains("value: cy)") && !root.contains("value: canvasSize)"),
                "the buddy moves in the shell's transaction, not on a spring of its own")
        #expect(!root.contains(".onChange(of: state.mode)") && !root.contains(".onChange(of: state.view)"))
    }

    /// Whatever is put into the tree while the island morphs appears where
    /// it will rest, not where the shape is yet. So nothing outside the
    /// shape's clip comes and goes with the mode: the buddy's glow stays in
    /// the tree and travels with the buddy — it used to appear at the rail
    /// beside an island that had not grown that far, and be left behind when
    /// it closed — and the closed island's right ear sits inside the clip.
    @Test func nothingIsDrawnOutsideTheShapeWhileItMorphs() throws {
        let root = try source(LunaSources.path("IslandRootView.swift"))
        #expect(!root.contains("if mode == .expanded && !isUploading {"), "the glow is faded, not removed")
        #expect(root.contains(".opacity(glows ? 1 : 0)"))
        let clip = try #require(root.range(of: ".clipShape(shape)"))
        let ear = try #require(root.range(of: "if shell.mode == .compact {"))
        let buddy = try #require(root.range(of: "BotPlacement(state: state, mode: shell.mode"))
        #expect(ear.lowerBound < clip.lowerBound, "the ear is inside the clipped layer")
        #expect(clip.lowerBound < buddy.lowerBound, "the buddy is not: it is always inside the shape")
    }

    // MARK: - No curve of its own

    /// Sites that keep a value of their own, each with its reason beside it.
    private static let ownCurves = [
        "private static let roll = ",       // TickerView: the ticker's roll
        "private static let rollAway = ",
    ]

    @Test func noIslandSiteNamesACurveOfItsOwn() throws {
        let curve = try Regex(#"\.(spring|interpolatingSpring|easeInOut|easeOut|easeIn|timingCurve|snappy|bouncy|smooth)\("#)
        var found: [String] = []
        for (path, source) in try islandSources() where !path.hasSuffix("Motion.swift") {
            for (index, line) in source.split(separator: "\n", omittingEmptySubsequences: false).enumerated()
            where line.contains(curve) && !Self.ownCurves.contains(where: { line.contains($0) }) {
                found.append("\(path):\(index + 1)")
            }
        }
        #expect(found.isEmpty, "name the gesture in Motion instead: \(found.joined(separator: ", "))")
    }

    @Test func noSwiftUILoopIsLeftOnTheIsland() throws {
        for (path, source) in try islandSources() {
            let code = source.split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            #expect(!code.contains { $0.contains("repeatForever") }, "\(path): loops go through LoopLayer")
        }
    }

    // MARK: - Loops hold still

    private func loopView(_ loop: LoopLayer.Loop, still: Bool, size: CGSize = CGSize(width: 14, height: 14)) -> LoopLayerView {
        let view = LoopLayerView(frame: NSRect(origin: .zero, size: size))
        view.holdsStill = still
        view.loop = loop
        view.layout()
        return view
    }

    /// The study stops its spinner and its pulse under
    /// `prefers-reduced-motion`. The spinner's arc stays, at rest on its
    /// track; the pulse's ring is not there at all.
    @Test func reduceMotionHoldsTheLoopsStill() throws {
        let spin = loopView(.spin(.systemBlue), still: true)
        let arc = try #require(spin.moving)
        #expect(arc.animation(forKey: LoopLayerView.loopKey) == nil)
        #expect(arc.opacity == 1 && spin.layer?.sublayers?.count == 2, "the track and the arc are still drawn")

        let pulse = loopView(.pulse(.systemOrange), still: true)
        let ring = try #require(pulse.moving)
        #expect(ring.animation(forKey: LoopLayerView.loopKey) == nil)
        #expect(ring.opacity == 0)

        let dots = loopView(.dots(.white), still: true, size: CGSize(width: 27, height: 13))
        #expect(dots.movers.count == 3)
        #expect(dots.movers.allSatisfy { $0.animation(forKey: LoopLayerView.loopKey) == nil })
    }

    @Test func turningReduceMotionOnStopsALoopThatIsRunning() throws {
        let view = loopView(.spin(.systemBlue), still: false)
        #expect(view.moving?.animation(forKey: LoopLayerView.loopKey) != nil)
        view.holdsStill = true
        #expect(view.moving?.animation(forKey: LoopLayerView.loopKey) == nil)
        view.holdsStill = false
        #expect(view.moving?.animation(forKey: LoopLayerView.loopKey) != nil)
    }

    // MARK: - The typing dots

    /// As a SwiftUI `repeatForever` the dots were worked out in-process on
    /// every refresh while a reply was awaited. Core Animation runs the same
    /// loop: 0.6 to 1.2 and back over 0.45 s each way, each dot 0.14 s after
    /// the one before.
    @Test func theTypingDotsRunInCoreAnimation() throws {
        let view = loopView(.dots(.white), still: false, size: CGSize(width: 27, height: 13))
        #expect(view.movers.count == 3)
        let swells = try view.movers.map { try #require($0.animation(forKey: LoopLayerView.loopKey) as? CABasicAnimation) }
        for swell in swells {
            #expect(swell.keyPath == "transform.scale" && swell.duration == 0.45)
            #expect(swell.autoreverses && swell.repeatCount == .infinity)
            #expect((swell.fromValue as? CGFloat) == 0.6 && (swell.toValue as? CGFloat) == 1.2)
        }
        #expect(abs((swells[1].beginTime - swells[0].beginTime) - 0.14) < 0.0001)
        #expect(abs((swells[2].beginTime - swells[1].beginTime) - 0.14) < 0.0001)
        // Where the SwiftUI dots were: 5 points each, 4 apart, inset 2 by 4.
        #expect(view.movers.map(\.position) == [CGPoint(x: 4.5, y: 6.5), CGPoint(x: 13.5, y: 6.5), CGPoint(x: 22.5, y: 6.5)])
        #expect(view.movers.allSatisfy { $0.bounds.size == CGSize(width: 5, height: 5) })
        let prompt = try source(LunaSources.path("PromptView.swift"))
        #expect(prompt.contains("LoopLayer(loop: .dots("))
    }

    // MARK: - The drop zone's border

    /// The upload tab's dashed border marched and breathed off a 20 fps
    /// `Timer`, each tick a SwiftUI frame. Core Animation runs both now:
    /// the dash moves 20 points a second (one 6 + 5 pattern in 0.55 s) and
    /// a resting border breathes between 11 % and 15 % white.
    @Test func theDropZonesBorderMarchesInCoreAnimation() throws {
        let size = CGSize(width: 300, height: 120)
        let resting = loopView(.march(.white, breathes: true), still: false, size: size)
        let border = try #require(resting.moving)
        #expect(border.lineDashPattern == [6, 5] && border.lineWidth == 1.5)
        let loop = try #require(border.animation(forKey: LoopLayerView.loopKey) as? CAAnimationGroup)
        let parts = try #require(loop.animations as? [CABasicAnimation])
        let march = try #require(parts.first { $0.keyPath == "lineDashPhase" })
        #expect((march.toValue as? CGFloat) == 11 && march.duration == 0.55 && march.repeatCount == .infinity)
        let breath = try #require(parts.first { $0.keyPath == "opacity" })
        #expect((breath.fromValue as? Float) == 0.11 && (breath.toValue as? Float) == 0.15 && breath.autoreverses)

        let over = loopView(.march(.systemGreen, breathes: false), still: false, size: size)
        let overLoop = try #require(over.moving?.animation(forKey: LoopLayerView.loopKey) as? CAAnimationGroup)
        #expect(overLoop.animations?.count == 1, "under a file it marches without breathing")
        #expect(over.moving?.opacity == 0.65)

        let still = loopView(.march(.white, breathes: true), still: true, size: size)
        #expect(still.moving?.animation(forKey: LoopLayerView.loopKey) == nil)
        #expect(still.moving?.opacity == 0.13)

        let upload = try source(LunaSources.path("UploadViews.swift"))
        #expect(!upload.contains("Timer"), "no frame-by-frame timer on the drop zone")
        #expect(upload.contains("LoopLayer(loop: .march("))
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
        #expect(bar.contains("withAnimation(.linear(duration: run.duration))") && bar.contains(".scaleEffect(x: fill, anchor: .center)"))
        #expect(CountdownBar.width == 160)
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
        #expect(TickerShimmerText.restPhase == 0.8)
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

    @Test func showLessFoldsAsShowMoreUnfolds() throws {
        let views = try source(LunaSources.path("NotchInboxCard.swift"))
        #expect(views.contains("withAnimation(Motion.fade(reduceMotion)) { drafts.unfoldedApproval = nil }"))
        #expect(views.contains("withAnimation(Motion.fade(reduceMotion)) { drafts.unfoldedApproval = a?.id }"))
    }

    /// The toast's transition had no animation to run in.
    @Test func theSettingsToastIsAnimated() throws {
        let settings = try source(LunaSources.path("SettingsView.swift"))
        #expect(settings.contains(".animation(Motion.pop(reduceMotion), value: notice.isEmpty)"))
    }

    // MARK: - The upload canvas

    /// The canvas draws from the upload engine until it has faded. The drop
    /// handler set a timer to stop it while the island stopped it at once.
    @Test func theUploadEngineStopsWhenTheCanvasHasFaded() throws {
        #expect(IslandShell.uploadFlow == [.upload, .uploading, .choose])
        let drop = try source(LunaSources.path("FileDropView.swift"))
        #expect(!drop.contains("asyncAfter") && !drop.contains("deactivate()"))
        let root = try source(LunaSources.path("IslandRootView.swift"))
        // The root holds the engine as `upload` (`UploadSequenceEngine = .shared`) and stops it once, after the fade.
        #expect(root.contains("private let upload: UploadSequenceEngine = .shared"))
        #expect(root.components(separatedBy: "upload.deactivate()").count - 1 == 1)
        let completion = try #require(root.range(of: "} completion: {"))
        #expect(root[completion.upperBound...].contains("upload.deactivate()"))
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
