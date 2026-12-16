import Testing
import Foundation
import ApplicationServices
@testable import Luna
import LunaCore
import LunaDesign

#if !APPSTORE
/// An observer is the one thing snapping leaves running between moves, so it
/// must be gone when its windows are: nothing may keep calling into Luna for
/// an app no longer linked or ruled. What the app reports needs a real window
/// and the permission; what the observer leaves behind does not.
@MainActor
@Suite(.serialized)
struct AXWindowObserverTests {

    private let names: Set<String> = [kAXWindowMovedNotification, kAXWindowResizedNotification]
    private let pid = ProcessInfo.processInfo.processIdentifier

    private func onMainLoop(_ source: CFRunLoopSource) -> Bool {
        CFRunLoopContainsSource(CFRunLoopGetMain(), source, .commonModes)
    }

    @Test func itListensOnTheMainRunLoopUntilInvalidated() throws {
        let observer = try #require(AXWindowObserver(pid: pid, notifications: names) { _, _ in })
        #expect(observer.pid == pid)
        #expect(observer.notifications == names)
        let source = try #require(observer.runLoopSource)
        #expect(onMainLoop(source), "callbacks arrive on the main thread, which is what makes them main-actor")

        observer.invalidate()
        #expect(!onMainLoop(source))
        #expect(!observer.isObserving)
        #expect(observer.runLoopSource == nil)
        observer.invalidate()   // twice is harmless
    }

    @Test func droppingItRemovesItFromTheRunLoop() throws {
        var observer = AXWindowObserver(pid: pid, notifications: names) { _, _ in }
        let source = try #require(observer?.runLoopSource)
        weak var gone = observer
        #expect(onMainLoop(source))

        observer = nil
        #expect(gone == nil)
        #expect(!onMainLoop(source), "deinit takes its source off the run loop")
    }

    /// Every element a notification brings gets the bridge's short wait
    /// before anything reads it: left at the system's, a hung app would hold
    /// the main thread for seconds on the first read of a window it reported.
    @Test func eachElementItBringsWaitsNoLongerThanTheBridgeSays() throws {
        let log = Box<[String]>([])
        let observer = try #require(AXWindowObserver(pid: pid, notifications: names,
                                                     limit: { _ in log.value.append("limit") }) { _, name in
            log.value.append(name)
        })
        observer.receive(AXUIElementCreateApplication(pid), kAXWindowMovedNotification)
        #expect(log.value == ["limit", kAXWindowMovedNotification], "limited first, then read")
    }

    /// Invalidated, it hears nothing more from a window either.
    @Test func onceInvalidatedNoWindowCanBeAskedToSpeak() throws {
        let observer = try #require(AXWindowObserver(pid: pid, notifications: names) { _, _ in })
        observer.invalidate()
        #expect(!observer.add(kAXUIElementDestroyedNotification, on: AXUIElementCreateApplication(pid)))
        observer.remove(kAXUIElementDestroyedNotification, on: AXUIElementCreateApplication(pid))   // harmless
    }

    @Test func aNotificationReachesTheCallbackWithItsWindowAndName() throws {
        let seen = Box<[String]>([])
        let observer = try #require(AXWindowObserver(pid: pid, notifications: names) { _, name in
            seen.value.append(name)
        })
        let window = AXUIElementCreateApplication(pid)
        observer.receive(window, kAXWindowMovedNotification)
        #expect(seen.value == [kAXWindowMovedNotification])

        observer.invalidate()
        observer.receive(window, kAXWindowResizedNotification)
        #expect(seen.value == [kAXWindowMovedNotification], "nothing after it was invalidated")
    }
}
#endif
