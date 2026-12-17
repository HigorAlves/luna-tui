import SwiftUI
import LunaDesign
import BuddyEngine

/// The ticket a session runs for, pinned under its header
/// (docs/notch/SESSION-ROADMAP.md §1): its card's head and title, the recipe's
/// phase as stops, the criteria and subtasks ticking as the harness reports
/// them, and the machine's clocks in the board's amber and red. Folds to one
/// line; the title opens the ticket.
struct SessionTicketCard: View {
    let pin: SessionTicket
    let onOpen: () -> Void
    @State private var folded = false
    @State private var showsAll = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let checksShown = 4

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            head
            if !folded {
                if let phase = pin.phase { PhaseStops(phase: phase) }
                if !pin.checks.isEmpty { checklist }
                if !pin.clocks.isEmpty { foot }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(SettingsTheme.card)
        .overlay(alignment: .bottom) { Divider() }
        .animation(Motion.fade(reduceMotion), value: folded)
    }

    private var head: some View {
        HStack(spacing: 8) {
            Image(systemName: pin.card.symbol)
                .font(.system(size: 11, weight: .medium)).foregroundStyle(SettingsTheme.accent)
                .frame(width: 22, height: 22)
                .background(SettingsTheme.accentWash, in: .rect(cornerRadius: 6, style: .continuous))
            Button(action: onOpen) {
                HStack(spacing: 6) {
                    Text(pin.card.kicker).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                    Text(pin.card.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                }
            }
            .buttonStyle(.plain)
            .help("Open the ticket on the board")
            if folded, pin.criteria.total > 0 {
                Text("\(pin.criteria.done)/\(pin.criteria.total)").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if let priority = pin.card.priority, priority != .none { PriorityGlyph(priority: priority) }
            ForEach(pin.card.badges, id: \.text) { badge in MentionPill(text: badge.text, tone: badge.tone) }
            Button { folded.toggle() } label: {
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
                    .rotationEffect(.degrees(folded ? -90 : 0)).foregroundStyle(.secondary)
                    .frame(width: 20, height: 20).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help(folded ? "Show the ticket" : "Fold the ticket")
        }
    }

    private var checklist: some View {
        let shown = showsAll ? pin.checks : Array(pin.checks.prefix(Self.checksShown))
        return VStack(alignment: .leading, spacing: 3) {
            ForEach(Array(shown.enumerated()), id: \.offset) { _, c in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: c.done ? "checkmark.square.fill" : "square")
                        .foregroundStyle(c.done ? MentionCard.ink(.done) : Color.secondary)
                    Text(c.text).foregroundStyle(c.done ? .secondary : .primary).strikethrough(c.done, color: .secondary)
                        .lineLimit(1)
                    if c.kind == .subtask { Text("subtask").font(.system(size: 10)).foregroundStyle(.tertiary) }
                }
            }
            if pin.checks.count > Self.checksShown {
                Button(showsAll ? "Show fewer" : "\(pin.checks.count - Self.checksShown) more") { showsAll.toggle() }
                    .buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 12))
    }

    private var foot: some View {
        HStack(spacing: 10) {
            // The study's clock chips: grey under 80 %, amber from 80 %, red past.
            ForEach(Array(pin.clocks.enumerated()), id: \.offset) { _, c in
                Label("\(c.label) \(BoardClocks.text(c))", systemImage: c.kind == .waiting ? "hourglass" : c.kind == .due ? "calendar" : "clock")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(c.tone == .plain ? Color.secondary : MentionCard.ink(Self.tone(c.tone)))
                    .padding(.horizontal, 7).frame(height: 18)
                    .background(MentionCard.wash(Self.tone(c.tone)), in: Capsule())
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: 11))
        .labelStyle(.titleAndIcon)
    }

    /// A clock's tone as the cards' (amber is waiting's colour, red the alarm's).
    static func tone(_ t: BoardClocks.Clock.Tone) -> MentionCardModel.Tone {
        switch t {
        case .plain: .plain
        case .warn: .waiting
        case .over: .alarm
        }
    }
}

/// The recipe's phases as stops: "IMPLEMENTING · 2 of 5", the current one ringed.
struct PhaseStops: View {
    let phase: SessionTicket.Phase

    var body: some View {
        HStack(spacing: 8) {
            Text("\(phase.name.uppercased()) · \(phase.number) of \(phase.total)")
                .font(.system(size: 11, weight: .bold)).tracking(0.6)
                .foregroundStyle(InspectorInk.working)
            HStack(spacing: 0) {
                ForEach(1...max(1, phase.total), id: \.self) { n in
                    Circle()
                        .fill(n < phase.number ? Color(hex: BotState.working.hex) : n == phase.number ? Color.clear : Color.primary.opacity(0.18))
                        .overlay(Circle().strokeBorder(n == phase.number ? Color(hex: BotState.working.hex) : .clear, lineWidth: 2))
                        .frame(width: 8, height: 8)
                    if n < phase.total {
                        Rectangle().fill(n < phase.number ? Color(hex: BotState.working.hex) : Color.primary.opacity(0.18)).frame(height: 2)
                    }
                }
            }
            .frame(maxWidth: 220)
        }
    }
}
