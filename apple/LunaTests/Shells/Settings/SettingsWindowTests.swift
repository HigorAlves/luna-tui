import Testing
import LunaCore
import SwiftUI
import AppKit
@testable import Luna
import LunaDesign

/// What Settings costs while nobody is looking at it: nothing at launch, and
/// nothing once its window has closed. The windows here are never put on screen.
@MainActor
@Suite(.serialized)
struct SettingsWindowTests {

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func increment() { lock.withLock { value += 1 } }
        var count: Int { lock.withLock { value } }
    }

    /// `Settings { SettingsView() }` built `SettingsView` — the login item's
    /// status, the Keychain cache — at every launch, window or no window.
    @Test func deferredContentIsNotBuiltUntilItsBodyIsAsked() {
        let built = Counter()
        let view = DeferredView {
            let _ = built.increment()
            Color.clear
        }
        #expect(built.count == 0, "declaring the scene must not build its content")

        _ = view.body
        #expect(built.count == 1)
    }

    /// A closed window that is kept keeps its whole SwiftUI graph: observers
    /// still registered, `TimelineView` canvases still drawing every frame.
    @Test(.tags(.ui)) func aClosedSettingsWindowLetsGoOfItsContent() async {
        let delegate = AppDelegate()
        weak var content: NSView?
        autoreleasepool {
            let hosting = NSHostingView(rootView: Text("Settings"))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
                                  styleMask: [.titled, .closable], backing: .buffered, defer: true)
            window.contentView = hosting
            content = hosting

            delegate.keepSettingsWindow(window)
            #expect(delegate.settingsWindow === window)
            #expect(window.isReleasedWhenClosed == false, "ARC owns the window, not AppKit's release-on-close")

            window.close()
        }
        // It lets go once `close` has returned, a turn of the main queue later.
        for _ in 0..<200 where content != nil { try? await Task.sleep(for: .milliseconds(10)) }

        #expect(delegate.settingsWindow == nil)
        #expect(content == nil, "the hosting view, and the SwiftUI graph under it, are released")
    }

    @Test(.tags(.ui)) func anotherWindowClosingLeavesSettingsAlone() async {
        let delegate = AppDelegate()
        let settings = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: true)
        settings.contentView = NSHostingView(rootView: Text("Settings"))
        delegate.keepSettingsWindow(settings)

        let other = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: true)
        other.isReleasedWhenClosed = false
        other.delegate = delegate
        other.close()
        try? await Task.sleep(for: .milliseconds(50))

        #expect(delegate.settingsWindow === settings)
        #expect(settings.contentView != nil)
        settings.close()
    }
}
