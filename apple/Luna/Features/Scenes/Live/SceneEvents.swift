import SwiftUI
import BuddyEngine

/// The four things worth coming out of the notch to say.
enum SceneEventKind: String, CaseIterable, Sendable {
    case morning, taskDone, github, focusBreak

    var label: String {
        switch self {
        case .morning: "Morning hello"
        case .taskDone: "Long task done"
        case .github: "GitHub waiting"
        case .focusBreak: "Focus break"
        }
    }

    /// The event with its message. `count` is shown on GitHub's placard.
    func event(text: String, actions: [String]? = nil, count: Int? = nil) -> SceneEvent {
        switch self {
        case .morning:
            SceneEvent(id: rawValue, label: label, source: "Good morning", icon: "sun", accent: BotState.approval.hex,
                       text: text, actions: actions ?? ["Show me", "Later"], emote: .yawn, then: .happy)
        case .taskDone:
            SceneEvent(id: rawValue, label: label, source: "Claude Code", icon: "check", accent: BotState.finished.hex,
                       text: text, actions: actions ?? ["Open session", "Dismiss"], emote: .proud, prop: .envelope)
        case .github:
            SceneEvent(id: rawValue, label: label, source: "GitHub", icon: "pr", accent: BotState.thinking.hex,
                       text: text, actions: actions ?? ["Review", "Later"], emote: .surprised, prop: .placard, count: count)
        case .focusBreak:
            SceneEvent(id: rawValue, label: label, source: "Focus", icon: "timer", accent: BotState.dizzy.hex,
                       text: text, actions: actions ?? ["Start break", "Skip"], emote: .dance, prop: .stopwatch)
        }
    }

    /// What "Try a scene" shows: the study's example messages.
    var sample: SceneEvent {
        switch self {
        case .morning: event(text: "Morning! 3 reviews and 1 failing check are waiting from yesterday.")
        case .taskDone: event(text: "Finished “Refactor the auth flow” in 14 min. All tests pass.")
        case .github: event(text: "3 pull requests are waiting for your review — the oldest since yesterday.", count: 3)
        case .focusBreak: event(text: "25 minutes of focus, done. Stretch for 5?")
        }
    }
}

extension SceneLibrary {
    /// How long a message stays when nobody answers, in seconds.
    static let cardLife: CGFloat = 7

    /// An event scene: the buddy comes over to the pointer holding its
    /// prop, lowers it, and a message card opens beside it. `answered` gets
    /// the chosen action, `dismiss` for the card's ×, or `timeout`.
    static func event(_ ev: SceneEvent, answered: @escaping @MainActor (String) -> Void = { _ in }) -> SceneDefinition {
        SceneDefinition(id: "event.\(ev.id)", label: ev.label) { a, st, d in
            try await a.exit(to: st)
            if let p = ev.prop { d.hold(p, event: ev) }
            let c = st.pointer(), side: CGFloat = c.x > a.x ? -1 : 1
            let p = st.clamp(CGPoint(x: c.x + side * a.size * 1.6, y: c.y), margin: a.size * 0.6)
            try await a.go(to: reach(a, st, p))
            a.look = { st.pointer() }; a.emote(ev.emote)
            // lowers the prop, then hands it over: it fades as the card opens in its place
            if d.held != nil {
                try await waitFor(a, 0.35) { d.held?.raise = 1 - Ease.inOut($0) }
                try await waitFor(a, 0.25) { d.held?.alpha = 1 - $0 }
            }
            d.hold(nil)
            let card = SceneCard(event: ev, life: cardLife)
            d.card = card
            var thenSaid = false
            while card.done == nil && card.t < card.life {
                _ = try await a.step()
                if let then = ev.then, !thenSaid, card.t > 1.6 { a.emote(then); thenSaid = true }
            }
            let choice = card.done ?? "timeout"
            while !card.isClosed { _ = try await a.step() }
            d.card = nil
            answered(choice)
            let yes = choice == ev.actions.first
            a.emote(yes ? .happy : choice == "timeout" ? .yawn : .wink)
            if yes { a.engine.wave() }
            try await a.wait(1); a.look = nil
            try await a.home(from: st)
        }
    }
}
