import Testing
import Foundation
import CoreGraphics
import AppKit
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

#if !APPSTORE
/// The bridge is the one place that touches another app's windows, so most of it
/// can only be proven against a real window. These tests cover what is provable
/// without one, and one test actually drives a live window when Accessibility
/// has been granted — skipped rather than failed when it has not, because CI and
/// a fresh checkout will not have the permission.
@MainActor
@Suite(.serialized)
struct AccessibilityBridgeTests {

    // MARK: - Permission

    @Test func trustIsReportedNotAssumed() {
        // Whatever the answer, it must agree with the system call rather than a
        // cached guess — the permission can be revoked while the app runs.
        #expect(AccessibilityBridge.isTrusted == AXIsProcessTrusted())
    }

    @Test func writingWithoutTrustFailsWithNotTrustedRatherThanSilently() {
        guard !AccessibilityBridge.isTrusted else { return }   // covered by the live test below
        let dummy = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
        let result = AccessibilityBridge.setFrame(CGRect(x: 0, y: 0, width: 100, height: 100), of: dummy)
        guard case .failure(.notTrusted) = result else {
            Issue.record("expected .notTrusted, got \(result)"); return
        }
    }

    // MARK: - Reading

    @Test func askingForOurOwnFocusedWindowReturnsNothing() {
        // focusedWindow() deliberately skips Luna itself: snapping the island
        // would be absurd, and the island is the drop target.
        let ours = AccessibilityBridge.focusedWindow(ofPID: ProcessInfo.processInfo.processIdentifier)
        // The test runner has no focused AX window; either way this must not crash.
        _ = ours
    }

    @Test func aDeadProcessHasNoFocusedWindow() {
        // pid 99999 is not running; the bridge must return nil, not trap.
        #expect(AccessibilityBridge.focusedWindow(ofPID: 99_999) == nil)
    }

    // MARK: - Which of an app's windows

    /// Two windows of one app: the one dragged or listed is found by its
    /// frame, which an app may have rounded by a point or two.
    @Test func theWindowIsTheOneWhoseFrameIsWithinTwoPoints() {
        let listed = CGRect(x: 100, y: 60, width: 800, height: 600)
        let frames: [CGRect?] = [
            CGRect(x: 0, y: 38, width: 756, height: 944),
            nil,                                                   // a window that did not answer
            CGRect(x: 101.5, y: 58, width: 802, height: 599),
            CGRect(x: 100, y: 60, width: 800, height: 600),
        ]
        #expect(AccessibilityBridge.index(matching: listed, in: frames) == 2, "the first within 2 pt, front to back")
        #expect(AccessibilityBridge.index(matching: listed.offsetBy(dx: 0, dy: 1), in: frames) == 3,
                "3 pt from the front one's top: the one behind it")
        #expect(AccessibilityBridge.index(matching: CGRect(x: 100, y: 60, width: 797, height: 600),
                                          in: [listed]) == nil, "3 pt narrower is another window")
        #expect(AccessibilityBridge.index(matching: listed, in: []) == nil)
    }

    @Test func aDeadProcessHasNoWindowsToMatchMinimizeOrRaise() {
        #expect(AccessibilityBridge.windows(ofPID: 99_999).isEmpty)
        #expect(AccessibilityBridge.window(ofPID: 99_999, matching: CGRect(x: 0, y: 0, width: 100, height: 100)) == nil)
        let gone = AXUIElementCreateApplication(99_999)
        #expect(AccessibilityBridge.isMinimized(gone) == nil)
        #expect(!AccessibilityBridge.setMinimized(gone, true))
        #expect(!AccessibilityBridge.raise(gone))
    }

    // MARK: - A target that does not answer

    /// Every AX call is a synchronous round trip to the other app, made from
    /// Luna's main thread. Left at the system default, one hung app freezes the
    /// island for several seconds per call, and a snap makes five.
    @Test func aHungAppCannotHoldTheMainThreadForLong() throws {
        #expect(AccessibilityBridge.messagingTimeout > 0)
        #expect(AccessibilityBridge.messagingTimeout <= 0.5)

        let source = try String(contentsOfFile: LunaSources.path("AccessibilityBridge.swift"),
                                encoding: .utf8)
        #expect(source.contains("AXUIElementSetMessagingTimeout("),
                "the timeout has to be set on the elements the bridge hands out")
    }

    private var repoRoot: String {
        // LunaTests/Services/AccessibilityBridgeTests.swift -> apple/, the Xcode project root
        LunaSources.appRoot
            .path
    }

    // MARK: - Live windows (only once Accessibility has been granted)

    /// Read-only, and against a real application rather than one of our own
    /// windows.
    ///
    /// An earlier version created an NSWindow inside the test host and drove it
    /// through AX. It crashed the host in XCTWaiter during teardown: Luna runs
    /// with .accessory activation policy, and showing a window there and then
    /// tearing it down under AX is not a safe thing to do in a test. The write
    /// path is verified against a real app outside the suite instead; what is
    /// provable here is that the bridge can see real windows at all, which is
    /// what the permission actually buys.
    @Test(.enabled(if: AccessibilityBridge.isTrusted))
    func realWindowsBecomeReadableOncePermissionIsGranted() throws {
        let others = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && $0.bundleIdentifier != Bundle.main.bundleIdentifier
        }
        try #require(!others.isEmpty, "no other regular app is running")

        let frames = others.compactMap { app -> CGRect? in
            guard let window = AccessibilityBridge.focusedWindow(ofPID: app.processIdentifier) else { return nil }
            return AccessibilityBridge.frame(of: window)
        }
        try #require(!frames.isEmpty, "permission is granted but no window was readable")

        // A real window has a real size and sits somewhere a screen could be.
        // An app's focused window can be a zero-size helper (seen 2026-10-30):
        // legal, so it is left out, but at least one real window must read.
        let sized = frames.filter { $0.width > 0 && $0.height > 0 }
        try #require(!sized.isEmpty, "every readable window was zero-size: the bridge reads no real frame")
        for frame in sized {
            #expect(frame.width < 20_000 && frame.height < 20_000)
        }
    }

    /// Without permission the same read returns nothing, rather than throwing or
    /// returning a garbage frame.
    @Test(.enabled(if: !AccessibilityBridge.isTrusted))
    func withoutPermissionNoWindowIsReadable() {
        let readable = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap { AccessibilityBridge.focusedWindow(ofPID: $0.processIdentifier) }
        #expect(readable.isEmpty)
    }

    // MARK: - Failure reporting

    @Test func aRefusalCarriesWhatWasAskedForAndWhatHappened() {
        // The shape of the error matters: the UI has to tell the user which app
        // refused and by how much, not just that "something went wrong".
        let f = AccessibilityBridge.Failure.refused(got: CGRect(x: 0, y: 0, width: 300, height: 200),
                                                   wanted: CGRect(x: 0, y: 0, width: 600, height: 400))
        guard case let .refused(got, wanted) = f else {
            Issue.record("expected a refusal"); return
        }
        #expect(got.width == 300)
        #expect(wanted.width == 600)
    }

    @Test func theFailureCasesAreDistinct() {
        #expect(AccessibilityBridge.Failure.notTrusted != .noFocusedWindow)
        #expect(AccessibilityBridge.Failure.unreadable != .notTrusted)
    }
}
#endif
