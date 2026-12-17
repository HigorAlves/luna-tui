import CoreGraphics
import Foundation

/// A request against the world: what Luna still has to ask, the plan it will
/// show, a refusal, or a question for the chat.
///
/// Pure, so every decision is tested without a model or a window. The planner
/// only ever names windows that are in the snapshot, and it never moves
/// anything: a plan is shown first and carried out on the user's confirm.
enum RequestPlanner {

    /// The most choices one question offers: they are keyed 1 to 4.
    static let maxOptions = AskFlow.maxOptions

    static func plan(_ request: LunaRequest, world: WorldSnapshot) -> PlannerOutcome {
        guard let intent = request.intent else { return .chat }
        switch intent {
        case .question:   return .chat
        case .forbidden:  return .refuse(refusal(for: request.forbidden))
        case .startFocus: return startFocus(request, world)
        case .stopFocus:  return stopFocus(world)
        // Undo puts back what Luna last did, focus included, so it needs no
        // permission of its own.
        case .undo:       return .plan(ActionPlan(undo: true, lines: ["Undo the last change"], done: "Undone."))
        default:          break
        }
        // Everything else moves or reads windows.
        if let refusal = cannotMoveWindows(world) { return .refuse(refusal) }
        switch intent {
        case .arrange:      return arrange(request, world)
        case .snap:         return snap(request, world)
        case .otherDisplay: return otherDisplay(request, world)
        case .putBackDesk:  return putBack(request, world)
        case .saveDesk:     return saveDesk(request)
        case .park:         return park(request, world)
        case .bringBack:    return bringBack(request, world)
        case .question, .forbidden, .startFocus, .stopFocus, .undo: return .chat
        }
    }

    // MARK: - Refusals

    /// What Luna never does, each with where the user does it instead.
    static func refusal(for kind: LunaRequest.Forbidden?) -> Refusal {
        switch kind {
        case .approve:
            Refusal(message: "I don't approve Claude Code's requests.", whereToDoIt: "Approve it in the notch, with your own click.")
        case .email:
            Refusal(message: "I don't send email.", whereToDoIt: "Drop the file on the notch and press Send.")
        case .closeQuitDelete:
            Refusal(message: "I don't close, quit or delete anything.", whereToDoIt: "Do it in the app itself.")
        case .typeIntoApp:
            Refusal(message: "I don't type into apps.", whereToDoIt: "Hold ⌃⌥Space to dictate where your cursor is.")
        case nil:
            Refusal(message: "That's yours to do.", whereToDoIt: "Do it in the app itself.")
        }
    }

    /// Why no window can move: the App Store build never can, the direct
    /// build needs Accessibility.
    private static func cannotMoveWindows(_ world: WorldSnapshot) -> Refusal? {
        if world.appStore {
            return Refusal(message: "Moving windows needs Luna's direct build.", whereToDoIt: "Get it from Luna's website.")
        }
        guard !world.canMoveWindows else { return nil }
        return Refusal(message: "Luna needs Accessibility to move windows.", whereToDoIt: "Settings → Snapping.")
    }

    // MARK: - Arrange

    private static func arrange(_ request: LunaRequest, _ world: WorldSnapshot) -> PlannerOutcome {
        // A desk picked as the answer to "how": put it back.
        if request.desk != nil { return putBack(request, world) }
        guard let style = request.style else { return .ask(howToArrange(request, world)) }
        let displays = request.scope == .allDisplays ? world.displays : [world.frontDisplay].compactMap { $0 }
        var names = Names(), moves: [PlannedMove] = [], lines: [String] = [], placed = 0
        for display in displays {
            let windows = Array(world.windows(on: display).prefix(ArrangeStyles.most))
            let frames = ArrangeStyles.frames(style, count: windows.count, portrait: display.height > display.width)
            for (window, frame) in zip(windows, frames) {
                placed += 1
                let name = names.next(window)
                let to = WindowGrid.rect(frame, in: display, padding: world.padding)
                // Already there: left alone, but still counted as arranged.
                guard !SnapCycle.isClose(window.frame, to) else { continue }
                moves.append(PlannedMove(window: window, to: to))
                lines.append("\(name) → \(PlanWords.describe(frame))")
            }
        }
        guard placed > 0 else { return .nothing("There are no windows to arrange.") }
        guard !moves.isEmpty else { return .nothing("They're already \(words(style)).") }
        return .plan(ActionPlan(moves: moves, lines: lines, done: "\(count(placed, "window")), \(words(style))."))
    }

    /// The three styles, drawn for the windows on the front display, and the
    /// first saved desk by key.
    private static func howToArrange(_ request: LunaRequest, _ world: WorldSnapshot) -> AskQuestion {
        let display = world.frontDisplay ?? .zero
        let windows = Array(world.windows(on: display).prefix(ArrangeStyles.most))
        let n = windows.count, portrait = display.height > display.width
        let front = windows.first?.appName ?? "The front window"
        var choices: [Choice] = [
            ("One in front", n > 1 ? "\(front) large, the rest beside it" : "\(front) large",
             .style(.oneInFront, count: n, portrait: portrait), LunaRequest(style: .oneInFront)),
            ("Even grid", "\(count(n, "window")), all the same size",
             .style(.evenGrid, count: n, portrait: portrait), LunaRequest(style: .evenGrid)),
            ("Side by side", n > 1 ? "\(windows[0].appName) and \(windows[1].appName)" : "\(front) alone",
             .style(.sideBySide, count: n, portrait: portrait), LunaRequest(style: .sideBySide)),
        ]
        if let desk = byKey(world.desks).first {
            choices.append((desk.name, "Saved desk", .desk(desk), LunaRequest(desk: desk.name)))
        }
        return AskQuestion(title: "How should I arrange them?", options: options(choices), request: request)
    }

    // MARK: - One window

    private static func snap(_ request: LunaRequest, _ world: WorldSnapshot) -> PlannerOutcome {
        guard let app = request.app else { return .ask(whichApp(request, world, title: "Which window?")) }
        guard let window = frontWindow(of: app, world), let display = world.display(of: window)
        else { return .nothing("\(app) has no window open.") }
        guard let zone = request.zone else { return .ask(whereTo(request, window)) }
        let frame = place(zone, on: display, world)
        let to = WindowGrid.rect(frame, in: display, padding: world.padding)
        let spot = PlanWords.describe(frame)
        guard !SnapCycle.isClose(window.frame, to) else { return .nothing("\(window.appName) is already there.") }
        return .plan(ActionPlan(moves: [PlannedMove(window: window, to: to)],
                                lines: ["\(window.appName) → \(spot)"], done: "\(window.appName), \(spot)."))
    }

    private static func otherDisplay(_ request: LunaRequest, _ world: WorldSnapshot) -> PlannerOutcome {
        guard world.displays.count > 1 else { return .nothing("There's only one display.") }
        guard let app = request.app else { return .ask(whichApp(request, world, title: "Which window?")) }
        let ordered = DisplayOrder.sorted(world.displays)
        guard let window = frontWindow(of: app, world), let from = world.display(of: window),
              let index = ordered.firstIndex(of: from),
              let next = DisplayMove.neighbour(of: index, count: ordered.count, .next)
        else { return .nothing("\(app) has no window open.") }
        let display = ordered[next]
        // Where it was, as the same share of the other display, unless a place was said.
        let to = request.zone.map { WindowGrid.rect(place($0, on: display, world), in: display, padding: world.padding) }
            ?? DisplayMove.frame(window.frame, from: from, to: display)
        let other = ordered.count == 2 ? "other display" : "next display"
        return .plan(ActionPlan(moves: [PlannedMove(window: window, to: to)],
                                lines: ["\(window.appName) → \(other)"], done: "\(window.appName), on the \(other)."))
    }

    /// A zone's grid frame on a display, a third turned into a row on a tall
    /// one as a snap does.
    private static func place(_ zone: LunaRequest.Zone, on display: CGRect, _ world: WorldSnapshot) -> GridFrame {
        let frame = target(zone)
        return world.portraitThirds ? PortraitThirds.frame(frame, usable: display) : frame
    }

    private static func target(_ zone: LunaRequest.Zone) -> GridFrame {
        SnapCommand.defaults.first { $0.id == zone.command }?.target
            ?? GridFrame(col: 0, row: 0, cols: WindowGrid.columns, rows: WindowGrid.rows)
    }

    private static func whichApp(_ request: LunaRequest, _ world: WorldSnapshot, title: String) -> AskQuestion {
        let front = world.frontDisplay
        let choices: [Choice] = world.apps.map { w in
            let detail = world.displays.count < 2 ? "" : world.display(of: w) == front ? "This display" : "Other display"
            return (w.appName, detail, .app(bundleId: w.bundleId), LunaRequest(app: w.appName))
        }
        return AskQuestion(title: title, options: options(choices), request: request)
    }

    /// The four places people ask for most, with the shortcut that does each.
    private static func whereTo(_ request: LunaRequest, _ window: WorldSnapshot.Window) -> AskQuestion {
        let zones: [LunaRequest.Zone] = [.left, .right, .maximize, .center]
        let choices: [Choice] = zones.map { zone in
            let frame = target(zone)
            let key = SnapCommand.defaults.first { $0.id == zone.command }?.shortcut?.display ?? ""
            return (sentence(PlanWords.describe(frame)), key, .zone(frame), LunaRequest(zone: zone))
        }
        return AskQuestion(title: "Where should \(window.appName) go?", options: options(choices), request: request)
    }

    // MARK: - Desks

    private static func putBack(_ request: LunaRequest, _ world: WorldSnapshot) -> PlannerOutcome {
        guard !world.desks.isEmpty else { return .nothing("There are no saved desks yet.") }
        guard let name = request.desk else {
            let choices: [Choice] = byKey(world.desks).map {
                ($0.name, count($0.windowCount, "window"), .desk($0), LunaRequest(desk: $0.name))
            }
            return .ask(AskQuestion(title: "Which desk?", options: options(choices), request: request))
        }
        guard let desk = desk(named: name, world) else { return .nothing("There's no desk called \(name).") }
        let moves = world.deskMoves[desk.id] ?? []
        guard !moves.isEmpty else { return .nothing("Nothing to move for \(desk.name).") }
        var names = Names()
        let lines = moves.map { move in
            let display = world.displays.first { $0.contains(CGPoint(x: move.to.midX, y: move.to.midY)) }
                ?? world.frontDisplay ?? move.to
            return "\(names.next(move.window)) → \(PlanWords.describe(move.to, on: display))"
        }
        return .plan(ActionPlan(moves: moves, lines: lines, done: "\(desk.name) is back."))
    }

    private static func saveDesk(_ request: LunaRequest) -> PlannerOutcome {
        .plan(ActionPlan(saveDesk: .some(request.desk), lines: ["Save as \(request.desk ?? "a new desk")"],
                         done: "Saved as \(request.desk ?? "a desk")."))
    }

    /// Desks in key order, the unkeyed ones last.
    private static func byKey(_ desks: [DeskSummary]) -> [DeskSummary] {
        desks.enumerated()
            .sorted { ($0.element.slot == 0 ? 10 : $0.element.slot, $0.offset) < ($1.element.slot == 0 ? 10 : $1.element.slot, $1.offset) }
            .map(\.element)
    }

    private static func desk(named name: String, _ world: WorldSnapshot) -> DeskSummary? {
        world.desks.first { same($0.name, name) }
    }

    // MARK: - Parking

    private static func park(_ request: LunaRequest, _ world: WorldSnapshot) -> PlannerOutcome {
        guard let apps = request.apps, !apps.isEmpty else {
            return .ask(whichApp(request, world, title: "Which app should I park?").answering { LunaRequest(apps: [$0]) })
        }
        let windows = world.windows.filter { w in apps.contains { same($0, w.appName) } }
        guard !windows.isEmpty else { return .nothing("\(list(apps)) has no window open.") }
        var names = Names()
        let lines = windows.map { "\(names.next($0)) → parked" }
        let done = windows.count == 1 ? "\(windows[0].appName), parked." : "\(count(windows.count, "window")), parked."
        return .plan(ActionPlan(park: windows, lines: lines, done: done))
    }

    private static func bringBack(_ request: LunaRequest, _ world: WorldSnapshot) -> PlannerOutcome {
        guard !world.parked.isEmpty else { return .nothing("Nothing is parked.") }
        let names = world.parked.map(\.appName)
        guard let apps = request.apps ?? (names.count == 1 ? names : nil), !apps.isEmpty else {
            var seen = Set<String>()
            let choices: [Choice] = names.filter { seen.insert($0).inserted }.map {
                ($0, "Parked", .app(bundleId: nil), LunaRequest(apps: [$0]))
            }
            return .ask(AskQuestion(title: "Which should I bring back?", options: options(choices), request: request))
        }
        let picked = world.parked.filter { p in apps.contains { same($0, p.appName) } }
        guard let first = picked.first else { return .nothing("\(list(apps)) isn't parked.") }
        let lines = picked.map { "\($0.appName) → back" }
        let done = picked.count == 1 ? "\(first.appName) is back." : "\(count(picked.count, "window")), back."
        return .plan(ActionPlan(bringBack: picked.map(\.ticket), lines: lines, done: done))
    }

    // MARK: - Focus

    /// What a focus asked for says when one already runs.
    static let focusAlreadyRunning = "A focus is already running."

    private static func startFocus(_ request: LunaRequest, _ world: WorldSnapshot) -> PlannerOutcome {
        guard !world.focusRunning else { return .nothing(focusAlreadyRunning) }
        var desk: DeskSummary?
        // A desk goes out only where windows can move and snapping is on, as
        // `FocusDesk` puts one out; the focus runs either way.
        if let name = request.desk, world.canMoveWindows, !world.appStore, world.snappingOn {
            guard let named = self.desk(named: name, world) else { return .nothing("There's no desk called \(name).") }
            desk = named
        }
        let line = ["Focus", request.minutes.map { "\($0) min" }, desk?.name].compactMap { $0 }.joined(separator: " · ")
        let done = request.minutes.map { "Focusing for \($0) minutes." } ?? "Focusing."
        return .plan(ActionPlan(focus: .start(minutes: request.minutes, desk: desk?.id), lines: [line], done: done))
    }

    private static func stopFocus(_ world: WorldSnapshot) -> PlannerOutcome {
        guard world.focusRunning else { return .nothing("No focus is running.") }
        return .plan(ActionPlan(focus: .stop, lines: ["Stop focus"], done: "Focus stopped."))
    }

    // MARK: - Helpers

    private typealias Choice = (name: String, detail: String, thumbnail: AskOption.Thumbnail, answer: LunaRequest)

    /// The first four choices, numbered from 1.
    private static func options(_ choices: [Choice]) -> [AskOption] {
        choices.prefix(maxOptions).enumerated().map { i, c in
            AskOption(id: i + 1, name: c.name, detail: c.detail, thumbnail: c.thumbnail, answer: c.answer)
        }
    }

    private static func frontWindow(of app: String, _ world: WorldSnapshot) -> WorldSnapshot.Window? {
        world.windows.first { same($0.appName, app) }
    }

    /// App and desk names as said: the model may change their case.
    private static func same(_ a: String, _ b: String) -> Bool {
        a.caseInsensitiveCompare(b) == .orderedSame
    }

    private static func words(_ style: LunaRequest.Style) -> String {
        switch style {
        case .oneInFront: "one in front"
        case .evenGrid:   "even grid"
        case .sideBySide: "side by side"
        }
    }

    private static func count(_ n: Int, _ noun: String) -> String { "\(n) \(n == 1 ? noun : noun + "s")" }

    private static func list(_ apps: [String]) -> String { apps.joined(separator: " and ") }

    private static func sentence(_ s: String) -> String { s.prefix(1).uppercased() + s.dropFirst() }

    /// Window names in a plan: the app's, numbered from its second window on
    /// ("Safari 2"), as Fill the rest's chips are.
    private struct Names {
        private var seen: [String: Int] = [:]
        mutating func next(_ window: WorldSnapshot.Window) -> String {
            let n = seen[window.appName, default: 0] + 1
            seen[window.appName] = n
            return n == 1 ? window.appName : "\(window.appName) \(n)"
        }
    }
}

private extension AskQuestion {
    /// The same choices, each answering with what `answer` makes of its name.
    func answering(_ answer: (String) -> LunaRequest) -> AskQuestion {
        var q = self
        q.options = options.map { var o = $0; o.answer = answer(o.name); return o }
        return q
    }
}
