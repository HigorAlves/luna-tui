import SwiftUI
import AppKit

extension View {
    /// This view's keys: what its surfaces bind (`KeySource`), heard while it
    /// is the one in front of its window's root (`keyRoot`; with none above it
    /// is its own). A pane is `.inline`; a popup over others is `.modal`, and
    /// covers all but what is inside it. Off (`enabled`), its controls are and
    /// it hears nothing: a popup inside the surface it covers says so here,
    /// since a `.disabled` put around it there once it is open can't be told
    /// from its cover.
    func surfaceKeys(_ desk: KeyDesk, _ source: KeySource, kind: KeyLayerKind = .inline, enabled: Bool = true) -> some View {
        modifier(SurfaceKeys(desk: desk, source: source, kind: kind, enabled: enabled))
    }
}

struct SurfaceKeys: ViewModifier {
    let desk: KeyDesk
    let source: KeySource
    var kind = KeyLayerKind.inline
    var enabled = true
    @Environment(\.keyRouter) private var shared
    @State private var own = KeyRouter()
    /// In a sheet or a popover, which inherits the environment of a root in another window.
    @State private var elsewhere = false

    func body(content: Content) -> some View {
        let isRoot = shared == nil || elsewhere
        content
            .modifier(SurfaceLayer(desk: desk, source: source, kind: kind, isOn: enabled, router: isRoot ? own : shared ?? own,
                                   around: shared.map(ObjectIdentifier.init)) { window in
                let other = shared?.window.map { $0 !== window } ?? false
                if other != elsewhere { elsewhere = other }
                return other || shared == nil ? own : shared ?? own
            })
            .modifier(KeyRoot(router: own, on: isRoot))
    }
}

private struct SurfaceLayer: ViewModifier {
    let desk: KeyDesk
    let source: KeySource
    let kind: KeyLayerKind
    let isOn: Bool
    let router: KeyRouter
    /// The root around it, which may come to be another: one in its own window.
    let around: ObjectIdentifier?
    /// The router of the window it came into.
    let routerIn: (NSWindow) -> KeyRouter
    @Environment(\.keyPlaces) private var inside
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.keyCovered) private var coveredOutside
    @State private var heldEnabled: Bool?
    @State private var place = UUID()
    @State private var token: KeyRouter.Token?
    @State private var seen = Seen()

    private final class Seen { weak var window: NSWindow? }

    func body(content: Content) -> some View {
        // The closures are this draw's, so a key acts on what is on screen.
        let _ = desk.adopt(source, from: place)
        let table = source.table(windowModes: router.switchMode != nil)
        let cover = router.presenting == nil ? desk.cover : .none
        // Parked, nothing under it is off: the field with the cursor keeps it.
        let off = cover != .none && !router.parked
        // A popup inside a covered surface is on all the same: what its own
        // screen said while nothing covered it, whatever is between them.
        let enabled = kind == .modal && coveredOutside ? heldEnabled ?? isEnabled : isEnabled
        content
            .transformEnvironment(\.keyPlaces) { $0.append(place) }
            // Under a popup elsewhere it takes no clicks; under one inside it, the popup's ground takes them.
            .allowsHitTesting(cover != .other)
            // ⇥ never walks into what a popup covers.
            .disabled(off || !isOn)
            .environment(\.keyCovered, off)
            .transformEnvironment(\.isEnabled) { if enabled { $0 = true } }
            .onChange(of: isOn, initial: true) { _, on in desk.enable(on) }
            .onChange(of: isEnabled, initial: true) { _, on in if !coveredOutside { heldEnabled = on } }
            .accessibilityHidden(cover == .other && !router.parked)
            .background { if kind == .modal { ModalGround() } }
            // A modal's siblings, and the rest of the surface it is inside, are out of VoiceOver's reach.
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(kind == .modal && !router.parked ? .isModal : [])
            // A press on its own empty ground, which no control took, gives it the keys.
            .onTapGesture {
                desk.raise()
                if desk.hears { router.refocus() }
            }
            .background { KeyPane(desk: desk, entered: entered).accessibilityHidden(true) }
            // Its root is another now, or in another window: a surface inside one
            // that turned out to be a sheet's own root is that root's.
            .onChange(of: around) { _, _ in if let window = seen.window { entered(window) } }
            // Kept in its window and shown again (a tab): its pane tells nothing new.
            .onAppear { if token == nil, let window = seen.window { entered(window) } }
            .onDisappear {
                if let token { desk.detach(token) }
                token = nil
            }
            // Written once drawn, and only when a fact changed it: the footer, the sheet and the menu watch it.
            .onChange(of: table) { _, new in desk.show(new) }
    }

    /// Attached once its window is known, which says whose keys it hears.
    private func entered(_ window: NSWindow) {
        seen.window = window
        let router = routerIn(window)
        // Its own root's places are its own: none of the window it was opened from.
        token = desk.attach(to: router, source, kind: kind, place: place, inside: router === self.router ? inside : [])
    }
}

extension EnvironmentValues {
    /// Whether the surface around is switched off by what covers it.
    @Entry var keyCovered = false
}

/// Where a surface is, for its window's root: a press in it, whatever part of
/// it takes the press, makes it the one that hears. And which window that is.
private struct KeyPane: NSViewRepresentable {
    let desk: KeyDesk
    let entered: (NSWindow) -> Void
    func makeNSView(context: Context) -> KeyPaneView { KeyPaneView() }
    func updateNSView(_ view: KeyPaneView, context: Context) {
        view.desk = desk
        view.entered = entered
    }
}

final class KeyPaneView: NSView {
    weak var desk: KeyDesk?
    var entered: ((NSWindow) -> Void)?
    private weak var last: NSWindow?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { last = nil; return }
        // After the views being put in place: the root's own may be one of them.
        DispatchQueue.main.async { [weak self] in
            guard let self, let window, window !== last else { return }
            last = window
            entered?(window)
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// The innermost surface under a point of the window.
    static func pane(at point: NSPoint, in view: NSView) -> KeyPaneView? {
        panes(in: view).filter { $0.desk?.cover == KeyRouter.Cover.none && $0.convert($0.bounds, to: nil).contains(point) }
            .min { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height }
    }

    private static func panes(in view: NSView) -> [KeyPaneView] {
        ((view as? KeyPaneView).map { [$0] } ?? []) + view.subviews.flatMap { panes(in: $0) }
    }
}

/// Behind a popup, over its root: a click beside it lands here, not on the
/// surface it is over. Nothing outside the root is under it.
private struct ModalGround: View {
    var body: some View {
        GeometryReader { geo in
            if let root = geo.bounds(of: .named(KeyRoot.space)) {
                Color.clear.contentShape(.rect)
                    .onTapGesture {}
                    .frame(width: root.width, height: root.height)
                    .offset(x: root.minX, y: root.minY)
            }
        }
        .accessibilityHidden(true)
    }
}

extension KeyInput {
    /// A press the root's own view heard.
    init?(_ event: NSEvent) {
        let flags = event.modifierFlags
        var held: KeyStroke.Modifiers = []
        if flags.contains(.shift) { held.insert(.shift) }
        if flags.contains(.control) { held.insert(.control) }
        if flags.contains(.option) { held.insert(.option) }
        if flags.contains(.command) { held.insert(.command) }
        let plain = event.charactersIgnoringModifiers ?? ""
        let key = plain.first.map { KeyEquivalent($0) } ?? KeyEquivalent(" ")
        guard !plain.isEmpty, let input = Self.read(key: key, characters: event.characters ?? "", held: held, repeating: event.isARepeat) else { return nil }
        self = input
    }

    /// A press SwiftUI heard.
    init?(_ press: KeyPress) {
        guard let input = Self.read(key: press.key, characters: press.characters, modifiers: press.modifiers,
                                    repeating: press.phase == .repeat) else { return nil }
        self = input
    }

    static func read(key: KeyEquivalent, characters: String, modifiers: EventModifiers, repeating: Bool = false) -> KeyInput? {
        var held: KeyStroke.Modifiers = []
        if modifiers.contains(.shift) { held.insert(.shift) }
        if modifiers.contains(.control) { held.insert(.control) }
        if modifiers.contains(.option) { held.insert(.option) }
        if modifiers.contains(.command) { held.insert(.command) }
        return read(key: key, characters: characters, held: held, repeating: repeating)
    }

    private static func read(key: KeyEquivalent, characters: String, held: KeyStroke.Modifiers, repeating: Bool) -> KeyInput? {
        let named: KeyStroke.Named? = switch key {
        case .upArrow: .up
        case .downArrow: .down
        case .leftArrow: .left
        case .rightArrow: .right
        case .pageUp: .pageUp
        case .pageDown: .pageDown
        case .space: .space
        case .return: .return
        case .escape: .escape
        case .tab: .tab
        case .delete, .deleteForward: .delete
        default: nil
        }
        if let named { return read(named: named, modifiers: held, repeating: repeating) }
        return read(characters: characters.isEmpty ? String(key.character) : characters, modifiers: held, repeating: repeating)
    }
}

extension View {
    /// The keys a field leaves to its card, its letters being typed; none of
    /// them while the input method is composing, whose ↩, esc and arrows they are.
    func fieldKeys(_ keys: Set<KeyEquivalent>, _ router: KeyRouter?, _ take: @escaping (KeyInput) -> Bool) -> some View {
        onKeyPress(keys: keys, phases: [.down, .repeat]) { press in
            guard !FieldKeys.isComposing(router?.window), let input = KeyInput(press), !input.stroke.command,
                  input.stroke != KeyStroke(.return, shift: true) else { return .ignored }
            guard let router else { return take(input) ? .handled : .ignored }
            if router.comesTooSoon(input) { return .handled }
            return router.pressed { take(input) } ? .handled : .ignored
        }
    }
}

@MainActor
enum FieldKeys {
    /// The keypad's Enter, as AppKit sends it.
    static let keypadEnter = KeyEquivalent("\u{3}")
    static let submit: Set<KeyEquivalent> = [.return, keypadEnter, .escape, .tab, AgentComposer.backTab]
    static let list: Set<KeyEquivalent> = submit.union([.upArrow, .downArrow, .pageUp, .pageDown])
    /// ⌫, as a key event has it and as SwiftUI names it.
    static let palette: Set<KeyEquivalent> = list.union([.delete, KeyEquivalent("\u{7F}")])

    static func isComposing(_ window: NSWindow?) -> Bool {
        (window?.firstResponder as? NSTextView)?.hasMarkedText() ?? false
    }
}

extension View {
    /// An overlay's field: it takes the cursor as it opens, unless someone is
    /// typing elsewhere, and again when it is called (`KeyRouter.callField`).
    func overlayField(_ focused: FocusState<Bool>.Binding, _ router: KeyRouter?) -> some View {
        self.focused(focused)
            .background { FieldMark(router: router) }
            .onAppear { if router?.parked != true { focused.wrappedValue = true } }
            .onChange(of: router?.fieldCalls) { _, _ in
                focused.wrappedValue = false
                DispatchQueue.main.async { focused.wrappedValue = true }
            }
    }
}

/// Where an overlay's field is, while it is on screen.
private struct FieldMark: NSViewRepresentable {
    let router: KeyRouter?
    func makeNSView(context: Context) -> FieldMarkView { FieldMarkView(router: router) }
    func updateNSView(_ view: FieldMarkView, context: Context) {}
}

private final class FieldMarkView: NSView {
    private weak var router: KeyRouter?

    init(router: KeyRouter?) {
        self.router = router
        super.init(frame: .zero)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    // One card giving way to another has both for as long as it fades: the one that came last is the open one's.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { router?.fieldMark = self } else if router?.fieldMark === self { router?.fieldMark = nil }
    }
}
