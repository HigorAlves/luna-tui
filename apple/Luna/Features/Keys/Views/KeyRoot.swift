import SwiftUI
import LunaDesign
import AppKit

extension EnvironmentValues {
    /// The window's layers; nil where no one set it, and a surface is its own root.
    @Entry var keyRouter: KeyRouter? = nil
    /// The surfaces this one is inside of, outermost first.
    @Entry var keyPlaces: [UUID] = []
}

extension View {
    /// The window's one set of keys, around every surface in it: it takes the
    /// key events, and draws whichever sheet, menu, palette or prompt is open
    /// over all of them, whatever surface opened it. A sheet or a popover is
    /// another window: a surface in one is its own root.
    func keyRoot(_ router: KeyRouter) -> some View { modifier(KeyRoot(router: router)) }
}

struct KeyRoot: ViewModifier {
    let router: KeyRouter
    /// Off: a surface under another's root, whose keys are that one's. The
    /// same views either way, so its content keeps its state.
    var on = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Whether a SwiftUI control has the focus, not a view of someone's own in
    /// it: SwiftUI hands the root a terminal's keys before the terminal.
    static func isSwiftUIs(_ responder: NSResponder?) -> Bool {
        responder.map { $0 is NSWindow || Bundle(for: type(of: $0)).bundleIdentifier == "com.apple.SwiftUI" } ?? false
    }

    /// The root's bounds, which a popup's ground fills.
    static let space = "keyRoot"

    func body(content: Content) -> some View {
        let covered = on && router.presenting != nil
        content
            // What is open takes the clicks and VoiceOver. Never `.disabled`,
            // which would dim and redraw the whole screen: ⇥ stays inside what
            // is open (`KeyDesk.overlayTake`), and a field under it that asks
            // for the cursor doesn't keep it (`KeyCatcherView`).
            .allowsHitTesting(!covered).accessibilityHidden(covered && !router.parked)
            .overlay(alignment: .bottom) { if on { KeyWord(router: router) } }
            .overlay { if on { KeyOverlays(router: router) } }
            .background { if on { KeyCatcher(router: router).frame(width: 0, height: 0).accessibilityHidden(true) } }
            // A SwiftUI control with the focus (full keyboard access): what it leaves comes here.
            .onKeyPress(phases: [.down, .repeat]) { press in
                guard on, let input = KeyInput(press) else { return .ignored }
                let window = NSApp.currentEvent?.window ?? router.window
                guard let window, window === router.window, Self.isSwiftUIs(window.firstResponder) else { return .ignored }
                if router.parked, input.stroke == KeyStroke(.escape), !FieldKeys.isComposing(window) {
                    router.engage(quiet: true)
                    return .handled
                }
                return router.take(input, typing: router.isTyping(in: window)) ? .handled : .ignored
            }
            .animation(Motion.fade(reduceMotion), value: covered)
            // The overlay's fields need it as much as the surfaces do.
            .transformEnvironment(\.keyRouter) { if on { $0 = router } }
            .transformEnvironment(\.keyPlaces) { if on { $0 = [] } }
            .coordinateSpace(.named(on ? Self.space : ""))
    }
}

/// The root's own first responder. SwiftUI's focus is lost with the view that
/// had it (a field closing, one overlay giving way to another, a popup gone),
/// and a window with none hears no key; this view takes the keys back when no
/// one else has them, and watches for a field taking the cursor.
struct KeyCatcher: NSViewRepresentable {
    let router: KeyRouter

    func makeNSView(context: Context) -> KeyCatcherView { KeyCatcherView(router: router) }
    func updateNSView(_ view: KeyCatcherView, context: Context) { view.take(router) }
    static func dismantleNSView(_ view: KeyCatcherView, coordinator: ()) { view.letGo() }
}

final class KeyCatcherView: NSView {
    private(set) var router: KeyRouter
    private var watched: NSKeyValueObservation?
    private var resigned: (any NSObjectProtocol)?
    private var presses: Any?
    private var keys: Any?
    private var picks: (any NSObjectProtocol)?

    init(router: KeyRouter) {
        self.router = router
        super.init(frame: .zero)
        setAccessibilityElement(false)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    /// Never a stop of ⇥'s.
    override var canBecomeKeyView: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func keyDown(with event: NSEvent) {
        if let input = KeyInput(event), router.take(input, typing: false) { return }
        super.keyDown(with: event)
    }

    /// The root drawn with another router: this view's window is that one's now.
    func take(_ router: KeyRouter) {
        guard router !== self.router else { return }
        letGo()
        self.router = router
        hold()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        letGo()
        hold()
    }

    private func hold() {
        guard let window else { return }
        router.host(ObjectIdentifier(self), window: { [weak window] in window },
                    claim: { [weak self] now in now ? self?.claim() : self?.claimSoon() })
        watched = window.observe(\.firstResponder, options: []) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.responderChanged() }
        }
        resigned = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.router.lostKeys()
                self?.router.clearNotice()
            }
        }
        presses = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { [weak self] event in
            MainActor.assumeIsolated { self?.pressed(event) }
            return event
        }
        // A menu's pick comes with no press of its window's.
        picks = NotificationCenter.default.addObserver(forName: NSMenu.didSendActionNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.router.clicked() }
        }
        keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated { self?.typed(event) == true } ? nil : event
        }
        #if DEBUG
        KeyRootClash.check(self)
        #endif
        claimSoon()
    }

    /// Lets go of what is its own: a root that came after it keeps its hold.
    func letGo() {
        if let presses { NSEvent.removeMonitor(presses) }
        presses = nil
        if let keys { NSEvent.removeMonitor(keys) }
        keys = nil
        if let picks { NotificationCenter.default.removeObserver(picks) }
        picks = nil
        watched = nil
        if let resigned { NotificationCenter.default.removeObserver(resigned) }
        resigned = nil
        router.unhost(ObjectIdentifier(self))
    }

    /// A press in the window: what was said is old, and the surface it is in hears the keys from here.
    private func pressed(_ event: NSEvent) {
        guard let window, let from = event.window else { return }
        // A popover's, a sheet's: its own press, whichever window asks next.
        if from === window || from.parent === window || window.attachedSheet === from { router.clicked() }
        guard from === window, event.type == .leftMouseDown, let content = window.contentView else { return }
        router.clearNotice()
        // What waits takes the keys from a click on it alone: one anywhere else leaves the cursor where it is.
        if router.parked, isOnWhatCame(event.locationInWindow, content) { router.engage(quiet: false) }
        KeyPaneView.pane(at: event.locationInWindow, in: content)?.desk?.raise()
    }

    private func isOnWhatCame(_ point: NSPoint, _ content: NSView) -> Bool {
        guard router.presenting != nil else { return KeyPaneView.pane(at: point, in: content) != nil }
        guard let card = router.cardMark, card.window === window else { return false }
        return card.convert(card.bounds, to: nil).contains(point)
    }

    /// A key typed in the window, whoever has it; esc while what opened by
    /// itself waits gives that the keys, and is no one else's.
    func typed(_ event: NSEvent) -> Bool {
        guard let window, event.window === window else { return false }
        if event.modifierFlags.contains(.command) { router.clicked() } else { router.typed() }
        guard router.parked, let input = KeyInput(event), input.stroke == KeyStroke(.escape), !FieldKeys.isComposing(window) else { return false }
        router.engage(quiet: true)
        return true
    }

    private func claim() {
        if window?.firstResponder !== self { window?.makeFirstResponder(self) }
    }

    /// Once what is under way is done, from no one: the window itself, a view
    /// that is gone, or this one. A field focused as its screen appears keeps
    /// the cursor, a terminal clicked keeps its keys.
    private func claimSoon() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let window, router.hasSurface else { return }
            let holder = window.firstResponder
            let cameFirst = router.takesFromHost()
            if holder === window || (holder as? NSView).map({ $0.window !== window }) == true { return claim() }
            // The screen before was SwiftUI's own (`.focusable`): its host keeps the keys of a view that left.
            // A field that takes the cursor as its screen appears goes through the host too, so only what stays.
            guard cameFirst, holder === window.contentView || KeyRoot.isSwiftUIs(holder) else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                guard let self, let window = self.window, window.firstResponder === holder, router.hasSurface else { return }
                claim()
            }
        }
    }

    private func responderChanged() {
        guard let window else { return }
        if BoardView.isTyping(window) {
            router.lostKeys()
            fieldTookCursor(window)
        } else if window.firstResponder === window {
            // Nobody: what had it is gone.
            claimSoon()
        }
    }

    /// AppKit selects all a field holds as it takes the cursor, so what was
    /// begun would be typed over: the selection, the moment it is made, is the end.
    private func caretToEnd(_ editor: NSTextView) {
        Self.unselect(editor)
        let center = NotificationCenter.default
        let made = center.addObserver(forName: NSTextView.didChangeSelectionNotification, object: editor, queue: nil) { note in
            guard let editor = note.object as? NSTextView else { return }
            MainActor.assumeIsolated { Self.unselect(editor) }
        }
        DispatchQueue.main.async { center.removeObserver(made) }
    }

    private static func unselect(_ editor: NSTextView) {
        let length = (editor.string as NSString).length
        guard length > 0, editor.selectedRange() == NSRange(location: 0, length: length) else { return }
        editor.setSelectedRange(NSRange(location: length, length: 0))
    }

    private func fieldTookCursor(_ window: NSWindow) {
        guard let desk = router.presenting, !router.parked else { return }
        guard desk.hasField else {
            // A field under the overlay asked for the cursor meanwhile: a y would be typed in it.
            DispatchQueue.main.async { [weak self] in
                guard let self, let desk = router.presenting, !desk.overlayHasField, !router.parked else { return }
                claim()
            }
            return
        }
        guard router.cursorIsOverlays(window) else {
            // One under it: the overlay's own takes it back.
            DispatchQueue.main.async { [weak self] in
                guard let self, let window = self.window, router.presenting?.overlayHasField == true, !router.parked,
                      BoardView.isTyping(window), !router.cursorIsOverlays(window) else { return }
                router.callField()
            }
            return
        }
        desk.fieldTaken()
        guard router.placesCaret, let editor = window.firstResponder as? NSTextView else { return }
        router.placesCaret = false
        caretToEnd(editor)
    }
}

#if DEBUG
/// Two roots in one window take the keys from each other: say so while the
/// screen is being built. A moment later, since one screen giving way to
/// another has both for as long as its transition.
@MainActor
enum KeyRootClash {
    static var report: (String) -> Void = { assertionFailure($0) }
    static var after: TimeInterval = 2
    private static var roots: [() -> KeyCatcherView?] = []

    static func check(_ root: KeyCatcherView) {
        roots = roots.filter { $0() != nil }
        if !roots.contains(where: { $0() === root }) { roots.append { [weak root] in root } }
        DispatchQueue.main.asyncAfter(deadline: .now() + after) { [weak root] in
            MainActor.assumeIsolated {
                guard let root, let window = root.window else { return }
                let others = roots.compactMap { $0() }.filter { $0 !== root && $0.window === window && $0.router !== root.router }
                if !others.isEmpty { report("Two surfaces share a window without one keyRoot around them: put .keyRoot(router) around both") }
            }
        }
    }
}
#endif

/// Over the root's foot: the strip of second keys, else why the last key did nothing.
private struct KeyWord: View {
    let router: KeyRouter

    var body: some View {
        if let desk = router.front, let prefix = desk.chord.prefix, let strip = desk.strip {
            WhichKeyStrip(prefix: prefix, rows: strip) { desk.fire($0) }
        } else if let notice = router.waiting ?? router.notice {
            // Words only: the footer under them keeps its clicks.
            KeyNotice(text: notice).allowsHitTesting(false)
        }
    }
}

/// The overlay open over the window, on a ground that takes the clicks meant
/// for what is under it: one outside the card closes it.
private struct KeyOverlays: View {
    let router: KeyRouter

    var body: some View {
        if let desk = router.presenting {
            ZStack(alignment: desk.palette != nil ? .top : .center) {
                Color.black.opacity(0.08).contentShape(.rect)
                    .onTapGesture { desk.close() }
                    .accessibilityHidden(true)
                KeyOverlayCard(desk: desk)
                    .background { CardMark(router: router).accessibilityHidden(true) }
                    .accessibilityElement(children: .contain).accessibilityAddTraits(router.parked ? [] : .isModal)
                    .padding(24)
            }
            .overlay(alignment: .bottom) { if let notice = router.waiting ?? router.notice { KeyNotice(text: notice).allowsHitTesting(false) } }
            .id(router.openings)
        }
    }
}

/// Where the open overlay's card is, while it is on screen.
private struct CardMark: NSViewRepresentable {
    let router: KeyRouter
    func makeNSView(context: Context) -> CardMarkView { CardMarkView(router: router) }
    func updateNSView(_ view: CardMarkView, context: Context) {}
}

private final class CardMarkView: NSView {
    private weak var router: KeyRouter?

    init(router: KeyRouter) {
        self.router = router
        super.init(frame: .zero)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { router?.cardMark = self } else if router?.cardMark === self { router?.cardMark = nil }
    }
}

/// The card of whichever overlay is open.
struct KeyOverlayCard: View {
    let desk: KeyDesk

    var body: some View {
        switch desk.overlay {
        case .sheet(let sheet): KeySheet(desk: desk, sheet: sheet)
        case .menu(let cursor): ActionMenu(desk: desk, cursor: cursor)
        case .palette(let state): KeyPalette(desk: desk, state: state)
        case .prompt(let prompt): KeyConfirm(desk: desk, prompt: prompt).id(prompt.id)
        case nil: EmptyView()
        }
    }
}
