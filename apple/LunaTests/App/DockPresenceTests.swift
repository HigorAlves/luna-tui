import Testing
import AppKit
@testable import Luna
import LunaCore
import LunaDesign

/// Luna is in the Dock only while one of its windows is open.
@MainActor
struct DockPresenceTests {
    @Test func inTheDockOnlyWithAWindowOpen() {
        #expect(DockPresence.policy(openWindows: 0) == .accessory)
        #expect(DockPresence.policy(openWindows: 1) == .regular)
        #expect(DockPresence.policy(openWindows: 2) == .regular)
    }

    @Test func followsTheWindows() {
        var applied: [NSApplication.ActivationPolicy] = []
        let dock = DockPresence { applied.append($0) }
        let settings = NSWindow(), agents = NSWindow()
        dock.opened(settings)
        dock.opened(settings)          // brought to front again: still one window
        dock.opened(agents)
        dock.closed(settings)
        #expect(applied == [.regular], "a change only when the count crosses zero")
        dock.closed(agents)
        #expect(applied == [.regular, .accessory])
    }

    @Test func closingAWindowItNeverSawChangesNothing() {
        var applied: [NSApplication.ActivationPolicy] = []
        let dock = DockPresence { applied.append($0) }
        dock.closed(NSWindow())
        #expect(applied.isEmpty)
    }

    /// Sparkle's update window is not Luna's to open; the updater stands in for it.
    @Test func anOwnerThatIsNotAWindowCountsToo() {
        var applied: [NSApplication.ActivationPolicy] = []
        let dock = DockPresence { applied.append($0) }
        let updater = NSObject()
        dock.opened(updater)
        #expect(applied == [.regular])
        dock.closed(updater)
        #expect(applied == [.regular, .accessory])
    }
}
