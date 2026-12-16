import SwiftUI
import LunaDesign

/// One thing that needs you on one line, with its one action: the kind's
/// glyph · who · what · the button. What the Chat shows when an answer is
/// about Luna ("the Inbox's rows"), and anywhere a list of what waits is
/// wanted instead of the card. Its button is the card's primary, through the
/// same `InboxDeck.perform`, still only from the click; a question, which
/// takes more than one press, opens its card in the Inbox ("Answer…").
struct NotchInboxRow: View {
    let entry: InboxQueue.Entry
    var deck: InboxDeck = .shared
    var now = Date()

    /// The row's one button: the card's primary, or "Answer…" for a question.
    nonisolated static func action(_ e: InboxQueue.Entry) -> InboxQueue.Button? {
        if e.kind == .question, e.question?.answerable == true {
            return InboxQueue.Button(action: .answer, title: "Answer…", style: .primary)
        }
        return InboxQueue.buttons(e).first
    }

    /// Whether the row's button opens the card in the Inbox rather than
    /// acting: "Answer…", a question that takes more than one press. A
    /// question the notch can't answer acts ("Open session ↗").
    nonisolated static func opensCard(_ b: InboxQueue.Button) -> Bool { b.action == .answer }

    /// The row's button, pressed.
    static func press(_ b: InboxQueue.Button, on e: InboxQueue.Entry, deck: InboxDeck = .shared) {
        if opensCard(b) { deck.showInInbox(e) } else { deck.perform(b.action, on: e) }
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: entry.kind.symbol).font(.system(size: 11, weight: .semibold))
                .foregroundStyle(NotchInboxCard.kindInk(entry.kind)).frame(width: 16)
            Text(InboxQueue.who(entry)).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(NotchInk.primary)
            Text(InboxQueue.line(entry)).font(.system(size: 11.5)).foregroundStyle(NotchInk.secondary)
            Spacer(minLength: 8)
            Text(InboxQueue.age(entry.since, now: now)).font(.system(size: 10.5)).monospacedDigit().foregroundStyle(NotchInk.tertiary)
            if let b = Self.action(entry) {
                NotchButton(b.title, kind: .secondary, opensWindow: b.opensWindow) {
                    Self.press(b, on: entry, deck: deck)
                }
            }
        }
        .lineLimit(1)
        .frame(minHeight: 28)
    }
}
