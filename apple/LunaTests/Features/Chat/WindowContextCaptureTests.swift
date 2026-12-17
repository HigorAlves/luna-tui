import Testing
import Foundation
import CoreGraphics
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Opening the chat reads the window the user was looking at: the app is
/// asked through Accessibility, a browser through AppleScript. Both were
/// waited for on the main thread, at the tab switch. The capture now runs off
/// it and the context is published when it lands.
///
/// These drive `attachContext` with a capture of their own: the real one
/// would question whatever app the person running the tests has in front.
@MainActor
@Suite(.serialized, .tags(.ui))
struct WindowContextCaptureTests {

    private let safari = PromptContext.window(appName: "Safari", title: "Luna", url: "https://example.com")
    private let front = WindowContextCapture.Target(name: "Safari", pid: 7, bundleId: "com.apple.Safari")
    private let frame = CGRect(x: 10, y: 40, width: 1200, height: 800)
    private var named: PromptContext { .window(appName: "Safari", title: "", url: nil) }

    /// A capture that answers when the test lets it.
    private func gated(_ result: PromptContext?, frame: CGRect? = nil)
    -> (capture: (WindowContextCapture.Target) async -> (context: PromptContext, frame: CGRect?)?, release: () -> Void) {
        let (stream, gate) = AsyncStream<Void>.makeStream()
        return ({ _ in for await _ in stream { break }; return result.map { ($0, frame) } }, { gate.yield() })
    }

    private func withCleanChat(_ body: (IslandState) async -> Void) async {
        let state = IslandState.shared, saved = (state.promptContext, state.promptTarget)
        defer { (state.promptContext, state.promptTarget) = saved }
        state.promptContext = nil
        await body(state)
    }

    /// The chip names the app at once, and "this" would read that app from
    /// then on; the title and the window's frame follow when it answers.
    @Test func theChatDoesNotWaitForItsContext() async {
        await withCleanChat { state in
            let (capture, release) = gated(safari, frame: frame)
            let landing = state.attachContext(front, capture: capture)
            #expect(state.promptContext == named, "the caller has gone on to open the tab, the app named")
            #expect(state.promptTarget == PromptTarget(app: front))

            release()
            await landing?.value
            #expect(state.promptContext == safari)
            #expect(state.promptTarget == PromptTarget(app: front, frame: frame), "that very window, by its frame")
        }
    }

    /// A file dropped, or a window dragged in, while the capture was out.
    @Test func aContextThatArrivedFirstIsKept() async {
        await withCleanChat { state in
            let (capture, release) = gated(safari)
            let landing = state.attachContext(front, capture: capture)
            let file = PromptContext.file(name: "contract.pdf", fileURL: nil)
            state.promptContext = file

            release()
            await landing?.value
            #expect(state.promptContext == file)
            #expect(state.promptTarget == nil, "a file has no window to read")
        }
    }

    /// Accessibility denied to the point of nothing, a capture that failed:
    /// the app's name stays, and "this" still reads only that app.
    @Test func aFailedCaptureLeavesTheAppsName() async {
        await withCleanChat { state in
            let (capture, release) = gated(nil)
            let landing = state.attachContext(front, capture: capture)
            release()
            await landing?.value
            #expect(state.promptContext == named && state.promptTarget?.app == front)
        }
    }

    @Test func noAppInFrontNamesNothing() async {
        await withCleanChat { state in
            #expect(state.attachContext(nil, capture: { _ in (self.safari, nil) }) == nil)
            #expect(state.promptContext == nil)
        }
    }

    @Test func aChatThatHasAContextAsksForNoOther() async {
        await withCleanChat { state in
            let file = PromptContext.file(name: "contract.pdf", fileURL: nil)
            state.promptContext = file
            #expect(state.attachContext(front, capture: { _ in (self.safari, nil) }) == nil, "nothing is captured")
            #expect(state.promptContext == file)
        }
    }

    /// The target goes with a window of its own app only: a file, no
    /// context or another app's window leaves it behind.
    @Test func theTargetFollowsItsContext() async {
        await withCleanChat { state in
            state.promptContext = named
            state.promptTarget = PromptTarget(app: front)
            state.promptContext = safari
            #expect(state.promptTarget?.app == front, "the same app's window, its title in")
            state.promptContext = .window(appName: "Mail", title: "Inbox", url: nil)
            #expect(state.promptTarget == nil)
        }
    }

    @Test func noAppIsNothingToCapture() {
        #expect(WindowContextCapture.Target(nil) == nil)
        #expect(WindowContextCapture.captureActive(from: nil) == nil)
    }

    #if !APPSTORE
    /// A busy browser took five seconds to answer; asked on the main thread that froze the
    /// notch each time Chat came into view. The ask is bounded, and off the main thread.
    @Test func aBrowserHasOnlyAMomentToSayItsAddress() {
        #expect(WindowContextCapture.addressTimeout <= 3)
    }

    /// Each browser is asked in its own words: Safari's front tab is the
    /// "current" one, every other's the "active" one.
    @Test func eachBrowserIsAskedForItsFrontTabsAddress() {
        #expect(WindowContextCapture.addressScript(bundleId: "com.apple.Safari")
                == #"tell application "Safari" to return URL of current tab of front window"#)
        #expect(WindowContextCapture.addressScript(bundleId: "company.thebrowser.Browser")
                == #"tell application "Arc" to return URL of active tab of front window"#)
        #expect(WindowContextCapture.addressScript(bundleId: "com.microsoft.edgemac")
                == #"tell application "Microsoft Edge" to return URL of active tab of front window"#)
        #expect(WindowContextCapture.addressScript(bundleId: "com.apple.Terminal") == nil)
    }
    #endif
}
