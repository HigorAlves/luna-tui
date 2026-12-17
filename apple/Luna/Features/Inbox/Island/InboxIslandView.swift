import SwiftUI
import LunaDesign

/// The Inbox tab (.inbox): what needs you, one card at a time, oldest first
/// (docs/design/island/island-redesign.html, "Inbox"). The stories bar on top, one
/// segment per item in its kind's colour, those answered green; then the
/// card up (`NotchInboxCard`), with "← 1 of 4 →". The queue is the one
/// `NeedsYou` counts (`InboxDeck.entries`), so the header's "N need you" and
/// the cards always agree. The keys are the deck's, through the island's
/// `takeKeys`, only while this shows.
///
/// GitHub lives here too: the buddy's line about it (`GitHubActivity.say`)
/// in its own colour above the card.
struct InboxIslandView: View {
    var state: IslandState
    var deck: InboxDeck
    @Environment(InboxSay.self) private var say
    @Environment(InboxMachine.self) private var machine

    /// The buddy's line: its theme, read in the body so a new buddy redraws.
    static func voiceHex(_ state: IslandState) -> String { state.theme.island }

    var body: some View {
        let now = Date()
        let entries = deck.entries(now: now)
        let current = deck.current(entries)
        VStack(alignment: .leading, spacing: 7) {
            if let voice = state.githubAnnouncement ?? say.line {
                Text(voice).font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color(hex: Self.voiceHex(state))).lineLimit(1)
            } else if let digest = machine.digestLine, Self.showsDigest(over: current) {
                InboxDigestStrip(line: InboxMachine.awayHead + digest)
            }
            if let current {
                let bar = deck.visit.bar(entries)
                let at = deck.visit.position(entries)
                NotchStoriesBar(segments: bar.segments, current: bar.current, fills: true)
                NotchInboxCard(entry: current, deck: deck, place: .queue(index: at.index, count: at.count),
                               rider: Self.rider(for: current, in: entries),
                               now: now)
                    .id(current.id)
                    .transition(.opacity)
            } else {
                Spacer(minLength: 0)
                Text("Nothing waits on you.").font(.system(size: 15, weight: .semibold)).foregroundStyle(NotchInk.primary)
                Text("Approvals, questions, plans, reviews and P0 messages land here, one at a time.")
                    .font(.system(size: 11.5)).foregroundStyle(NotchInk.tertiary)
                Spacer(minLength: 0)
            }
        }
        .animation(Motion.fade(reduceMotion), value: current?.id)
        .padding(.leading, IslandConst.contentLeading - IslandContentView.sideInset)
        .padding(.trailing, 8)
        .padding(.top, 2).padding(.bottom, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear { deck.sync() }
        .onChange(of: entries.map(\.id)) { _, _ in deck.sync() }
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The digest's strip, over a card that leaves it the room: never an approval's or a question's.
    nonisolated static func showsDigest(over current: InboxQueue.Entry?) -> Bool { current?.kind.blocksAnAgent != true }

    /// The P0 message riding under a card: the oldest, under anything that
    /// does not block an agent (an approval's or a question's card keeps its room).
    nonisolated static func rider(for current: InboxQueue.Entry, in entries: [InboxQueue.Entry]) -> InboxQueue.Entry? {
        guard current.kind != .message, !current.kind.blocksAnAgent else { return nil }
        return entries.first { $0.kind == .message }
    }
}

/// Inbox zero (.inboxZero), after the last answer: the bar full and green,
/// one line saying what you did, and the island closing by itself after a
/// beat (`InboxDeck.zeroBeat`); the buddy plays its happy take.
struct InboxZeroView: View {
    var state: IslandState
    var deck: InboxDeck

    var body: some View {
        let entries = deck.entries()
        let bar = deck.visit.bar(entries)
        VStack(alignment: .leading, spacing: 7) {
            NotchStoriesBar(segments: bar.segments, current: -1, fills: true)
            Text(InboxVisit.headline(answered: deck.visit.answered.count))
                .font(.system(size: 15, weight: .semibold)).foregroundStyle(NotchInk.text(NotchInk.done))
            Text(InboxVisit.summary(deck.visit.outcomes, took: deck.visit.took))
                .font(.system(size: 12)).foregroundStyle(Color.white.opacity(0.7)).lineLimit(1)
            Spacer(minLength: 0)
            Text(InboxVisit.closing(in: deck.closingIn ?? 0, next: deck.nextLine()))
                .font(.system(size: 11.5)).foregroundStyle(NotchInk.tertiary).monospacedDigit()
        }
        .padding(.leading, IslandConst.contentLeading - IslandContentView.sideInset)
        .padding(.trailing, 8)
        .padding(.top, 2).padding(.bottom, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: entries.map(\.id)) { _, _ in deck.sync() }
    }
}
