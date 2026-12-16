import Testing
import Foundation
import CoreGraphics
@testable import Luna
import LunaCore
import LunaDesign

/// A desk is every window's place, by app and by display, as shares of the
/// display's usable area: putting it back finds the same apps' windows and
/// moves them there, on whatever displays are connected now.
@Suite
struct DeskMatcherTests {

    // A laptop with a studio display to its right, raised: y-down, like the
    // window server.
    private let builtIn = DeskScreen(frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
                                     usable: CGRect(x: 0, y: 25, width: 1512, height: 944))
    private let studio = DeskScreen(frame: CGRect(x: 1512, y: -458, width: 2560, height: 1440),
                                    usable: CGRect(x: 1512, y: -433, width: 2560, height: 1400))

    private func w(_ id: CGWindowID, pid: pid_t, _ bundle: String?, _ name: String, _ bounds: CGRect,
                   layer: Int = 0) -> CandidateWindow {
        CandidateWindow(pid: pid, windowID: id, bundleId: bundle, ownerName: name, bounds: bounds, layer: layer)
    }

    private let xcode = "com.apple.dt.Xcode"
    private let safari = "com.apple.Safari"

    // MARK: - The displays' shape

    @Test func theSignatureIsSizesAndPlacesInDisplayOrder() {
        #expect(DisplayShape.signature([builtIn.frame, studio.frame]) == "1512x982@0,0|2560x1440@1512,-458")
    }

    @Test func theSameDisplaysInAnotherOrderHaveTheSameSignature() {
        #expect(DisplayShape.signature([studio.frame, builtIn.frame]) == DisplayShape.signature([builtIn.frame, studio.frame]))
    }

    @Test func movingADisplayChangesTheSignature() {
        let lowered = CGRect(x: 1512, y: 0, width: 2560, height: 1440)
        #expect(DisplayShape.signature([builtIn.frame, lowered]) != DisplayShape.signature([builtIn.frame, studio.frame]))
    }

    // MARK: - Capturing

    /// Xcode on the studio's left half, Safari on the laptop's left half and
    /// the studio's right half — front to back in that order.
    private var listed: [CandidateWindow] {
        [
            w(100, pid: 10, xcode, "Xcode", CGRect(x: 1512, y: -433, width: 1280, height: 1400)),
            w(200, pid: 20, safari, "Safari", CGRect(x: 0, y: 25, width: 756, height: 944)),
            w(300, pid: 30, "com.apple.dock", "Dock", CGRect(x: 0, y: 900, width: 1512, height: 82), layer: 20),
            w(201, pid: 20, safari, "Safari", CGRect(x: 2792, y: -433, width: 1280, height: 1400)),
            w(400, pid: 40, nil, "Unknown", CGRect(x: 100, y: 100, width: 300, height: 300)),
            w(500, pid: 50, "com.apple.Notes", "Notes", CGRect(x: 9000, y: 100, width: 300, height: 300)),
        ]
    }

    @Test func aCaptureKeepsEachWindowsShareAndDisplay() {
        let snap = DeskSnapshot.capture(listed, screens: [studio, builtIn])
        #expect(snap.displayShape == "1512x982@0,0|2560x1440@1512,-458")
        #expect(snap.windows == [
            .init(bundleId: xcode, appName: "Xcode", orderInApp: 0, displayIndex: 1, x: 0, y: 0, w: 0.5, h: 1, windowID: 100),
            .init(bundleId: safari, appName: "Safari", orderInApp: 0, displayIndex: 0, x: 0, y: 0, w: 0.5, h: 1, windowID: 200),
            .init(bundleId: safari, appName: "Safari", orderInApp: 1, displayIndex: 1, x: 0.5, y: 0, w: 0.5, h: 1, windowID: 201),
        ])
    }

    // MARK: - Putting it back

    /// The same apps, their windows somewhere else now.
    private var now: [CandidateWindow] {
        [
            w(210, pid: 21, safari, "Safari", CGRect(x: 300, y: 300, width: 800, height: 600)),
            w(110, pid: 11, xcode, "Xcode", CGRect(x: 100, y: 100, width: 900, height: 700)),
            w(211, pid: 21, safari, "Safari", CGRect(x: 400, y: 400, width: 800, height: 600)),
        ]
    }

    @Test func eachSavedWindowGoesToTheSameAppsWindowInTheSameOrder() {
        let snap = DeskSnapshot.capture(listed, screens: [builtIn, studio])
        let plan = DeskMatcher.plan(snap, running: now, screens: [builtIn, studio])
        #expect(plan.moves == [
            .init(pid: 11, windowID: 110, current: CGRect(x: 100, y: 100, width: 900, height: 700),
                  target: CGRect(x: 1512, y: -433, width: 1280, height: 1400)),
            .init(pid: 21, windowID: 210, current: CGRect(x: 300, y: 300, width: 800, height: 600),
                  target: CGRect(x: 0, y: 25, width: 756, height: 944)),
            .init(pid: 21, windowID: 211, current: CGRect(x: 400, y: 400, width: 800, height: 600),
                  target: CGRect(x: 2792, y: -433, width: 1280, height: 1400)),
        ])
        #expect(plan.missingApps.isEmpty)
    }

    @Test func savedWindowsBeyondThoseOpenAreSkipped() {
        let snap = DeskSnapshot.capture(listed, screens: [builtIn, studio])
        let plan = DeskMatcher.plan(snap, running: Array(now.prefix(2)), screens: [builtIn, studio])
        #expect(plan.moves.map(\.windowID) == [110, 210], "Safari's second saved window has no window to take it")
    }

    @Test func anAppWithNoWindowOpenIsMissing() {
        let snap = DeskSnapshot.capture(listed, screens: [builtIn, studio])
        let plan = DeskMatcher.plan(snap, running: now.filter { $0.bundleId != xcode }, screens: [builtIn, studio])
        #expect(plan.missingApps == [xcode])
        #expect(plan.moves.map(\.windowID) == [210, 211])
    }

    /// What putting a desk back reports it could not place: Xcode not open,
    /// and Safari's second window with no second Safari window to take it.
    @Test func theSavedWindowsNothingTakesAreNamed() {
        let snap = DeskSnapshot.capture(listed, screens: [builtIn, studio])
        let plan = DeskMatcher.plan(snap, running: [now[0]], screens: [builtIn, studio])
        #expect(plan.unmatched.map(\.appName) == ["Xcode", "Safari"])
        #expect(plan.unmatched.map(\.orderInApp) == [0, 1])
        #expect(DeskMatcher.plan(snap, running: now, screens: [builtIn, studio]).unmatched.isEmpty)
    }

    /// Held in memory — the windows before focus — a window is known by its
    /// number: Safari's two swapped places front to back since, and each
    /// still goes back where it was, not where the other was.
    @Test func aWindowKnownByItsNumberGoesBackWhereItWas() {
        let snap = DeskSnapshot.capture(listed, screens: [builtIn, studio])
        let reordered = [
            w(201, pid: 20, safari, "Safari", CGRect(x: 300, y: 300, width: 800, height: 600)),
            w(100, pid: 10, xcode, "Xcode", CGRect(x: 100, y: 100, width: 900, height: 700)),
            w(200, pid: 20, safari, "Safari", CGRect(x: 400, y: 400, width: 800, height: 600)),
        ]
        let plan = DeskMatcher.plan(snap, running: reordered, screens: [builtIn, studio])
        #expect(plan.moves.map(\.windowID) == [100, 200, 201])
        #expect(plan.moves.map(\.target) == [CGRect(x: 1512, y: -433, width: 1280, height: 1400),
                                             CGRect(x: 0, y: 25, width: 756, height: 944),
                                             CGRect(x: 2792, y: -433, width: 1280, height: 1400)])
    }

    /// A window closed since is stood in for by the app's next window no
    /// number took, in order: Safari 200 is gone, a new one is open in front.
    @Test func aWindowGoneSinceIsTakenByAnotherOfItsApp() {
        let snap = DeskSnapshot.capture(listed, screens: [builtIn, studio])
        let running = [
            w(202, pid: 20, safari, "Safari", CGRect(x: 300, y: 300, width: 800, height: 600)),
            w(201, pid: 20, safari, "Safari", CGRect(x: 400, y: 400, width: 800, height: 600)),
        ]
        let plan = DeskMatcher.plan(snap, running: running, screens: [builtIn, studio])
        #expect(plan.moves.map(\.windowID) == [202, 201])
        #expect(plan.moves.map(\.target) == [CGRect(x: 0, y: 25, width: 756, height: 944),
                                             CGRect(x: 2792, y: -433, width: 1280, height: 1400)])
        #expect(plan.unmatched.map(\.appName) == ["Xcode"])
    }

    /// A saved desk keeps no window number — it would mean nothing after a
    /// relaunch — so its windows go by order within their app.
    @Test func aSavedDeskGoesByOrderWithinTheApp() {
        var snap = DeskSnapshot.capture(listed, screens: [builtIn, studio])
        snap.windows = snap.windows.map { var w = $0; w.windowID = nil; return w }
        let reordered = [
            w(201, pid: 20, safari, "Safari", CGRect(x: 300, y: 300, width: 800, height: 600)),
            w(200, pid: 20, safari, "Safari", CGRect(x: 400, y: 400, width: 800, height: 600)),
        ]
        let plan = DeskMatcher.plan(snap, running: reordered, screens: [builtIn, studio])
        #expect(plan.moves.map(\.windowID) == [201, 200], "the front one takes the first saved")
    }

    @Test func onFewerDisplaysWindowsLandOnTheLastOneThereIs() {
        let snap = DeskSnapshot.capture(listed, screens: [builtIn, studio])
        let plan = DeskMatcher.plan(snap, running: now, screens: [builtIn])
        #expect(plan.moves.map(\.target) == [
            CGRect(x: 0, y: 25, width: 756, height: 944),     // Xcode: the studio's left half, on the laptop
            CGRect(x: 0, y: 25, width: 756, height: 944),
            CGRect(x: 756, y: 25, width: 756, height: 944),   // Safari 2: the studio's right half, on the laptop
        ])
    }

    @Test func displaysAreMatchedInDisplayOrderWhateverOrderTheyComeIn() {
        let snap = DeskSnapshot.capture(listed, screens: [builtIn, studio])
        let a = DeskMatcher.plan(snap, running: now, screens: [builtIn, studio])
        let b = DeskMatcher.plan(snap, running: now, screens: [studio, builtIn])
        #expect(a == b)
    }
}
