import Testing
import AppKit
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Settings' and the menu's buttons reach the delegate through `AppDelegate.shared`:
/// `NSApp.delegate` is SwiftUI's wrapper under `@NSApplicationDelegateAdaptor`, so
/// casting it to `AppDelegate` is always nil and the button did nothing.
@MainActor
@Suite(.tags(.ui))
struct AppDelegateTests {
    @Test func theLiveDelegateIsReachable() {
        #expect(AppDelegate.shared != nil)
        #expect(!(NSApp.delegate is AppDelegate), "if SwiftUI ever hands this class back, `shared` is no longer needed")
    }
}
