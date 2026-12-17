import Testing
import Foundation
import CoreGraphics
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// A window's text is read only when the user asks: Chat opened on it, or the
/// buddy dropped on it. Never Luna's own, never a never-read app, never a
/// password field.
@MainActor
struct WindowReaderTests {
    let never = WritingSettings.defaultNeverRead

    @Test func refusalsComeFirst() {
        #expect(WindowReader.refusal(bundleId: Bundle.main.bundleIdentifier, appName: "Luna", neverRead: never,
                                     trusted: true, focusedIsSecure: false, wantsSelection: false) == .lunasOwn)
        #expect(WindowReader.refusal(bundleId: "com.1password.1password", appName: "1Password", neverRead: never,
                                     trusted: true, focusedIsSecure: false, wantsSelection: false) == .neverRead("1Password"))
        #expect(WindowReader.refusal(bundleId: "com.apple.Safari", appName: "Safari", neverRead: never,
                                     trusted: false, focusedIsSecure: false, wantsSelection: false) == .notTrusted)
        #expect(WindowReader.refusal(bundleId: "com.apple.Safari", appName: "Safari", neverRead: never,
                                     trusted: true, focusedIsSecure: true, wantsSelection: true) == .secureField)
        #expect(WindowReader.refusal(bundleId: "com.apple.Safari", appName: "Safari", neverRead: never,
                                     trusted: true, focusedIsSecure: false, wantsSelection: false) == nil)
    }

    /// Luna's own window first, then the never-read list, then the
    /// permission: each refusal says the most specific reason.
    @Test func theOrderOfRefusals() {
        #expect(WindowReader.refusal(bundleId: Bundle.main.bundleIdentifier, appName: "Luna", neverRead: never,
                                     trusted: false, focusedIsSecure: true, wantsSelection: true) == .lunasOwn)
        #expect(WindowReader.refusal(bundleId: "com.1password.1password", appName: "1Password", neverRead: never,
                                     trusted: false, focusedIsSecure: true, wantsSelection: true) == .neverRead("1Password"))
        #expect(WindowReader.refusal(bundleId: "com.apple.Safari", appName: "Safari", neverRead: never,
                                     trusted: false, focusedIsSecure: true, wantsSelection: true) == .notTrusted)
        // A whole-window read walks past the password field instead.
        #expect(WindowReader.refusal(bundleId: "com.apple.Safari", appName: "Safari", neverRead: never,
                                     trusted: true, focusedIsSecure: true, wantsSelection: false) == nil)
    }

    @Test func eachRefusalHasItsQuietLine() {
        #expect(WindowReader.Refusal.secureField.note == "Luna doesn't read password fields.")
        #expect(WindowReader.Refusal.neverRead("1Password").note == "Luna doesn't read 1Password.")
        for refusal in [WindowReader.Refusal.lunasOwn, .notTrusted, .nothingToRead] { #expect(!refusal.note.isEmpty) }
    }

    @Test func whatKindOfTextItIs() {
        #expect(WindowReader.kind(bundleId: "com.apple.Safari", rootRole: "AXWebArea", hasSelection: false) == .page)
        #expect(WindowReader.kind(bundleId: "com.google.Chrome", rootRole: "AXWindow", hasSelection: false) == .page)
        #expect(WindowReader.kind(bundleId: "com.example.Electron", rootRole: "AXWebArea", hasSelection: false) == .page)
        #expect(WindowReader.kind(bundleId: "com.microsoft.VSCode", rootRole: "AXWindow", hasSelection: false) == .code)
        #expect(WindowReader.kind(bundleId: "com.apple.dt.Xcode", rootRole: "AXWindow", hasSelection: false) == .code)
        #expect(WindowReader.kind(bundleId: "com.jetbrains.intellij", rootRole: "AXWindow", hasSelection: false) == .code)
        #expect(WindowReader.kind(bundleId: "com.apple.TextEdit", rootRole: "AXWindow", hasSelection: false) == .document)
        #expect(WindowReader.kind(bundleId: nil, rootRole: "AXWindow", hasSelection: false) == .document)
        #expect(WindowReader.kind(bundleId: "com.apple.Safari", rootRole: "AXWebArea", hasSelection: true) == .selection)
    }

    /// The buddy dropped on a window that is not the app's focused one: the
    /// focused element's selection, and its password check, are another
    /// window's, so the dropped-on window is walked instead. Chat opened on
    /// the focused window reads its focus as before.
    @Test func theSelectionIsTheDroppedOnWindowsOnly() {
        final class Window {}
        let dropped = Window(), other = Window()
        let same: (AnyObject, AnyObject) -> Bool = { $0 === $1 }
        #expect(WindowReader.focusCounts(byFrame: false, focusIsIn: other, reading: dropped, same: same))
        #expect(WindowReader.focusCounts(byFrame: true, focusIsIn: dropped, reading: dropped, same: same))
        #expect(!WindowReader.focusCounts(byFrame: true, focusIsIn: other, reading: dropped, same: same))
        #expect(!WindowReader.focusCounts(byFrame: true, focusIsIn: nil, reading: dropped, same: same))
        #expect(!WindowReader.focusCounts(byFrame: true, focusIsIn: dropped, reading: nil, same: same))
    }

    @Test func nothingIsReadInTests() async {
        let target = WindowContextCapture.Target(name: "Safari", pid: 1, bundleId: "com.apple.Safari")
        #expect(await WindowReader.read(target, window: nil, neverRead: never) == .failure(.nothingToRead))
        #expect(await WindowReader.read(target, window: CGRect(x: 0, y: 0, width: 800, height: 600), neverRead: never)
                == .failure(.nothingToRead))
    }

    /// The chat's capture with text asked for still reads nothing of another
    /// app here: the app's name, no title, no text.
    @Test func aCaptureWithTextReadsNothingInTests() async {
        let target = WindowContextCapture.Target(name: "Safari", pid: 1, bundleId: "com.apple.Safari")
        #expect(await WindowContextCapture.capture(target, readText: true) == .window(appName: "Safari", title: "", url: nil, text: nil))
    }

    @Test func readOnlyOnRequest() throws {
        let callers = try LunaSources.files(containing: "WindowReader.read(").map(\.name)
        #expect(Set(callers).subtracting(["WindowReader.swift"]) == ["WindowContextCapture.swift"])

        let captures = try LunaSources.files(containing: "WindowContextCapture.capture")
        // ChatDeck names the window in front as the chat comes into view
        // (`captureNamed`: its name and frame, never its text).
        #expect(Set(captures.map(\.name)).isSubset(of: ["IslandHeader.swift", "BuddyDrag.swift", "ChatTools.swift",
                                                         "ChatDeck.swift", "WindowContextCapture.swift"]))
        // Chat opened, or the buddy dropped: never a timer, an observer or the poll loop.
        for file in captures where file.name != "WindowContextCapture.swift" {
            for site in LunaSources.enclosing("WindowContextCapture.capture", in: file) {
                #expect(!site.timer, "\(file.name) reads a window from a timer")
                for word in ["poll", "observe", "tick", "Tick"] {
                    #expect(!site.function.contains(word), "\(file.name).\(site.function) reads a window on its own")
                }
            }
        }
    }

    @Test(.tags(.ui)) func aRefusalIsSaidUnderTheChipAndANewChatClearsIt() {
        let state = IslandState.shared
        let saved = (state.windowTextNote, state.promptContext)
        defer { (state.windowTextNote, state.promptContext) = saved }
        state.windowTextNote = WindowReader.Refusal.secureField.note
        state.newChat()
        #expect(state.windowTextNote == nil)
    }
}
