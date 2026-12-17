import Testing
import AppKit
@testable import Luna
import LunaCore
import LunaDesign

/// A shortcut recorder listening holds every global shortcut Luna binds —
/// the island's, Writing's, every snapping key — so the combination pressed
/// reaches the recorder instead of firing; they come back when it stops,
/// whichever way it stops.
@MainActor
@Suite(.serialized)
struct KeyCaptureTests {

    /// What the shortcuts were told, in order.
    private func hold() -> (ShortcutSuspension, Box<[Bool]>) {
        let told = Box<[Bool]>([])
        return (ShortcutSuspension { told.value.append($0) }, told)
    }

    @Test func listeningSuspendsTheShortcutsAndStoppingBringsThemBack() {
        let (suspension, told) = hold()
        let capture = KeyCapture(suspension: suspension)
        capture.start { _ in }
        #expect(told.value == [true])
        #expect(suspension.isSuspended)
        capture.stop()
        #expect(told.value == [true, false])
        #expect(!suspension.isSuspended)
    }

    @Test func listeningAgainOrStoppingTwiceTellsTheShortcutsNothingNew() {
        let (suspension, told) = hold()
        let capture = KeyCapture(suspension: suspension)
        capture.start { _ in }
        capture.start { _ in }
        #expect(told.value == [true], "still one recorder listening")
        capture.stop()
        capture.stop()
        #expect(told.value == [true, false])
        KeyCapture(suspension: suspension).stop()
        #expect(told.value == [true, false], "a recorder that never listened lets go of nothing")
    }

    /// Two recorders at once: the shortcuts come back with the last one.
    @Test func theShortcutsComeBackWhenTheLastRecorderStops() {
        let (suspension, told) = hold()
        let a = KeyCapture(suspension: suspension), b = KeyCapture(suspension: suspension)
        a.start { _ in }
        b.start { _ in }
        a.stop()
        #expect(told.value == [true])
        b.stop()
        #expect(told.value == [true, false])
    }

    /// A recorder dropped while it listens — its view gone — lets go too.
    @Test func aRecorderLetGoWhileListeningBringsThemBack() {
        let (suspension, told) = hold()
        var capture: KeyCapture? = KeyCapture(suspension: suspension)
        capture?.start { _ in }
        capture = nil
        #expect(told.value == [true, false])
    }
}
