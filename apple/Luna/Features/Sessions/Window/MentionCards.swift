import SwiftUI
import LunaDesign
import BuddyEngine

/// What a message named with `@`, under its bubble, as Claude's app draws
/// what a message carries: a card a mention, as wide as the bubble, saying
/// what the ticket, pull request, Jira issue or thread is now (its stage and
/// priority, checks, status, the first words, what is ticked, the facts),
/// opening where it lives on a click. Two show; "+N more" unfolds the rest.
/// Read when drawn (`MentionSources.card`), so a ticket that moved shows where
/// it is; one Luna no longer holds says so.
struct MentionCards: View {
    let mentions: [SessionMention]
    /// What a card shows; snapshots hand in their own.
    var resolve: @MainActor (MentionRef) -> MentionCardModel? = { MentionSources.card($0) }
    @State private var unfolded = false

    static let shownFolded = 2
    static let width: CGFloat = 460

    nonisolated static func shown(_ count: Int, unfolded: Bool) -> (shown: Int, more: Int) {
        unfolded || count <= shownFolded + 1 ? (count, 0) : (shownFolded, count - shownFolded)
    }

    var body: some View {
        let split = Self.shown(mentions.count, unfolded: unfolded)
        VStack(alignment: .trailing, spacing: 6) {
            ForEach(mentions.prefix(split.shown), id: \.self) { m in
                MentionCard(mention: m, card: resolve(m.ref))
            }
            if split.more > 0 {
                Button { unfolded = true } label: {
                    Label("\(split.more) more", systemImage: "chevron.down")
                        .font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                        .padding(.horizontal, 10).frame(height: 24)
                        .background(Color.primary.opacity(0.05), in: Capsule())
                }
                .buttonStyle(.plain)
                .help("Show every item this message mentioned")
            }
        }
    }
}

struct MentionCard: View {
    let mention: SessionMention
    let card: MentionCardModel?
    @State private var hovering = false

    var body: some View {
        let source = mention.ref.source
        Button { MentionSources.open(mention.ref) } label: {
            VStack(alignment: .leading, spacing: 7) {
                header(source)
                Text(card?.title ?? "@" + mention.token)
                    .font(.system(size: 14, weight: .semibold)).lineLimit(2).multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                if let card {
                    if !card.excerpt.isEmpty {
                        Text(card.excerpt).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(3)
                            .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    }
                    if card.progress != nil || !card.facts.isEmpty { foot(card) }
                } else {
                    Text(Self.subtitle(token: mention.token, detail: nil, source: source))
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
            .padding(12)
            .frame(width: MentionCards.width, alignment: .leading)
            .background(hovering ? SettingsTheme.selection : SettingsTheme.card, in: .rect(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(SettingsTheme.cardStroke, lineWidth: 1))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(card == nil ? "Luna doesn't hold this \(source.label.lowercased()) right now" : "Open \(card?.title ?? mention.token)")
    }

    /// The kind and its id on the left; priority, stage, status and checks on the right.
    private func header(_ source: MentionSource) -> some View {
        HStack(spacing: 7) {
            Image(systemName: card?.symbol ?? source.symbol)
                .font(.system(size: 11, weight: .medium)).foregroundStyle(SettingsTheme.accent)
                .frame(width: 22, height: 22)
                .background(SettingsTheme.accentWash, in: .rect(cornerRadius: 6, style: .continuous))
            Text(card?.kicker ?? "@" + mention.token)
                .font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 8)
            if let priority = card?.priority, priority != .none {
                HStack(spacing: 3) {
                    PriorityGlyph(priority: priority)
                    Text(priority.label).font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            ForEach(card?.badges ?? [], id: \.text) { badge in MentionPill(text: badge.text, tone: badge.tone) }
        }
    }

    /// What is ticked, as a count and a thin bar, then the facts.
    private func foot(_ card: MentionCardModel) -> some View {
        HStack(spacing: 12) {
            if let p = card.progress {
                HStack(spacing: 5) {
                    Image(systemName: p.done == p.total ? "checkmark.square.fill" : "checkmark.square")
                        .foregroundStyle(p.done == p.total ? Self.ink(.done) : Color.secondary)
                    Text("\(p.done)/\(p.total) \(p.label)")
                    MeterBar(fraction: p.fraction, tint: p.done == p.total ? Color(hex: BotState.finished.hex) : SettingsTheme.accent)
                        .frame(width: 48)
                }
            }
            ForEach(card.facts, id: \.text) { fact in
                Label(fact.text, systemImage: fact.symbol).lineLimit(1)
                    .foregroundStyle(fact.tone == .plain ? Color.secondary : Self.ink(fact.tone))
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: 11))
        .labelStyle(TightLabel())
    }

    /// A state's text: the study's dark shade on a light page, light on a dark one (`InspectorInk`).
    static func ink(_ tone: MentionCardModel.Tone) -> Color {
        switch tone {
        case .plain: .secondary
        case .working: InspectorInk.working
        case .waiting: InspectorInk.approval
        case .alarm: InspectorInk.removed
        case .done: InspectorInk.added
        }
    }

    /// A state's fill: its island colour at 16 %; a plain one the study's tile.
    static func wash(_ tone: MentionCardModel.Tone) -> Color {
        switch tone {
        case .plain: Color.primary.opacity(0.05)
        case .working: Color(hex: BotState.working.hex).opacity(0.16)
        case .waiting: Color(hex: BotState.approval.hex).opacity(0.16)
        case .alarm: Color(hex: BotState.error.hex).opacity(0.18)
        case .done: Color(hex: BotState.finished.hex).opacity(0.15)
        }
    }

    /// Under a card Luna can't read: its kind, and that it isn't held here.
    nonisolated static func subtitle(token: String, detail: String?, source: MentionSource) -> String {
        detail.map { "@\(token) · " + $0 } ?? "\(source.label) · not available here"
    }
}

/// The study's status pill: a state's text on its own wash.
struct MentionPill: View {
    let text: String
    let tone: MentionCardModel.Tone

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold)).lineLimit(1)
            .foregroundStyle(tone == .plain ? Color.secondary : MentionCard.ink(tone))
            .padding(.horizontal, 8).frame(height: 20)
            .background(MentionCard.wash(tone), in: Capsule())
    }
}

/// The study's meter: a 6 pt bar, its fill over a 7 % track; `tick` marks a share (the budget's 80 %).
struct MeterBar: View {
    let fraction: Double
    let tint: Color
    var tick: Double? = nil

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.07))
                Capsule().fill(tint).frame(width: g.size.width * min(1, max(0, fraction)))
                if let tick {
                    Rectangle().fill(Color.primary.opacity(0.25)).frame(width: 1, height: 12).offset(x: g.size.width * tick)
                }
            }
        }
        .frame(height: 6)
    }
}

/// A symbol and its words, close together.
private struct TightLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) { configuration.icon; configuration.title }
    }
}

/// A message of the user's, its mentions' tokens tinted in the words.
struct PromptBubble: View {
    let text: String
    var mentions: [SessionMention] = []
    /// Find in the thread: its matches lit, the `findCurrent`th solid.
    var find: String? = nil
    var findCurrent: Int? = nil
    /// A long prompt folds to its first lines (Labs: Session tools, `LongPrompt`).
    var folds = false
    @State private var expanded = false

    var body: some View {
        let type = AgentTypography.current
        let folded = folds && !expanded && LongPrompt.folds(text)
        VStack(alignment: .leading, spacing: 4) {
            Text(FindHighlight.apply(Self.styled(folded ? LongPrompt.folded(text) : text, mentions: mentions, accent: SettingsTheme.accent),
                                     query: find, current: findCurrent).text)
                .font(.system(size: type.body)).lineSpacing(type.lineSpacing).textSelection(.enabled)
            if folded {
                Button(LongPrompt.showAll(text)) { expanded = true }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5)).foregroundStyle(SettingsTheme.accent)
            }
        }
        .padding(.vertical, 10).padding(.horizontal, 13)
        .background(SettingsTheme.accentWash,
                    in: UnevenRoundedRectangle(topLeadingRadius: 14, bottomLeadingRadius: 14,
                                               bottomTrailingRadius: 4, topTrailingRadius: 14, style: .continuous))
        .frame(maxWidth: 460, alignment: .trailing)
        // Find stepped into it: the whole prompt shows.
        .onChange(of: findCurrent != nil, initial: true) { _, on in if on, folds { expanded = true } }
    }

    nonisolated static func styled(_ text: String, mentions: [SessionMention], accent: Color) -> AttributedString {
        guard !mentions.isEmpty else { return AttributedString(text) }
        var out = AttributedString()
        for part in SessionMentions.segments(text, mentions: mentions) {
            switch part {
            case .text(let s): out += AttributedString(s)
            case .mention(let m):
                var run = AttributedString("@" + m.token)
                run.foregroundColor = accent
                run.inlinePresentationIntent = .stronglyEmphasized
                out += run
            }
        }
        return out
    }
}
