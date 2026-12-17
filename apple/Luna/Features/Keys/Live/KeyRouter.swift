import AppKit
import Accessibility
import Observation

/// What a surface is to the others in its window.
enum KeyLayerKind: Hashable, Sendable {
    /// A pane: others beside it, or inside it, keep their clicks; the one used last hears the keys.
    case inline
    /// A popup: everything but what is inside it is covered, its parents too.
    case modal
}

/// Who hears a window's keys: one surface at a time, or the one overlay (the
/// sheet, the menu, the palette, a prompt) over all of them. A key the one in
/// front doesn't know is the window's, never another surface's. One router
/// per window, given by `keyRoot`; it runs nothing while idle.
///
/// The first responder is the root's own view (`KeyCatcher`), not whichever
/// SwiftUI view had the focus: it takes the keys back whenever an overlay, a
/// field or a surface goes (`claim`), so nothing that closes leaves a window deaf.
@MainActor
@Observable
final class KeyRouter {
    /// What an attach gave, to detach with: a view that left late lets go of nothing that is not its own.
    struct Token: Hashable, Sendable {
        fileprivate let id: Int
    }

    /// Whether a layer takes keys and clicks, and what is over it.
    enum Cover: Hashable, Sendable {
        case none
        /// By a popup or an overlay elsewhere.
        case other
        /// By a popup inside it: its content can't be switched off whole.
        case child
    }

    private struct Layer {
        let id: Int
        let place: UUID
        let inside: [UUID]
        let kind: KeyLayerKind
        weak var desk: KeyDesk?
    }

    private var layers: [Layer] = []
    /// Layers by last use, the latest last.
    private var recent: [Int] = []
    /// The desk whose overlay is up.
    private(set) var presenting: KeyDesk?
    /// How many times one came up: a card closed and opened again while the
    /// first still fades is a new view, so its field takes the cursor again.
    private(set) var openings = 0
    /// Why the last key did nothing; the next press lets it go.
    private(set) var notice: String?

    @ObservationIgnored private var next = 0
    /// Its root in a window: the window, and how its view takes the keys (now,
    /// or once what is under way is done and no one else has them).
    @ObservationIgnored private var host: (id: ObjectIdentifier, window: () -> NSWindow?, claim: (_ now: Bool) -> Void)?
    /// The overlay's field opened: its cursor goes to the end of what it holds, once.
    @ObservationIgnored var placesCaret = false
    // What opened by itself (`arrive`).
    /// It opened while a field had the cursor: shown, and the field's the keys
    /// are until esc or a click.
    private(set) var parked = false
    /// Counts the times an open overlay's field is given the cursor back.
    private(set) var fieldCalls = 0
    /// A surface came where there was none: the screen before it may have left SwiftUI's host with the keys.
    @ObservationIgnored private var cameFirst = false
    @ObservationIgnored private var hostedAt: Date?
    @ObservationIgnored private var quietUntil: Date?
    @ObservationIgnored private var lastKey: Date?
    @ObservationIgnored private var lastClick: Date?
    @ObservationIgnored private var lastActed: Date?
    @ObservationIgnored private var presses = 0
    @ObservationIgnored var now: () -> Date = { Date() }
    /// Whether a field in its window has the cursor.
    @ObservationIgnored lazy var hasCursor: () -> Bool = { [weak self] in self?.window.map { BoardView.isTyping($0) } ?? false }
    /// Where the open overlay's field is: the cursor there is its own.
    @ObservationIgnored weak var fieldMark: NSView?
    /// Where its card is: a click there, and nowhere else, gives it the keys.
    @ObservationIgnored weak var cardMark: NSView?
    /// Luna's window's mode switch: set, the key help lists ⌘1–⌘6 (`WindowModeKeys`) and its rows switch here.
    @ObservationIgnored var switchMode: ((AgentsView.Mode) -> Void)?
    /// Whether ⇥ reaches buttons on this Mac (Full Keyboard Access).
    @ObservationIgnored var tabReachesButtons: () -> Bool = { NSApp?.isFullKeyboardAccessEnabled ?? false }
    @ObservationIgnored var announce: (String) -> Void = { AccessibilityNotification.Announcement($0).post() }

    // MARK: - Its root

    var window: NSWindow? { host?.window() }

    /// A root's view came into a window. One root replaced by another leaves after the new one came.
    func host(_ id: ObjectIdentifier, window: @escaping () -> NSWindow?, claim: @escaping (_ now: Bool) -> Void) {
        if host == nil { hostedAt = now() }
        host = (id, window, claim)
    }

    func unhost(_ id: ObjectIdentifier) {
        if host?.id == id { host = nil }
    }

    private func claim(_ now: Bool) { host?.claim(now) }

    /// Once for each time the first surface comes into a window already up: in one just opened, its screen may
    /// still give a field the cursor. Not where ⇥ walks buttons, whose focus the host holds too.
    func takesFromHost() -> Bool {
        defer { cameFirst = false }
        return cameFirst && since(hostedAt) > 0.5 && !tabReachesButtons()
    }

    /// Whether a field has the cursor in the window a press is for. One that
    /// can't be told is typing: a key that does nothing is better than a
    /// letter that runs something.
    func isTyping(in window: NSWindow? = nil) -> Bool {
        guard let window = window ?? self.window ?? NSApp?.keyWindow else { return true }
        return BoardView.isTyping(window)
    }

    // MARK: - Layers

    /// `place` is the view's own, `inside` the places it is in, outermost first.
    func attach(_ desk: KeyDesk, kind: KeyLayerKind, place: UUID, inside: [UUID]) -> Token {
        next += 1
        let id = next
        // A view taken over by a new one at the same place is gone.
        let replaced = layers.filter { $0.desk === desk }.map(\.id)
        layers.removeAll { replaced.contains($0.id) }
        recent.removeAll { replaced.contains($0) }
        if layers.isEmpty, replaced.isEmpty { cameFirst = true }
        layers.append(Layer(id: id, place: place, inside: inside, kind: kind, desk: desk))
        // A child appears before its parent, which then doesn't come over it.
        if let i = recent.firstIndex(where: { r in layers.contains { $0.id == r && $0.inside.contains(place) } }) {
            recent.insert(id, at: i)
        } else {
            recent.append(id)
        }
        if kind == .modal, presenting == nil { arrive(byPress: popupWasPressedFor) }
        changed()
        return Token(id: id)
    }

    func detach(_ token: Token) {
        guard layers.contains(where: { $0.id == token.id }) else { return }
        layers.removeAll { $0.id == token.id }
        recent.removeAll { $0 == token.id }
        if presenting == nil, topModal == nil { settled() }
        changed()
    }

    func isAttached(_ token: Token) -> Bool { layers.contains { $0.id == token.id } }

    /// A surface used: a click in it, a row of its footer. It hears the keys among the panes.
    func raise(_ token: Token) {
        guard layers.contains(where: { $0.id == token.id }), recent.last != token.id, cover(token) == .none else { return }
        recent.removeAll { $0 == token.id }
        recent.append(token.id)
        changed()
    }

    /// What is over a layer, an overlay covering them all.
    func cover(_ token: Token) -> Cover { presenting == nil ? coverOfPopups(token.id) : .other }

    private func coverOfPopups(_ id: Int) -> Cover {
        guard let top = topModal, top.id != id, let layer = layers.first(where: { $0.id == id }) else { return .none }
        if layer.inside.contains(top.place) { return .none }
        return top.inside.contains(layer.place) ? .child : .other
    }

    /// The popup in front: the last that appeared, or one inside it.
    private var topModal: Layer? {
        var top = layers.last { $0.kind == .modal }
        while let inner = layers.last(where: { l in l.kind == .modal && top.map { l.inside.contains($0.place) } == true }) { top = inner }
        return top
    }

    private var hearing: Layer? {
        for id in recent.reversed() where coverOfPopups(id) == .none { return layers.first { $0.id == id } }
        return nil
    }

    /// Whether there is a surface to hear keys for.
    var hasSurface: Bool { !layers.isEmpty }

    /// Whether this layer takes the keys now.
    func hears(_ token: Token) -> Bool { presenting == nil && hearing?.id == token.id }

    /// The desk in front, for the strip.
    var front: KeyDesk? { hearing?.desk }

    /// The other desks of the window, whose keys the sheet's search finds too.
    func others(than desk: KeyDesk) -> [KeyDesk] { layers.compactMap(\.desk).filter { $0 !== desk } }

    /// Something came or went: who no longer hears forgets its half-typed
    /// sequence, and the keys go to who does.
    private func changed() {
        notice = nil
        let heard = presenting == nil ? hearing?.id : nil
        for layer in layers where layer.id != heard { layer.desk?.clearChord() }
        if presenting?.overlayHasField != true, !parked { claim(false) }
    }

    // MARK: - The overlay

    /// The desk's overlay changed. One with no field takes the keys from whatever had them.
    func present(_ desk: KeyDesk) {
        if presenting !== desk {
            presenting = desk
            openings += 1
            notice = nil
            for layer in layers { layer.desk?.clearChord() }
        }
        if !parked, !desk.overlayHasField { claim(true) }
    }

    func dismiss(_ desk: KeyDesk) {
        guard presenting === desk else { return }
        presenting = nil
        notice = nil
        // Closed while a field has the cursor still: it keeps it.
        let keeps = parked
        settled()
        if !keeps { claim(true) }
    }

    /// Gives the window's keys back to its surfaces: for a screen whose own
    /// field is done (its search closed, its editor saved).
    func refocus() {
        if presenting?.overlayHasField != true { claim(true) }
    }

    // MARK: - What opens by itself

    /// A key or a click being carried out: what it opens is asked for.
    func pressed<T>(_ carryOut: () -> T) -> T {
        presses += 1
        defer { presses -= 1 }
        return carryOut()
    }

    /// An answer being carried out: the press that gave it asked for nothing
    /// after it, so a y pressed twice answers one prompt.
    func answering(_ carryOut: () -> Void) {
        let held = (presses, lastClick)
        (presses, lastClick) = (0, nil)
        carryOut()
        (presses, lastClick) = held
    }

    /// A press of the mouse (or ⌘ with a key, a button's own shortcut) in its
    /// window: what it opens comes with it, or a moment after.
    func clicked() { lastClick = now() }

    /// A key typed in its window, whoever had it.
    func typed() { lastKey = now() }

    /// A key ran something: a popup a moment later is its.
    func acted() { lastActed = now() }

    /// Whether a press is what opens this, being carried out or just made by the mouse.
    var isPressed: Bool { presses > 0 || since(lastClick) < 0.1 && since(lastClick) <= since(lastKey) }

    /// A popup's view comes a moment after the press that shows it.
    private var popupWasPressedFor: Bool {
        isPressed || min(since(lastClick), since(lastActed)) < InboxQueue.settle && min(since(lastClick), since(lastActed)) <= since(lastKey) + 0.05
    }

    private func since(_ date: Date?) -> TimeInterval { date.map { now().timeIntervalSince($0) } ?? .infinity }

    /// An overlay or a popup came. One nobody pressed for takes no one's
    /// letters: while a field has the cursor it keeps it, until esc or a click
    /// on what came (`engage`); else it answers to no key for `InboxQueue.settle`,
    /// as the Inbox's cards do, and each key typed on starts that again.
    func arrive(byPress: Bool) {
        settled()
        guard !byPress else { return }
        if hasCursor() { parked = true } else { quietUntil = now().addingTimeInterval(InboxQueue.settle) }
    }

    /// Said while what opened by itself waits for the keys.
    var waiting: String? { parked ? "Esc, or a click on it, gives this the keys" : nil }

    private func settled() {
        if parked { parked = false }
        quietUntil = nil
    }

    /// Esc or a click: what opened by itself takes the keys now. Esc may have
    /// been the field's, so the letters that come with it are let go.
    func engage(quiet: Bool) {
        guard parked else { return }
        parked = false
        if quiet { quietUntil = now().addingTimeInterval(InboxQueue.settle) }
        if presenting?.overlayHasField == true { callField() } else { claim(true) }
    }

    /// The open overlay's field takes the cursor (back).
    func callField() {
        placesCaret = true
        fieldCalls += 1
    }

    /// Whether a key comes too soon to be an answer.
    func comesTooSoon(_ input: KeyInput) -> Bool {
        guard let until = quietUntil else { return false }
        guard now() < until else {
            quietUntil = nil
            return false
        }
        guard !input.stroke.command else { return false }
        quietUntil = now().addingTimeInterval(InboxQueue.settle)
        return true
    }

    /// Whether the cursor is in the open overlay's own field.
    func cursorIsOverlays(_ window: NSWindow) -> Bool {
        guard let mark = fieldMark, mark.window === window, let editor = window.firstResponder as? NSView else { return false }
        let field = (editor as? NSTextView).flatMap { $0.delegate as? NSView } ?? editor
        let at = field.convert(field.bounds, to: nil)
        return mark.convert(mark.bounds, to: nil).insetBy(dx: -2, dy: -2).contains(NSPoint(x: at.midX, y: at.midY))
    }

    // MARK: - Keys

    /// A press; whether it was taken. Nothing while a field has the cursor: typing is typing.
    func take(_ input: KeyInput, typing: Bool) -> Bool {
        guard !typing else { return false }
        defer { typed() }
        // The field that had the cursor is gone: the keys are what opened's, not the letters still coming.
        if parked { engage(quiet: true) }
        if comesTooSoon(input) { return true }
        if !input.repeating { notice = nil }
        return pressed {
            if let presenting { return presenting.overlayTake(input) }
            return hearing?.desk?.take(input) ?? false
        }
    }

    /// A field took the cursor, or the window lost the keys: a sequence half typed is over.
    func lostKeys() {
        for layer in layers { layer.desk?.clearChord() }
    }

    /// A press of the mouse, or the window no longer the one in use: what was said is old.
    func clearNotice() {
        if notice != nil { notice = nil }
    }

    func say(_ why: String?) {
        notice = why
        if let why { announce(why) }
    }
}
