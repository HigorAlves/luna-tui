import Testing
import Foundation
import AppKit
import QuartzCore
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// SPEC section 12 says "Hidden = 0 % CPU" while SPEC section 1 mandates a 60 Hz
/// `ignoresMouseEvents` toggle and per-frame `NSEvent.mouseLocation` polling.
/// Both cannot hold literally, and nothing enforced either.
///
/// The resolution, and what these tests pin: the loop runs at 60 Hz only while
/// the island is on screen, and steps down to 10 Hz while hidden, where the only
/// job is noticing the cursor entering the notch rect.
struct IdleCostTests {

    @Test func theLoopRunsAt60HzWhileTheIslandIsVisible() {
        #expect(IslandWindowController.pollInterval(for: .compact) == 1.0/60.0)
        #expect(IslandWindowController.pollInterval(for: .expanded) == 1.0/60.0)
    }

    @Test func theLoopStepsDownTo10HzWhileHidden() {
        #expect(IslandWindowController.pollInterval(for: .hidden) == 1.0/10.0)
    }

    @Test func hiddenIsStrictlyCheaperThanVisible() {
        let hidden = IslandWindowController.pollInterval(for: .hidden)
        for visible in [IslandMode.compact, .expanded] {
            #expect(hidden > IslandWindowController.pollInterval(for: visible),
                    "a longer interval means fewer wakeups")
        }
    }

    @Test func everyModeHasAnInterval() {
        // Guards against a new IslandMode case silently getting the 60 Hz default.
        for mode in IslandMode.allCases {
            let interval = IslandWindowController.pollInterval(for: mode)
            #expect(interval > 0)
            #expect(interval <= 1.0/10.0)
        }
    }

    // MARK: - The closed island

    /// With the buddy's frame clock stopped, a sample of the app at rest showed
    /// this loop was what was left: 60 wakeups a second for as long as the island
    /// sat closed, to re-read a pointer that had not moved.
    @Test func theClosedIslandStepsDownOnceThePointerRests() {
        #expect(IslandWindowController.pollInterval(for: .compact, pointerStill: true) == 1.0/10.0)
        #expect(IslandWindowController.pollInterval(for: .compact, pointerStill: false) == 1.0/60.0)
    }

    @Test func anOpenIslandNeverStepsDown() {
        // Hover on the buddy and the drag ghost are read per frame there.
        #expect(IslandWindowController.pollInterval(for: .expanded, pointerStill: true) == 1.0/60.0)
    }

    @Test func aRestingPointerNeverMakesTheLoopFaster() {
        for mode in IslandMode.allCases {
            #expect(IslandWindowController.pollInterval(for: mode, pointerStill: true)
                    >= IslandWindowController.pollInterval(for: mode, pointerStill: false))
        }
    }

    @Test func thePointerRestsOnceItHasNotMovedForTwoSeconds() {
        var rest = PointerRest()
        let p = CGPoint(x: 400, y: 300)
        #expect(rest.isStill(at: p, busy: false, now: 100) == false, "the first tick has nothing to compare with")
        #expect(rest.isStill(at: p, busy: false, now: 101.9) == false)
        #expect(rest.isStill(at: p, busy: false, now: 102) == true)
        #expect(rest.isStill(at: p, busy: false, now: 500) == true)
    }

    /// Stepping back up costs one slow tick at most, while the pointer is still
    /// on its way to the notch.
    @Test func theFirstTickThatSeesThePointerMoveEndsTheRest() {
        var rest = PointerRest()
        let p = CGPoint(x: 400, y: 300)
        _ = rest.isStill(at: p, busy: false, now: 100)
        #expect(rest.isStill(at: p, busy: false, now: 110) == true)
        let moved = CGPoint(x: 400.5, y: 300)
        #expect(rest.isStill(at: moved, busy: false, now: 110.1) == false)
        #expect(rest.isStill(at: moved, busy: false, now: 112) == false, "the two seconds start over")
        #expect(rest.isStill(at: moved, busy: false, now: 112.1) == true)
    }

    /// A button held, a drag of the buddy, a window on its way to the notch:
    /// each needs the loop at full rate even while the pointer is not moving.
    @Test func aHeldButtonOrADragIsNeverRest() {
        var rest = PointerRest()
        let p = CGPoint(x: 400, y: 300)
        _ = rest.isStill(at: p, busy: false, now: 100)
        #expect(rest.isStill(at: p, busy: true, now: 110) == false)
        #expect(rest.isStill(at: p, busy: true, now: 120) == false)
        #expect(rest.isStill(at: p, busy: false, now: 121.9) == false, "rest is counted from the release")
        #expect(rest.isStill(at: p, busy: false, now: 122) == true)
    }

    /// Nothing the loop does needs a wakeup of its own to the millisecond.
    @Test func theLoopsTimerLeavesTheSystemRoomToCoalesce() throws {
        let source = try String(contentsOfFile: LunaSources.path("PointerPoll.swift"),
                                encoding: .utf8)
        #expect(source.contains("timer.tolerance = "))
    }

    /// The buddy's canvas is mounted unconditionally so spring animations fire
    /// from the current position, so its TimelineView pause flag is the only thing
    /// stopping the simulation while hidden — and while the island shows, the
    /// engine's own demand is the only thing stopping a frame every refresh.
    @Test func theBotCanvasPausePredicateIsDrivenByHiddenMode() throws {
        let source = try String(contentsOfFile: LunaSources.path("BotCanvasView.swift"),
                                encoding: .utf8)
        #expect(source.contains("TimelineView(BuddyFrameSchedule(demand: state.buddy.frames.demand, paused: state.mode == .hidden))"),
                "the pause flag is load-bearing: IslandRootView mounts BotPlacement unconditionally")
        #expect(source.contains("TimelineView(.animation") == false,
                "a display-rate timeline costs 13 % of a core for a buddy that is standing still")
    }

    /// The canvas that froze 20 pt too high: with no tick due, only `onAppear`
    /// hands a resting engine this canvas's inputs.
    @Test func aCanvasFeedsItsInputsWhenItAppears() throws {
        let source = try String(contentsOfFile: LunaSources.path("BotCanvasView.swift"),
                                encoding: .utf8)
        let appear = try #require(source.range(of: ".onAppear {"))
        let body = source[appear.upperBound...].prefix(400)
        #expect(body.contains("feed()"))
    }

    /// The spinner in the closed island's ear cost 12 % of a core by itself
    /// for as long as a session worked: SwiftUI works a `repeatForever`
    /// animation out in-process, every refresh. Core Animation runs the same
    /// loop in the window server.
    @MainActor @Test func theClosedIslandsLoopsRunInCoreAnimation() throws {
        let source = try String(contentsOfFile: LunaSources.path("StateGlyph.swift"), encoding: .utf8)
        #expect(source.contains("repeatForever") == false, "a SwiftUI loop costs a frame every refresh")

        let view = LoopLayerView(frame: NSRect(x: 0, y: 0, width: 14, height: 14))
        view.loop = .spin(.systemBlue)
        view.layout()
        let spin = try #require(view.moving?.animation(forKey: LoopLayerView.loopKey) as? CABasicAnimation)
        #expect(spin.keyPath == "transform.rotation.z" && spin.duration == 0.9 && spin.repeatCount == .infinity)
        #expect((spin.toValue as? Double) == 2 * Double.pi, "clockwise in a flipped view, as the shape turned")
        #expect(view.isFlipped)

        view.loop = .pulse(.systemOrange)
        let pulse = try #require(view.moving?.animation(forKey: LoopLayerView.loopKey) as? CAAnimationGroup)
        #expect(pulse.duration == 1.6 && pulse.repeatCount == .infinity)
        #expect(pulse.animations?.compactMap { ($0 as? CABasicAnimation)?.keyPath }.sorted() == ["opacity", "transform.scale"])
    }

    @Test func theCountdownBarOnlyCountsWhereItCanShow() {
        #expect(CountdownBar.counts(mode: .expanded, pinned: false, autoClose: 8))
        #expect(!CountdownBar.counts(mode: .compact, pinned: false, autoClose: 8), "closed: nothing to count down")
        #expect(!CountdownBar.counts(mode: .hidden, pinned: false, autoClose: 8))
        #expect(!CountdownBar.counts(mode: .expanded, pinned: true, autoClose: 8), "pinned: it does not close")
        #expect(!CountdownBar.counts(mode: .expanded, pinned: false, autoClose: 0), "auto-close off")
    }

    /// 60 allocations a second, forever, for a callback that was already on the
    /// main actor.
    @Test func theInputLoopDoesNotAllocateATaskPerTick() throws {
        // The timer lives in PointerPoll since the controller was split.
        let source = try String(contentsOfFile: LunaSources.path("PointerPoll.swift"),
                                encoding: .utf8)
        let code = source.split(separator: "\n")
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
        #expect(code.contains("Task {") == false && code.contains("Task(") == false,
                "the tick runs on the main run loop already; use MainActor.assumeIsolated")
        #expect(code.contains("MainActor.assumeIsolated"))
    }

    /// Ask Luna waits for its key and nothing else: no flow, no footprint
    /// panel, no timer, no monitor. The microphone and the keys are taken per
    /// take, Chat's field's takes too.
    @MainActor @Test func nothingAskRelatedRunsWhileIdle() throws {
        #expect(AskController.shared.phase == .idle)
        #expect(!AskController.shared.voice.isListening)
        #expect(PlanFootprints.shared.panels.isEmpty)
        // Ask's, Open Chat's and Talk to Chat's keys are Carbon's: no monitor, no timer, no poll.
        let files = try LunaSources.all().filter { ["AskController.swift", "AskVoice.swift", "ActionHotkeys.swift"].contains($0.name) }
        #expect(files.count == 3)
        for file in files {
            #expect(!file.contains("Timer"), "\(file.name) keeps a timer")
            #expect(!file.contains("addGlobalMonitor") && !file.contains("addLocalMonitor"), "\(file.name) keeps a monitor")
            #expect(!file.contains("TimelineView"), "\(file.name) asks for frames")
        }
        // Wired at launch, the test host's too: a typed message is offered to Ask.
        #expect(AssistantService.shared.actions != nil)
    }

    private var repoRoot: String {
        // LunaTests/Animation/IdleCostTests.swift -> apple/, the Xcode project root
        LunaSources.appRoot
            .path
    }
}
