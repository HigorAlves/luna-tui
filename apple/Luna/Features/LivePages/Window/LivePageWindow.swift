import SwiftUI
import LunaDesign
import AppKit
import WebKit

/// A Live page in its own window (Labs: Session tools), as GxLivePage draws
/// it: the options as tabs, each drawn in its own sandboxed `WKWebView`, the
/// agent's pick marked, and Luna's own Pick button, the one way a pick goes
/// back. In the Dock while open (`DockPresence`). Never in the test host.
@MainActor
final class LivePageWindows: NSObject, NSWindowDelegate {
    static let shared = LivePageWindows()

    private var windows: [UUID: NSWindow] = [:]
    private let dock: DockPresence

    init(dock: DockPresence = .shared) {
        self.dock = dock
        super.init()
    }

    func open(_ page: LivePages.Page, from session: String) {
        if let w = windows[page.id] {
            NSApp.activate()
            w.makeKeyAndOrderFront(nil)
            return
        }
        guard !HookServer.isTestHost else { return }
        let hosting = NSHostingController(rootView: LivePageView(pageId: page.id, session: session)
            .tint(SettingsTheme.accent).lunaEnvironment())
        hosting.sizingOptions = []
        let win = NSWindow(contentViewController: hosting)
        win.styleMask = [.titled, .closable, .resizable, .miniaturizable]
        win.title = page.title
        win.contentMinSize = NSSize(width: 520, height: 420)
        win.setContentSize(NSSize(width: 900, height: 640))
        win.center()
        win.isReleasedWhenClosed = false
        win.delegate = self
        windows[page.id] = win
        dock.opened(win)
        NSApp.activate()
        win.makeKeyAndOrderFront(nil)
    }

    func close(_ page: UUID) { windows[page]?.close() }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              let id = windows.first(where: { $0.value === window })?.key else { return }
        windows[id] = nil
        dock.closed(window)
    }
}

/// The window's content: the title, the options as tabs, the page, the foot.
struct LivePageView: View {
    let pageId: UUID
    let session: String
    @Environment(LivePageStore.self) private var store
    @State private var shown: String?
    @State private var picking = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let page = store.page(pageId) {
            let current = shown ?? page.options.first(where: \.recommended)?.name ?? page.options.first?.name ?? ""
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("\(page.title) · from \(session)").font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    HStack(spacing: 6) {
                        ForEach(page.options, id: \.name) { option in
                            tab(option, current: current, pointed: store.highlighted[page.id] == option.name)
                        }
                        Spacer()
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 12)
                .overlay(alignment: .bottom) { Rectangle().fill(WindowChrome.hairline).frame(height: 1) }
                if let html = store.html(page, option: current) {
                    LiveWebView(html: html) { name in store.scriptPicked(page.id, name: name) }
                        .id(page.id.uuidString + current)
                } else {
                    ContentUnavailableView("This option is gone", systemImage: "doc.questionmark")
                }
                HStack(spacing: 8) {
                    Text(page.picked.map { "You picked \($0)." } ?? "Your pick goes back to the session as a message.")
                        .font(.system(size: 11.5)).foregroundStyle(.secondary)
                    Spacer()
                    Button("Ask for another") {
                        Task { await store.askForAnother(page.session) }
                    }
                    .buttonStyle(InspectorButtonStyle(tone: .grey))
                    Button("Pick \(Self.short(current))") {
                        picking = true
                        Task {
                            await store.pick(page.id, name: current)
                            picking = false
                            store.closeWindow(page.id)
                        }
                    }
                    .buttonStyle(InspectorButtonStyle(tone: .primary))
                    .disabled(picking || current.isEmpty)
                    .keyboardShortcut(.defaultAction)
                }
                .padding(.horizontal, 16).padding(.vertical, 12)
                .overlay(alignment: .top) { Rectangle().fill(WindowChrome.hairline).frame(height: 1) }
            }
            .background(SettingsTheme.page)
        } else {
            ContentUnavailableView("This page is gone", systemImage: "doc.questionmark")
        }
    }

    /// "A" from "A · Fade": the button's word.
    nonisolated static func short(_ name: String) -> String {
        name.components(separatedBy: " · ").first.map { $0.count <= 3 ? $0 : name } ?? name
    }

    private func tab(_ option: LivePages.Page.Choice, current: String, pointed: Bool) -> some View {
        let on = option.name == current
        return Button {
            withAnimation(Motion.select(reduceMotion)) { shown = option.name }
        } label: {
            HStack(spacing: 6) {
                Text(option.name).font(.system(size: 12, weight: on ? .semibold : .regular))
                if option.recommended {
                    Text("RECOMMENDED").font(.system(size: 9.5, weight: .bold)).foregroundStyle(on ? SettingsTheme.onAccent : SettingsTheme.accent)
                }
                if pointed { Image(systemName: "hand.point.left").font(.system(size: 10)).help("The page points at this one") }
            }
            .padding(.horizontal, 10).frame(height: 26)
            .foregroundStyle(on ? SettingsTheme.onAccent : Color.primary)
            .background(on ? SettingsTheme.accent : Color.primary.opacity(0.05), in: .rect(cornerRadius: 7, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

/// One option's page, sandboxed: a non-persistent data store, the content
/// rules blocking every load but the page's own, no file URL (loaded as a
/// string with no base), JavaScript on with `pick` its only bridge, no
/// navigation past the first load, no new windows, no downloads. A `pick`
/// the page posts only points at an option.
struct LiveWebView: NSViewRepresentable {
    let html: String
    let onScriptPick: @MainActor (String) -> Void

    func makeCoordinator() -> Guard { Guard(onScriptPick: onScriptPick) }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.mediaTypesRequiringUserActionForPlayback = .all
        config.userContentController.add(WeakPick(context.coordinator), name: "pick")
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.uiDelegate = context.coordinator
        view.allowsLinkPreview = false
        view.allowsBackForwardNavigationGestures = false
        view.allowsMagnification = false
        let document = LivePages.document(html)
        // Nothing loads until the rules are in: no rules, no page.
        LiveWebView.rules { list in
            guard let list else { return }
            view.configuration.userContentController.add(list)
            view.loadHTMLString(document, baseURL: nil)
        }
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {}

    static func dismantleNSView(_ view: WKWebView, coordinator: Guard) {
        view.configuration.userContentController.removeScriptMessageHandler(forName: "pick")
        view.stopLoading()
    }

    @MainActor private static var compiled: WKContentRuleList?

    /// The rule list, compiled once.
    @MainActor static func rules(_ done: @escaping @MainActor (WKContentRuleList?) -> Void) {
        if let compiled { return done(compiled) }
        WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "luna-live-pages",
                                                                encodedContentRuleList: LivePages.contentRules) { list, _ in
            Task { @MainActor in
                compiled = list
                done(list)
            }
        }
    }

    /// The page's delegate: what it may load, open and post.
    @MainActor final class Guard: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
        let onScriptPick: @MainActor (String) -> Void
        private var initialDone = false

        init(onScriptPick: @escaping @MainActor (String) -> Void) { self.onScriptPick = onScriptPick }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            let ok = LivePages.allowsNavigation(to: action.request.url, initialDone: initialDone,
                                                mainFrame: action.targetFrame?.isMainFrame ?? false)
            if ok { initialDone = true }
            return ok ? .allow : .cancel
        }

        func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
            response.canShowMIMEType ? .allow : .cancel
        }

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? { nil }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == "pick", let name = message.body as? String else { return }
            onScriptPick(name)
        }
    }

    /// The handler without the cycle WebKit's strong hold would make.
    @MainActor final class WeakPick: NSObject, WKScriptMessageHandler {
        weak var target: Guard?
        init(_ target: Guard) { self.target = target }
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            target?.userContentController(controller, didReceive: message)
        }
    }
}
