import Foundation
import Observation

/// A surface's keys, live: one per surface, held by its screen (`@State`) and
/// given to `surfaceKeys`. A press, a click on a footer's or the sheet's row,
/// and a pick in the x menu all end in one place, so a key and its row can
/// never do different things: the row is read again as it stands, a key with
/// a risk opens its prompt, and only the prompt's answer acts.
///
/// A screen calls `fire` (its own buttons), `ask` (a prompt of its own),
/// `openPalette(":dup ")`, `offer` (a live list's rows) and `refocus` (its
/// field is done). Each refuses, says why and returns false from a surface
/// that something is over.
@MainActor
@Observable
final class KeyDesk {
    /// The ? sheet: what its search holds and the row ↩ runs.
    struct Sheet: Hashable {
        var query = ""
        var searching = false
        var long = false
        var cursor = 0
    }

    /// A row of the sheet: another surface's is found, and says where it is.
    struct SheetRow: Identifiable, Hashable {
        struct ID: Hashable {
            let desk: Int
            let row: KeyRow.ID
        }

        let id: ID
        let row: KeyRow
        /// The surface to open first; nil: this one's.
        var elsewhere: String?
    }

    struct SheetSection: Hashable {
        let heading: String
        let rows: [SheetRow]
        var strip: [KeyRow]?
    }

    enum Overlay: Equatable {
        case sheet(Sheet)
        case menu(cursor: Int)
        case palette(PaletteState)
        case prompt(KeyPrompt)
    }

    /// Renewed as its view draws (`adopt`); never watched.
    @ObservationIgnored private(set) var source = KeySource()
    /// The keys as last drawn: what a footer, the sheet and the menu watch.
    /// Written only when it differs, so a fact that changes redraws them.
    private(set) var shown = KeyTable([])
    private(set) var overlay: Overlay?
    private(set) var chord = KeyChord()
    /// The strip's one-shot: it exists only while a prefix waits.
    @ObservationIgnored private(set) var stripDelay: Task<Void, Never>?

    @ObservationIgnored private let wait: @Sendable (Duration) async -> Void
    private var router: KeyRouter?
    private var token: KeyRouter.Token?
    @ObservationIgnored private var place: UUID?
    /// Its view's own flag: off, it hears nothing and opens nothing.
    private var enabled = true
    /// Asked before its view was on (an `onAppear`): done once it is.
    @ObservationIgnored private var pending: (at: Date, what: () -> Void)?

    init(wait: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }) {
        self.wait = wait
    }

    // MARK: - Its view

    /// On screen, from its view appearing. The token is what `detach` takes:
    /// a view replaced by a new one for the same desk leaves after the new one
    /// came, and lets go of nothing.
    @discardableResult
    func attach(to router: KeyRouter, _ source: KeySource, kind: KeyLayerKind = .inline, place: UUID = UUID(), inside: [UUID] = []) -> KeyRouter.Token {
        if let token { detach(token) }
        self.router = router; self.place = place; self.source = source
        let token = router.attach(self, kind: kind, place: place, inside: inside)
        self.token = token
        show(source.table(windowModes: router.switchMode != nil))
        if let pending {
            self.pending = nil
            if Date().timeIntervalSince(pending.at) < 2 { pending.what() } else { router.say("That was asked before this was up; ask again") }
        }
        return token
    }

    /// Off screen: its overlay and its half-typed sequence go with it, and
    /// the closures that hold its view.
    func detach(_ token: KeyRouter.Token) {
        guard token == self.token else { return }
        pending = nil
        close()
        clearChord()
        router?.detach(token)
        self.token = nil
        router = nil
        place = nil
        source = KeySource()
    }

    /// The closures of the draw on screen: a key acts on what is shown. One
    /// from a view that isn't the one attached is ignored.
    func adopt(_ source: KeySource, from place: UUID) {
        if place == self.place { self.source = source }
    }

    func enable(_ on: Bool) {
        guard enabled != on else { return }
        enabled = on
        if !on { close(); clearChord() }
    }

    /// The table as it was drawn.
    func show(_ table: KeyTable) {
        if table != shown { shown = table }
    }

    // MARK: - Where it stands

    /// Whether the surface itself takes the keys now.
    var hears: Bool { token.map { router?.hears($0) ?? false } ?? false }

    var cover: KeyRouter.Cover { token.map { router?.cover($0) ?? .none } ?? .none }

    var notice: String? { router?.notice }

    /// A line the screen has to say: why something was refused.
    func say(_ why: String?) { if let why { router?.say(why) } }

    /// The keys as they stand this moment, for what a press does.
    var table: KeyTable { source.table(windowModes: router?.switchMode != nil) }

    var scopeName: String? { shown.rows.first?.id.scope.title }

    /// The second keys to show, once the prefix has waited.
    var strip: [(key: String, row: KeyRow)]? {
        guard chord.showsStrip, let prefix = chord.prefix else { return nil }
        return shown.whichKey(prefix)
    }

    var sheet: Sheet? { if case .sheet(let s) = overlay { s } else { nil } }
    var menu: Int? { if case .menu(let cursor) = overlay { cursor } else { nil } }
    var palette: PaletteState? { if case .palette(let s) = overlay { s } else { nil } }
    var prompt: KeyPrompt? { if case .prompt(let p) = overlay { p } else { nil } }

    /// Whether the overlay has the cursor: its letters are typed.
    var overlayHasField: Bool { Self.hasField(overlay) && stop == nil }

    /// Whether the overlay has a field, its cursor there or on a stop of ⇥'s.
    var hasField: Bool { Self.hasField(overlay) }

    private static func hasField(_ overlay: Overlay?) -> Bool {
        switch overlay {
        case .sheet(let s): s.searching
        case .palette: true
        case .prompt(let p): p.hasField
        case .menu, nil: false
        }
    }

    /// Gives the window's keys back to its surfaces.
    func refocus() { router?.refocus() }

    /// Used: among panes side by side it hears the keys now.
    func raise() { if let token { router?.raise(token) } }

    // MARK: - The surface's keys

    func take(_ input: KeyInput) -> Bool {
        guard enabled else { return false }
        let step = chord.take(input, in: table)
        if case .held = step { return true }
        stripDelay?.cancel()
        stripDelay = nil
        switch step {
        case .waiting(let token):
            stripDelay = Task { [weak self, wait] in
                await wait(KeyChord.delay)
                if !Task.isCancelled { self?.chord.delayPassed(token) }
            }
            return true
        case .cleared, .held: return true
        case .unknown(let why):
            router?.say(why)
            return true
        case .match(.none): return false
        case .match(.inert): return true
        case .match(.off(_, let why)):
            router?.say(why)
            return true
        case .match(.run(let row)):
            run(row, input.stroke)
            return true
        }
    }

    func clearChord() {
        stripDelay?.cancel()
        stripDelay = nil
        if chord.prefix != nil { chord.clear() }
    }

    /// Runs a row clicked in the surface: a footer's, a button's. False when
    /// nothing ran; the notice says why.
    @discardableResult
    func fire(_ row: KeyRow) -> Bool {
        guard token != nil else { return later { $0.fire(row) } }
        guard mayAct() else { return false }
        raise()
        return carryOut { run(row, nil) }
    }

    /// A press is what this is: what it opens was asked for.
    private func carryOut<T>(_ what: () -> T) -> T { router?.pressed(what) ?? what() }

    /// Before its view is on: the first thing asked waits for it, true; what comes after is refused.
    private func later(_ what: @escaping (KeyDesk) -> Void) -> Bool {
        guard pending == nil else { return false }
        pending = (Date(), { [weak self] in self.map(what) })
        return true
    }

    /// Only a surface nothing is over acts: not a board under its ticket, nor one under a prompt.
    private func mayAct() -> Bool {
        guard token != nil, let router else { return false }
        guard enabled else {
            router.say("Not now: this is off")
            return false
        }
        guard cover == .none else {
            router.say("Close what is open first")
            return false
        }
        return true
    }

    /// The one path of a press, a click and a pick.
    @discardableResult
    private func run(_ row: KeyRow, _ stroke: KeyStroke?) -> Bool {
        clearChord()
        // The row may be a moment old: what it is now decides.
        guard let now = table.rows.first(where: { $0.id == row.id }) else { return false }
        if let why = now.reason {
            router?.say(why)
            return false
        }
        if let shell = KeyShell.action(of: now.id, part: now.id.part) {
            switch shell {
            case .help: show(.sheet(Sheet()))
            case .menu: show(.menu(cursor: 0))
            case .palette: show(.palette(PaletteState()))
            }
            return true
        }
        if let mode = WindowModeKeys.action(of: now.id, part: now.id.part) {
            close()
            router?.switchMode?(mode)
            return true
        }
        guard now.risk == .none else {
            guard let prompt = source.prompt(now.id), now.risk.accepts(prompt) else {
                router?.say("Can't ask about that here")
                return false
            }
            show(.prompt(prompt))
            return true
        }
        guard let pressed = stroke ?? now.sequences.first?.stroke else { return false }
        if now.group != .move { router?.acted() }
        close()
        source.run(now.id, pressed)
        return true
    }

    // MARK: - What a screen opens

    /// A prompt the screen opens itself. False, and why is said, from a
    /// surface under another, over a prompt still open, or over what is being typed.
    @discardableResult
    func ask(_ prompt: KeyPrompt) -> Bool {
        guard token != nil else { return later { $0.ask(prompt) } }
        guard mayOpen() else { return false }
        show(.prompt(prompt))
        return true
    }

    /// The palette with a line begun: ":dup " is the M key's.
    @discardableResult
    func openPalette(text: String = "") -> Bool {
        guard token != nil else { return later { $0.openPalette(text: text) } }
        guard source.commands != nil, mayOpen() else { return false }
        show(.palette(PaletteState(text: text.hasPrefix(":") ? String(text.dropFirst()) : text)))
        return true
    }

    private func mayOpen() -> Bool {
        // Its own menu or sheet gives way; a question or a line being typed does not.
        if overlay != nil, let router, router.presenting === self {
            guard prompt == nil, !overlayHasField else {
                router.say("Answer what is open first")
                return false
            }
            return true
        }
        return mayAct()
    }

    // MARK: - The overlays

    private func show(_ overlay: Overlay) {
        guard let router else { return }
        clearChord()
        let was = self.overlay
        let isNew = was.map(Self.kind) != Self.kind(overlay)
        if isNew {
            stop = nil
            router.arrive(byPress: router.isPressed)
        }
        self.overlay = overlay
        // A prompt's question is heard as it opens.
        if case .prompt(let p) = overlay, prompt(of: was)?.id != p.id { router.announce(p.question) }
        if overlayHasField, !Self.hasField(was) || isNew { router.placesCaret = true }
        router.present(self)
    }

    /// Which overlay it is, whatever is in it: a new one's field is a new field.
    private static func kind(_ overlay: Overlay) -> AnyHashable {
        switch overlay {
        case .sheet: 0
        case .menu: 1
        case .palette: 2
        case .prompt(let p): AnyHashable(p.id)
        }
    }

    private func prompt(of overlay: Overlay?) -> KeyPrompt? { if case .prompt(let p) = overlay { p } else { nil } }

    func close() {
        guard overlay != nil else { return }
        stop = nil
        overlay = nil
        router?.dismiss(self)
    }

    /// A key while its overlay is up: all of them are the overlay's but ⌘'s.
    /// ⇥ too: it never walks out of what is open into what is under it.
    func overlayTake(_ input: KeyInput) -> Bool {
        if input.stroke.command { return false }
        switch overlay {
        case .sheet: sheetTake(input)
        case .menu: menuTake(input)
        case .palette: paletteTake(input)
        case .prompt: promptTake(input)
        case nil: return false
        }
        return true
    }

    // MARK: The sheet

    /// The sheet's sections as it stands: this surface's keys by group, and
    /// while searching the window's other surfaces' too.
    var sheetSections: [SheetSection] {
        let s = sheet ?? Sheet()
        func rows(_ table: [KeyRow], desk: Int, elsewhere: String?) -> [SheetRow] {
            table.map { SheetRow(id: .init(desk: desk, row: $0.id), row: $0, elsewhere: elsewhere) }
        }
        var out = shown.sections(matching: s.query, long: s.long).map {
            SheetSection(heading: $0.heading, rows: rows($0.rows, desk: 0, elsewhere: nil), strip: $0.strip)
        }
        guard s.searching, !s.query.isEmpty, let router else { return out }
        for (i, desk) in router.others(than: self).enumerated() {
            let name = desk.scopeName ?? ""
            let found = desk.shown.sections(matching: s.query).flatMap(\.rows).filter { $0.id.scope != .shell && $0.id.scope != .window }
            if !found.isEmpty { out.append(SheetSection(heading: name, rows: rows(found, desk: i + 1, elsewhere: name))) }
        }
        return out
    }

    /// The rows in reading order: what the cursor counts.
    var sheetRows: [SheetRow] { sheetSections.flatMap(\.rows) }

    func search(_ query: String) {
        guard var s = sheet, s.query != query else { return }
        s.query = query; s.cursor = 0
        show(.sheet(s))
    }

    func sheetTake(_ input: KeyInput) {
        guard var s = sheet else { return }
        let rows = sheetRows, last = max(0, rows.count - 1)
        switch input.stroke {
        case KeyStroke(.escape):
            guard s.searching else { return close() }
            s = Sheet(long: s.long)
        case KeyStroke(.return):
            if rows.indices.contains(s.cursor), !input.repeating { run(rows[s.cursor]) }
            return
        case KeyStroke(.down): s.cursor = min(last, s.cursor + 1)
        case KeyStroke(.up): s.cursor = max(0, s.cursor - 1)
        case KeyStroke(.pageDown), KeyStroke("d", control: true): s.cursor = min(last, s.cursor + Self.halfPage)
        case KeyStroke(.pageUp), KeyStroke("u", control: true): s.cursor = max(0, s.cursor - Self.halfPage)
        case KeyStroke("j") where !s.searching: s.cursor = min(last, s.cursor + 1)
        case KeyStroke("k") where !s.searching: s.cursor = max(0, s.cursor - 1)
        case KeyStroke("?") where !s.searching:
            s.long.toggle()
            s.cursor = 0
        case KeyStroke("/") where !s.searching: s.searching = true
        default:
            if !s.searching, !input.repeating { pressFromSheet(input) }
            return
        }
        show(.sheet(s))
    }

    private static let halfPage = 8

    /// A key of the surface pressed over its sheet: one that works closes it and runs, one that doesn't says why.
    private func pressFromSheet(_ input: KeyInput) {
        let table = table
        if table.isPrefix(input.stroke), !input.option {
            close()
            _ = take(input)
            return
        }
        switch table.resolve(input) {
        case .run:
            close()
            _ = take(input)
        case .off(_, let why): router?.say(why)
        case .none, .inert: router?.say("\(input.stroke.keycap) is not a key here; esc closes")
        }
    }

    /// A row of the sheet, by ↩ or a click.
    func run(_ row: SheetRow) {
        if let elsewhere = row.elsewhere {
            router?.say("Open \(elsewhere) first")
        } else {
            carryOut { _ = run(row.row, nil) }
        }
    }

    // MARK: The x menu

    func menuTake(_ input: KeyInput) {
        guard let cursor = menu else { return }
        let table = table, rows = table.menu
        func move(_ by: Int) { show(.menu(cursor: max(0, min(rows.count - 1, cursor + by)))) }
        switch input.stroke {
        case KeyStroke(.escape): close()
        case KeyStroke(.down): move(1)
        case KeyStroke(.up): move(-1)
        case KeyStroke(.return):
            if rows.indices.contains(cursor), !input.repeating { run(rows[cursor], nil) }
        case let stroke:
            if let row = table.menuRow(for: stroke) {
                if !input.repeating { run(row, stroke) }
            } else if stroke == KeyStroke("j") {
                move(1)
            } else if stroke == KeyStroke("k") {
                move(-1)
            } else if stroke == KeyStroke("x"), !input.repeating {
                close()
            }
        }
    }

    /// A row of the menu clicked.
    func pickMenu(_ row: KeyRow) {
        if menu != nil { carryOut { _ = run(row, nil) } }
    }

    // MARK: The palette

    /// The field's text.
    func type(_ text: String) {
        guard var p = palette, p.text != text else { return }
        p.text = text
        show(.palette(p))
    }

    func paletteTake(_ input: KeyInput) {
        guard var p = palette else { return }
        switch input.stroke {
        case KeyStroke(.escape): return close()
        case KeyStroke(.delete): return p.text.isEmpty ? close() : ()
        case KeyStroke(.tab), KeyStroke(.down): p.move(1)
        case KeyStroke(.tab, shift: true), KeyStroke(.up): p.move(-1)
        case KeyStroke(.return): return input.repeating ? () : run(line: p.line)
        default: return
        }
        show(.palette(p))
    }

    /// The line typed, or a row clicked.
    func run(line: String) { carryOut { carryOut(line: line) } }

    private func carryOut(line: String) {
        guard let typed = palette, let commands = source.commands else { return }
        switch PaletteCommands.parse(line) {
        case .failure(let problem): say(problem, in: typed)
        case .success(.help): show(.sheet(Sheet()))
        case .success(let command) where command.risk != .none:
            switch commands.ask(command) {
            case .failure(let problem): say(problem, in: typed)
            case .success(let prompt) where command.risk.accepts(prompt): show(.prompt(prompt))
            case .success: say(PaletteProblem("Can't ask about that here"), in: typed)
            }
        case .success(let command):
            // Closed first: the command may open something of its own.
            close()
            if let problem = commands.run(command), overlay == nil { say(problem, in: typed) }
        }
    }

    private func say(_ problem: PaletteProblem, in state: PaletteState) {
        var state = state
        state.problem = problem.message
        show(.palette(state))
        router?.announce(problem.message)
    }

    // MARK: The prompt

    var promptText: String {
        get { prompt?.text ?? "" }
        set {
            guard var p = prompt, p.text != newValue else { return }
            p.text = newValue
            show(.prompt(p))
        }
    }

    /// Where ⇥ has stepped in the prompt, where it reaches buttons on this
    /// Mac: one of them, or its field (nil). Luna's own stop, not SwiftUI's
    /// focus: the keys stay the prompt's, so ↩ on the button that destroys
    /// still does nothing.
    enum Stop: Hashable { case cancel, verb }

    private(set) var stop: Stop?

    private func step(forward: Bool, hasField: Bool) {
        let stops: [Stop?] = hasField ? [nil, .cancel, .verb] : [.cancel, .verb]
        let at = stops.firstIndex(of: stop)
        stop = at.map { stops[($0 + (forward ? 1 : -1) + stops.count) % stops.count] } ?? (forward ? stops[0] : stops[stops.count - 1])
    }

    /// Its field took the cursor (a click): it is where ⇥ is now.
    func fieldTaken() {
        if stop != nil { stop = nil }
    }

    /// A key on a stop: space and ↩ press Cancel, and the verb where ↩ may
    /// answer. A verb only y answers is pressed by y or a click alone.
    private func pressStop(_ stop: Stop, _ input: KeyInput, _ p: KeyPrompt) -> Bool {
        guard input.stroke == KeyStroke(.space) || input.stroke == KeyStroke(.return), !input.repeating else { return false }
        guard stop == .cancel || p.accepts == .yOrReturn else { return true }
        if stop == .cancel { close() } else { answerPrompt(shown: p) }
        return true
    }

    func promptTake(_ input: KeyInput) {
        guard var p = prompt else { return }
        if input.stroke == KeyStroke(.tab) || input.stroke == KeyStroke(.tab, shift: true) {
            guard router?.tabReachesButtons() == true else { return }
            step(forward: !input.stroke.shift, hasField: p.hasField)
            // Back in the field: its caret where the words end, not over them.
            if p.hasField, stop == nil { router?.placesCaret = true }
            return show(.prompt(p))
        }
        if let stop, pressStop(stop, input, p) { return }
        settle(p.take(input), p)
    }

    /// A row of its list clicked: the cursor goes there, a tick ticks.
    func pick(_ index: Int) {
        guard var p = prompt else { return }
        if case .rows = p.body { p.toggle(index) } else { p.point(at: index) }
        show(.prompt(p))
    }

    /// Its button, with the prompt the button was drawn for: one that has
    /// changed since is not what was clicked.
    func answerPrompt(shown: KeyPrompt) {
        guard var p = prompt, p == shown else { return }
        carryOut { settle(p.submit(), p) }
    }

    /// A row's own button, as its key.
    func answerPrompt(shown: KeyPrompt, with index: Int) {
        guard var p = prompt, p == shown else { return }
        p.point(at: index)
        carryOut { settle(p.submit(), p) }
    }

    func cancelPrompt(shown: KeyPrompt) {
        if prompt?.id == shown.id { close() }
    }

    /// A live list's rows, for the prompt they were asked by; a late answer to one since closed is dropped.
    func offer(_ options: [KeyPrompt.Option], status: String? = nil, for id: KeyPrompt.ID) {
        guard var p = prompt, p.id == id else { return }
        p.offer(options, status: status)
        show(.prompt(p))
    }

    private func settle(_ step: KeyPrompt.Step, _ p: KeyPrompt) {
        switch step {
        case .pass: break
        case .stay:
            let said = prompt?.problem
            show(.prompt(p))
            if let problem = p.problem, problem != said { router?.announce(problem) }
        case .cancelled: close()
        case .answered(let reply):
            let router = router
            close()
            // Closed either way: what it asked about may have moved on while it was read.
            func send() { if let moved = p.send(reply) { router?.say(moved) } }
            if let router { router.answering(send) } else { send() }
        }
    }
}
