import AppKit
import ApplicationServices
import LunaRuntime

/// The window a chat's context names: its app, and the window itself by its
/// frame (y-down, Accessibility's) when it is known — the one the buddy was
/// dropped on, or the app's front window when Chat opened. "this" reads it,
/// and nothing else (`NotchChat.readTarget`).
struct PromptTarget: Sendable, Equatable {
    let app: WindowContextCapture.Target
    var frame: CGRect? = nil
}

/// What the chat is told about the window in front: its app, its title, and
/// the page's address when the app is a browser Luna knows how to ask.
/// Direct build only — a sandboxed app can read neither.
enum WindowContextCapture {

    /// What a capture needs to know of an app. Taken from the
    /// `NSRunningApplication` where it is held, so the capture itself can run
    /// anywhere.
    struct Target: Sendable, Equatable {
        let name: String
        let pid: pid_t
        let bundleId: String?

        init(name: String, pid: pid_t, bundleId: String?) {
            self.name = name
            self.pid = pid
            self.bundleId = bundleId
        }

        /// Nil for no app, or one with no name to show.
        init?(_ app: NSRunningApplication?) {
            guard let app, let name = app.localizedName else { return nil }
            self.init(name: name, pid: app.processIdentifier, bundleId: app.bundleIdentifier)
        }
    }

    /// The context of `app`'s window — usually the app that was in front
    /// before Luna. The title needs Accessibility; the address, permission to
    /// script the browser.
    ///
    /// Waits for that app to answer both, on the caller's thread: from the
    /// main actor, `capture(_:)` is the one that does not hold it.
    static func captureActive(from app: NSRunningApplication? = NSWorkspace.shared.frontmostApplication) -> PromptContext? {
        #if APPSTORE
        return nil
        #else
        return Target(app).map(read)
        #endif
    }

    /// The same capture for a caller that must not wait on another app's
    /// reply: opening the chat tab did, mid-transition. The window's title is
    /// read off the main thread. A browser's URL is asked off it too (by
    /// `osascript`, given up on after `addressTimeout`), once the tab's
    /// transition has run: a busy browser takes seconds to answer, and the
    /// main thread is the notch's.
    ///
    /// `readText` reads the window's text too (`WindowReader`): only for the
    /// user's own asking, Chat opened or the buddy dropped on the window.
    /// `frame` (y-down, the window list's) names the window when its app has
    /// several, as a drop does; else it is the app's focused one. A refused
    /// read says why under the chat's chip (`IslandState.windowTextNote`).
    /// Another app is never asked from the test host.
    static func capture(_ target: Target, readText: Bool = false, frame: CGRect? = nil) async -> PromptContext? {
        if readText { return await captureReading(target, frame: frame).context }
        #if APPSTORE
        return nil
        #else
        guard !HookServer.isTestHost else { return .window(appName: target.name, title: "", url: nil) }
        return await window(target, frame: frame, text: nil)
        #endif
    }

    /// The window `target` has in front, named for the chat's chip, and its
    /// frame (y-down, Accessibility's) so that "this" later reads that very
    /// window, not whichever the app has in front by then. Nothing of its
    /// text is read. Nil in the App Store build, which can ask no other app.
    static func captureNamed(_ target: Target) async -> (context: PromptContext, frame: CGRect?)? {
        #if APPSTORE
        return nil
        #else
        guard !HookServer.isTestHost else { return (.window(appName: target.name, title: "", url: nil), nil) }
        return await named(target, frame: nil, text: nil)
        #endif
    }

    /// The capture with its text, and how the read went: the chat's
    /// readWindow tool says a refusal in words. `selectionOnly` reads the
    /// selection and nothing else.
    static func captureReading(_ target: Target, frame: CGRect? = nil, selectionOnly: Bool = false,
                               state: IslandState? = nil) async
        -> (context: PromptContext?, read: Result<WindowText, WindowReader.Refusal>) {
        #if APPSTORE
        return (nil, .failure(.nothingToRead))
        #else
        guard !HookServer.isTestHost else { return (.window(appName: target.name, title: "", url: nil), .failure(.nothingToRead)) }
        let state = await MainActor.run { state ?? .shared }
        let neverRead = await MainActor.run { state.writing.neverRead }
        let read = await WindowReader.read(target, window: frame, neverRead: neverRead, selectionOnly: selectionOnly)
        let note = Self.note(for: read)
        await MainActor.run { state.windowTextNote = note }
        return (await window(target, frame: frame, text: try? read.get()), read)
        #endif
    }

    #if !APPSTORE
    /// The window's title off the main thread, then a browser's address.
    private static func window(_ target: Target, frame: CGRect?, text: WindowText?) async -> PromptContext {
        await named(target, frame: frame, text: text).context
    }

    /// The same, with the frame of the window it named.
    private static func named(_ target: Target, frame: CGRect?, text: WindowText?) async -> (context: PromptContext, frame: CGRect?) {
        let (title, found) = await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: windowTitleAndFrame(target, frame: frame)) }
        }
        var url: String?
        if let bundleId = target.bundleId, addressScript(bundleId: bundleId) != nil {
            try? await Task.sleep(for: pastTheTransition)
            url = await browserAddress(bundleId: bundleId)
        }
        return (.window(appName: target.name, title: title, url: url, text: text), frame ?? found)
    }
    #endif

    /// The line a read leaves under the chip: why it was refused, or nothing.
    /// A window with no text to read is common (Finder, a game) and says
    /// nothing; so does Luna's own, which a chat is never opened on.
    nonisolated static func note(for read: Result<WindowText, WindowReader.Refusal>) -> String? {
        switch read {
        case .success, .failure(.nothingToRead), .failure(.lunasOwn): nil
        case .failure(let refusal): refusal.note
        }
    }

    /// The browsers Luna knows by bundle id: their text is a page's.
    static var browserIDs: Set<String> { Set(browsers.keys) }

    /// The browsers whose front tab can be asked for its address: the name
    /// AppleScript knows each by, and what it calls the tab in front.
    private static let browsers: [String: (app: String, tab: String)] = [
        "com.apple.Safari": ("Safari", "current tab"),
        "com.google.Chrome": ("Google Chrome", "active tab"),
        "company.thebrowser.Browser": ("Arc", "active tab"),
        "org.mozilla.firefox": ("Firefox", "active tab"),
        "com.microsoft.edgemac": ("Microsoft Edge", "active tab"),
    ]

    /// Longer than a tab takes to change: 0.16 s out, then a 0.4 s spring in.
    static let pastTheTransition: Duration = .milliseconds(600)

    // MARK: - Private

    #if !APPSTORE
    /// Where a window's title and text are read: Accessibility waits for the
    /// other app.
    static let queue = DispatchQueue(label: "dev.higoralves.Luna.window-context", qos: .userInitiated)

    /// A window with no title and no URL is still a context: Accessibility
    /// denied, or a browser that would not say, leaves the app's name.
    private static func read(_ target: Target) -> PromptContext {
        .window(appName: target.name, title: windowTitle(target), url: browserURL(bundleId: target.bundleId))
    }

    /// The title of the window at `frame` when one is named, else of the
    /// app's focused window.
    private static func windowTitle(_ target: Target, frame: CGRect? = nil) -> String {
        windowTitleAndFrame(target, frame: frame).title
    }

    /// The title, and the frame, of the window at `frame` when one is named,
    /// else of the app's focused window.
    private static func windowTitleAndFrame(_ target: Target, frame: CGRect? = nil) -> (title: String, frame: CGRect?) {
        let window = frame.map { AccessibilityBridge.window(ofPID: target.pid, matching: $0) }
            ?? AccessibilityBridge.focusedWindow(ofPID: target.pid)
        return (window.flatMap(AccessibilityBridge.title(of:)) ?? "", window.flatMap(AccessibilityBridge.frame(of:)))
    }

    static func addressScript(bundleId: String) -> String? {
        browsers[bundleId].map { "tell application \"\($0.app)\" to return URL of \($0.tab) of front window" }
    }

    /// How long a browser has to say its address when asked off the main
    /// thread. A busy one (many tabs and windows) took five seconds to answer;
    /// asked on the main thread, that froze the notch each time the Chat tab
    /// came into view.
    static let addressTimeout: TimeInterval = 2

    /// The front tab's address, asked of the browser by `osascript` off the
    /// main thread (not `NSAppleScript`, which is main-thread only) and given
    /// up on after `addressTimeout`: a context with no address is still a
    /// context. Nil when it won't say.
    private static func browserAddress(bundleId: String?) async -> String? {
        guard let script = bundleId.flatMap(addressScript),
              let out = await LoginShell.run(URL(fileURLWithPath: "/usr/bin/osascript"), ["-e", script], path: nil,
                                             timeout: addressTimeout),
              out.exitCode == 0 else { return nil }
        let url = out.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return url.isEmpty ? nil : url
    }

    /// The same, for the one caller that already waits on the main actor
    /// (`captureActive`), with `NSAppleScript` as Apple wants it used.
    private static func browserURL(bundleId: String?) -> String? {
        guard let script = bundleId.flatMap(addressScript) else { return nil }
        var failure: NSDictionary?
        let answer = NSAppleScript(source: script)?.executeAndReturnError(&failure)
        return failure == nil ? answer?.stringValue : nil
    }
    #endif
}
