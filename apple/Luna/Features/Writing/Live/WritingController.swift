import AppKit
import SwiftUI
import Observation

/// ⌃⌥W from end to end: which text, then the card next to it (or the
/// notch), its keys, and its going. The card's window exists only while a
/// polish is open; nothing here runs while idle.
@MainActor
@Observable
final class WritingController {
    static let shared = WritingController()

    let service: WritingService
    /// Opens the island on a view, for "Show suggestions: In the notch". Set at launch.
    var openInNotch: ((IslandView) -> Void)?
    var closeNotch: (() -> Void)?

    private var panel: PolishPanel?
    private var anchor: CardPlacement.Anchor = .pointer(.zero)
    private var cardSize: CGSize = .zero
    private var shownInNotch = false
    private var monitors: [Any] = []
    private var activation: NSObjectProtocol?
    private var noticeTask: Task<Void, Never>?

    @ObservationIgnored private let state: IslandState
    @ObservationIgnored private let speak: SpeakController

    init(service: WritingService = .shared, state: IslandState = .shared, speak: SpeakController = .shared) {
        self.service = service
        self.state = state
        self.speak = speak
        service.onClose = { [weak self] in self?.dismiss() }
    }

    private var settings: WritingSettings { state.writing }

    // MARK: - Starting

    /// ⌃⌥W: the selection in the app in front, else what the user copied.
    func startPolish() {
        guard service.session == nil else { service.close(); return }
        let app = NSWorkspace.shared.frontmostApplication
        let isLuna = app?.bundleIdentifier == Bundle.main.bundleIdentifier
        let target = isLuna ? state.lastExternalApp : app
        let neverRead = target?.bundleIdentifier.map { settings.neverRead.contains($0) } ?? false

        var trusted = false, secure = false
        var selection: String?
        var bounds: CGRect?
        #if !APPSTORE
        trusted = AccessibilityBridge.isTrusted && !isLuna
        if trusted, !neverRead, let target, let element = SelectionBridge.focusedElement(of: target) {
            secure = SelectionBridge.isSecure(element)
            if !secure {
                selection = SelectionBridge.selectedText(element)
                bounds = SelectionBridge.selectionBounds(element)
                // Unreadable outside a text control: never ⌘C there, read the clipboard instead.
                if selection == nil, !SelectionBridge.isTextLike(element) { selection = "" }
            }
        } else if trusted {
            // No focused element to read or copy from: the clipboard.
            selection = ""
        }
        #endif

        // The clipboard is read only when the selection doesn't decide it:
        // macOS may ask the user about a read, and it should never be for nothing.
        var step = TextSource.decide(axTrusted: trusted, neverRead: neverRead, secureField: secure,
                                     selection: selection, clipboard: nil)
        var clipboard: String?
        if step == .nothing {
            clipboard = ClipboardGuard.readableText(neverRead: settings.neverRead)
            step = TextSource.decide(axTrusted: trusted, neverRead: neverRead, secureField: secure,
                                     selection: selection, clipboard: clipboard)
        }
        let base = SourcedText(text: "", origin: .clipboard, appName: target?.localizedName,
                               bundleId: target?.bundleIdentifier, processId: target?.processIdentifier, anchor: bounds)

        switch step {
        case .useSelection:
            open(with: base.with(text: selection ?? "", origin: .selection))
        case .copySelection:
            Task {
                #if !APPSTORE
                let copied = await SelectionBridge.copySelection(neverRead: settings.neverRead)
                #else
                let copied: String? = nil
                #endif
                if let copied, !copied.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    open(with: base.with(text: copied, origin: .copiedSelection))
                } else if let clip = ClipboardGuard.readableText(neverRead: settings.neverRead),
                          !clip.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, clip.count <= TextSource.maxLength {
                    open(with: base.with(text: clip, origin: .clipboard))
                } else {
                    notice(Self.nothingMessage(trusted: trusted))
                }
            }
        case .useClipboard:
            open(with: base.with(text: clipboard ?? "", origin: .clipboard))
        case .nothing:
            notice(ClipboardGuard.isPrivate(neverRead: settings.neverRead)
                   ? "Luna doesn't read what a password manager copied." : Self.nothingMessage(trusted: trusted))
        case .refused(.secureField):
            notice("Luna doesn't read password fields.")
        case .refused(.neverRead):
            notice("Luna doesn't read \(target?.localizedName ?? "this app"). Settings → Writing lists the apps it skips.")
        case .refused(.tooLong):
            notice("That's too long to check here: about ten pages at most.")
        }
    }

    /// Right-click → Services → Polish with Luna.
    func startPolish(serviceText text: String) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let app = NSWorkspace.shared.frontmostApplication
        open(with: SourcedText(text: String(text.prefix(TextSource.maxLength)), origin: .service,
                               appName: app?.localizedName, bundleId: app?.bundleIdentifier,
                               processId: app?.processIdentifier))
    }

    nonisolated static func nothingMessage(trusted: Bool) -> String {
        #if APPSTORE
        "Copy some text, then press ⌃⌥W."
        #else
        trusted ? "Select or copy some text, then press ⌃⌥W."
                : "Copy some text, then press ⌃⌥W. To polish a selection, allow Luna in Settings → Writing."
        #endif
    }

    private func open(with source: SourcedText) {
        noticeTask?.cancel()
        service.polish(source)
        if settings.showIn == .notch, let openInNotch {
            shownInNotch = true
            installKeyMonitor()
            openInNotch(.write)
        } else {
            showCard(anchor: source.anchor.map(CardPlacement.Anchor.selection) ?? .pointer(NSEvent.mouseLocation))
        }
    }

    // MARK: - The keys

    func handle(_ key: PolishKey) {
        switch key {
        case .up: service.move(-1)
        case .down: service.move(1)
        case .toggle: service.toggleFocused()
        case .switchMode: service.switchMode()
        case .tone(let index): service.pickTone(index)
        case .previousVersion: service.showVersion(-1)
        case .nextVersion: service.showVersion(1)
        case .anotherVersion: service.anotherVersion()
        case .close: service.close()
        case .copy:
            service.copyResult()
            notice("Copied.", for: .seconds(1.2))
        case .pasteHere:
            Task {
                if await !service.pasteHere() { notice("Copied: press ⌘V to paste it.", for: .seconds(1.8)) }
            }
        case .replace:
            let replaces = service.session?.source.replacesInPlace ?? false
            Task {
                switch await service.replace() {
                case .replaced: break
                case .copied: notice(replaces ? "Copied." : "Copied: press ⌘V to paste it.", for: .seconds(1.6))
                case .stale: notice("The selection changed, so the result is on your clipboard.")
                }
            }
        }
    }

    // MARK: - The card

    private func showCard(anchor: CardPlacement.Anchor) {
        self.anchor = anchor
        let panel = self.panel ?? PolishPanel()
        self.panel = panel
        panel.onKey = { [weak self] key in self?.handle(key) }
        panel.rewriting = { [weak self] in
            if case .rewrite = self?.service.session?.mode { return true }
            return false
        }
        let card = PolishCardView(service: service, look: settings.look, act: { [weak self] key in self?.handle(key) })
            .fixedSize()
            .onGeometryChange(for: CGSize.self) { $0.size } action: { [weak self] size in self?.place(size) }
        let host = NSHostingView(rootView: AnyView(card.lunaEnvironment()))
        host.sizingOptions = [.intrinsicContentSize]
        panel.contentView = host
        place(host.fittingSize)
        panel.orderFrontRegardless()
        panel.makeKey()
        watchForTheWayOut()
    }

    /// Where the card goes for its size: the panel holds the card and its shadow's margin.
    private func place(_ size: CGSize) {
        guard let panel, size.width > 0, size.height > 0, size != cardSize || !panel.isVisible else { return }
        cardSize = size
        let m = PolishCardView.shadowMargin
        let card = CGSize(width: size.width - 2 * m, height: size.height - 2 * m)
        let origin = CardPlacement.origin(for: card, anchor: anchor, screens: DesktopSpace.current.screens)
        panel.setFrame(CGRect(x: origin.x - m, y: origin.y - m, width: size.width, height: size.height), display: true)
    }

    /// A click anywhere else, or another app coming forward, closes the card.
    private func watchForTheWayOut() {
        stopWatching()
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.service.close() }
        }) { monitors.append(monitor) }
        activation = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.service.close() }
        }
    }

    private func stopWatching() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        if let activation { NSWorkspace.shared.notificationCenter.removeObserver(activation) }
        activation = nil
    }

    /// The notch takes the keys while it shows the polish.
    private func installKeyMonitor() {
        stopWatching()
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            let code = event.keyCode, modifiers = event.modifierFlags
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self, self.shownInNotch, self.service.session != nil else { return false }
                let rewriting: Bool = if case .rewrite = self.service.session?.mode { true } else { false }
                guard let key = PolishKey.from(keyCode: code, modifiers: modifiers, rewriting: rewriting) else { return false }
                self.handle(key)
                return true
            }
            return handled ? nil : event
        }) { monitors.append(monitor) }
    }

    /// The session ended: the card goes, or the notch closes.
    private func dismiss() {
        stopWatching()
        panel?.orderOut(nil)
        panel?.contentView = nil
        cardSize = .zero
        if shownInNotch {
            shownInNotch = false
            closeNotch?()
        }
    }

    // MARK: - A line

    /// A short card at the pointer that goes by itself.
    func notice(_ message: String, for duration: Duration = .seconds(2.6)) {
        noticeTask?.cancel()
        let panel = self.panel ?? PolishPanel()
        self.panel = panel
        panel.onKey = { [weak self] _ in self?.hideNotice() }
        let host = NSHostingView(rootView: AnyView(PolishNoticeView(message: message, look: settings.look).fixedSize().lunaEnvironment()))
        panel.contentView = host
        let size = host.fittingSize
        let m = PolishCardView.shadowMargin
        let origin = CardPlacement.origin(for: CGSize(width: size.width - 2 * m, height: size.height - 2 * m),
                                          anchor: .pointer(NSEvent.mouseLocation), screens: DesktopSpace.current.screens)
        panel.setFrame(CGRect(x: origin.x - m, y: origin.y - m, width: size.width, height: size.height), display: true)
        panel.orderFrontRegardless()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            self?.hideNotice()
        }
    }

    private func hideNotice() {
        noticeTask?.cancel()
        guard service.session == nil else { return }
        panel?.orderOut(nil)
        panel?.contentView = nil
    }
}

// MARK: - Speak

extension WritingController {
    /// The talk key went down: a take, in the notch. Practice when the notch
    /// already shows a practice; dictation otherwise. While Ask Luna's take
    /// has the microphone, nothing: its listening view stays.
    func speakDown() {
        guard !speak.microphoneIsBusy else { return }
        let practising = state.view == .speak && state.mode == .expanded && speak.mode == .practice
        openInNotch?(.speak)
        Task { await speak.begin(mode: practising ? .practice : .dictate) }
    }

    func speakUp() {
        Task { await speak.finish() }
    }

    /// Menu bar → Practice Speaking…
    func openPractice() {
        speak.startPractice()
        openInNotch?(.speak)
    }

    /// Dictation, where the caret was: typed in through Accessibility, else
    /// pasted; the App Store build copies it. The notch goes first, so the
    /// app the take was for is the one in front.
    func insertDictation() async {
        closeNotch?()
        let landed = await speak.insert { text, app in
            #if APPSTORE
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            return false
            #else
            if let app, let element = SelectionBridge.focusedElement(of: app), SelectionBridge.insertAtCaret(element, text) {
                return true
            }
            // Pasted only into the app the take was for, once it's in front; else copied.
            guard let app, await SelectionBridge.paste(text, into: app) else {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                return false
            }
            return true
            #endif
        }
        if !landed { notice("Copied: press ⌘V to paste it.", for: .seconds(1.8)) }
    }

    func copySpoken() {
        guard let text = speak.resultText else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        notice("Copied.", for: .seconds(1.2))
    }
}

extension SourcedText {
    func with(text: String, origin: TextOrigin) -> SourcedText {
        var copy = self
        copy.text = text
        copy.origin = origin
        return copy
    }
}
