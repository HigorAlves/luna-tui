import SwiftUI
import LunaDesign

/// The end of a focus (docs/design/island/island-redesign.html, "Focus" · the
/// end): what you did, what happened beside you, what was held, then the
/// choice. The break starts on ↩; "+10 m" moves it later; the next focus
/// never starts by itself.
struct FocusRecapCard: View {
    let recap: FocusRecap
    var session: FocusSession
    var state: IslandState

    var body: some View {
        let done = NotchInk.text(NotchInk.done)
        FocusCard {
            HStack(spacing: 8) {
                Text("FOCUS DONE · \(recap.index) of \(recap.total)").font(.system(size: 10.5, weight: .bold)).foregroundStyle(done)
                Spacer(minLength: 0)
                FocusPips(total: recap.total, done: recap.index)
            }
            Text(recap.headline).font(.system(size: 15, weight: .semibold)).foregroundStyle(NotchInk.primary).lineLimit(1)
            VStack(alignment: .leading, spacing: 4) {
                if let pair = recap.pair {
                    HStack(spacing: 6) {
                        Image(systemName: pair.state == .finished ? "checkmark" : "circle.dashed")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(pair.state == .finished ? done : NotchInk.text(NotchInk.working))
                        Text(pair.line).lineLimit(1)
                    }
                }
                if let held = recap.heldLine {
                    HStack(spacing: 6) {
                        Circle().fill(Color(hex: NotchInk.needsYou)).frame(width: 7, height: 7)
                        Text(held).lineLimit(1)
                    }
                }
            }
            .font(.system(size: 11.5)).foregroundStyle(NotchInk.secondary)
            Spacer(minLength: 0)
            // The board's words when they fit; shorter on a narrower island, never a button dropped.
            // The button counts what still waits for the Inbox, never one answered since or GitHub's lines.
            let waiting = session.heldForInbox().count
            ViewThatFits(in: .horizontal) {
                choices(more: "+10 m, I'm in the flow", held: "See the \(waiting) held ›", waiting: waiting)
                choices(more: "+10 m", held: "See \(waiting) held ›", waiting: waiting)
            }
        }
    }
}

extension FocusRecapCard {
    fileprivate func choices(more: String, held: String, waiting: Int) -> some View {
        HStack(spacing: 8) {
            NotchButton("Break \(recap.breakMinutes) m", kind: .tinted(NotchInk.done, darkInk: true), key: "↩") { session.startBreak() }
            NotchButton(more) { session.extend() }.help("Ten more minutes: the break moves later")
            if waiting > 0 {
                NotchButton(held) { state.open(.inbox) }
            }
            Spacer(minLength: 0)
        }
    }
}

/// The buddy's break idea, in its own voice.
struct BreakIdeaCard: View {
    let idea: BreakIdea
    let voice: Color

    var body: some View {
        FocusCard {
            Spacer(minLength: 0)
            VStack(spacing: 4) {
                Image(systemName: idea.symbol).font(.system(size: 22, weight: .regular)).foregroundStyle(voice).frame(height: 28)
                Text(idea.text).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(NotchInk.primary)
                Text("Buddy's break idea · the next focus starts when you say")
                    .font(.system(size: 11)).foregroundStyle(NotchInk.tertiary)
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            Spacer(minLength: 0)
        }
    }
}
