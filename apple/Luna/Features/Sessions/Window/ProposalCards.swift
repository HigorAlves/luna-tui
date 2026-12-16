import LunaMachine
import LunaDesign
import SwiftUI
import BuddyEngine

/// What a session proposes, in its thread (Labs: Session tools with the Luna
/// machine's tickets), as GxCoordinator draws a plan: what would be made or
/// sent, whole, with where it goes; nothing is until your click. A
/// coordinator's chat shows its threads' too: the same cards, the same click.
/// No key accepts one.
struct ProposalCards: View {
    @Environment(BoardNavigator.self) private var navigator
    let session: AgentSession
    var store: AgentSessionStore = .shared
    var desk: ProposalDesk = .shared

    var body: some View {
        ForEach(desk.cards(of: session.id)) { ProposalCard(card: $0, desk: desk) }
        if session.leads {
            ForEach(ThreadReports.threads(of: session.id, in: store.sessions)) { thread in
                ForEach(desk.cards(of: thread.id)) { card in
                    ProposalCard(card: card, relayedFrom: thread.title, desk: desk) { navigator.show(session: thread.id.uuidString) }
                }
            }
        }
    }
}

/// The same for a Claude Code session outside Luna (through the mod), in its terminal row's thread.
struct OutsideProposalCards: View {
    let agentSession: String
    var tools: OutsideTools = .shared
    var desk: ProposalDesk = .shared

    var body: some View {
        // Read first: the desk is what changes as a card comes.
        let all = desk.book
        if !all.cards.isEmpty, let session = tools.session(of: agentSession) {
            ForEach(desk.cards(of: session)) { ProposalCard(card: $0, desk: desk) }
        }
    }
}

struct ProposalCard: View {
    let card: ProposalBook.Card
    var relayedFrom: String? = nil
    var desk: ProposalDesk = .shared
    var openThread: () -> Void = {}
    /// Rows the user unticked.
    @State private var left: Set<String> = []
    /// The revision whose moment to be read has passed (`ProposalDesk.isReady`).
    @State private var read = 0

    nonisolated static func relayHead(_ thread: String) -> String { "From \(thread) · proposes" }
    /// A row's facts: "Luna · 45 min · due 2026-12-24 · agents".
    nonisolated static func meta(_ t: ProposalContent.Ticket, rows: [ProposalContent.Ticket]) -> String {
        let depends = t.dependsOn.compactMap { key in rows.firstIndex { $0.key == key }.map { "after \($0 + 1)" } }
        let parts: [String?] = [t.projectName ?? "No project", t.estimateMinutes.map { "\($0) min" }, t.due.map { "due \($0)" }, t.labelNames.isEmpty ? nil : t.labelNames.joined(separator: ", "),
                                depends.isEmpty ? nil : depends.joined(separator: ", ")]
        return parts.compactMap { $0 }.joined(separator: " · ")
    }

    private var ticked: Set<String> { Set(card.pending).subtracting(left) }
    private var blocked: String? { ticked.isEmpty ? (card.isOpen ? "Nothing is ticked" : nil) : ProposalBook.missing(card, sending: ticked) }
    private var retries: Bool { card.phase == .partly }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let relayedFrom {
                HStack(spacing: 6) {
                    Text(Self.relayHead(relayedFrom)).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                    Spacer()
                    Button("Open thread", action: openThread).buttonStyle(InspectorButtonStyle(tone: .plain))
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Label(card.content.heading, systemImage: symbol).font(.system(size: 13, weight: .semibold))
                if card.revision > 0 { tag("Revised") }
                if card.unverified { tag("Unverified").help("From a session outside Luna: who asks is its own process's word") }
                Spacer(minLength: 8)
                if !card.isOpen, card.phase != .sending {
                    Button { desk.dismiss(card.id) } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)) }
                        .buttonStyle(InspectorButtonStyle(tone: .plain)).help("Put it away").accessibilityLabel("Put it away")
                }
            }
            Text(card.content.destination).font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let answers = card.content.answers {
                VStack(alignment: .leading, spacing: 3) {
                    tag("From \(answers.from)")
                    Text(answers.text).font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
            }
            if let warning = card.warning, card.isOpen { failure(warning) }
            if case .tickets(let rows) = card.content.act {
                ForEach(Array(rows.enumerated()), id: \.element.key) { i, row in ticket(row, i, rows) }
            } else {
                if case .handOff(let handOff) = card.content.act { whole(handOff) }
                if let text = card.content.outgoing { block(text) }
                state(card.row(ProposalContent.only))
            }
            if card.isOpen || card.phase == .sending { foot }
            if let why = desk.refusals[card.id] { failure(why) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(WindowChrome.raised, in: .rect(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(card.isOpen ? Color(hex: BotState.approval.hex).opacity(0.5) : Color.primary.opacity(0.08)))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(card.content.heading + (card.revision > 0 ? ", revised" : ""))
        .task(id: card.revision) {
            guard card.revision > 0 else { return }
            left = []
            desk.shown(card.id, revision: card.revision)
            try? await Task.sleep(for: .seconds(ProposalDesk.readFor + 0.05))
            if !Task.isCancelled { read = card.revision }
        }
    }

    private var symbol: String {
        switch card.content.act {
        case .tickets: "rectangle.stack.badge.plus"
        case .handOff: "arrow.right.square"
        case .startWork: "hammer"
        case .jiraComment, .jiraIssue: "ticket"
        case .slackReply: "number"
        case .reportPull, .githubComment, .githubReply, .githubPull: "arrow.triangle.pull"
        }
    }

    private func tag(_ words: String) -> some View {
        Text(words).font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary)
            .padding(.horizontal, 6).padding(.vertical, 2).background(Color.primary.opacity(0.05), in: .rect(cornerRadius: 4, style: .continuous))
    }

    /// The text that goes out, all of it, as it will.
    private func block(_ text: String) -> some View {
        Text(text).font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12).padding(.vertical, 10)
            .background(SettingsTheme.tile, in: .rect(cornerRadius: 9, style: .continuous))
    }

    /// The ticket as the pipeline gets it: all of it, with what the session wrote marked, beside what was there.
    private func whole(_ handOff: ProposalContent.HandOff) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            field("title", handOff) { Text(handOff.text.title).font(.system(size: 12.5, weight: .medium)) }
            field("description", handOff) { Text(handOff.text.description.isEmpty ? "No description" : handOff.text.description).font(.system(size: 12)) }
            field("criteria", handOff) {
                if handOff.text.criteria.isEmpty { Text("No criteria").font(.system(size: 12)).foregroundStyle(.secondary) }
                ForEach(Array(handOff.text.criteria.enumerated()), id: \.offset) { _, words in
                    Label(words, systemImage: "circle").font(.system(size: 11.5)).labelStyle(CriterionStyle())
                }
            }
        }
        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(SettingsTheme.tile, in: .rect(cornerRadius: 9, style: .continuous))
    }

    @ViewBuilder
    private func field(_ name: String, _ handOff: ProposalContent.HandOff, @ViewBuilder _ value: () -> some View) -> some View {
        value()
        if let change = handOff.changed.first(where: { $0.field == name }) {
            VStack(alignment: .leading, spacing: 2) {
                Label(change.before == nil ? "A session changed its \(name)" : "This session changed its \(name). Before:", systemImage: "pencil").font(.system(size: 11, weight: .semibold)).foregroundStyle(InspectorInk.approval)
                if let before = change.before { Text(before.isEmpty ? "Nothing" : before).font(.system(size: 11.5)).foregroundStyle(.secondary) }
            }
        }
    }

    private func ticket(_ row: ProposalContent.Ticket, _ i: Int, _ rows: [ProposalContent.Ticket]) -> some View {
        let state = card.row(row.key), can = card.pending.contains(row.key) && card.isOpen, on = can ? !left.contains(row.key) : state != .left
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Button {
                if left.contains(row.key) { left.remove(row.key) } else { left.insert(row.key) }
            } label: { FilterCheckbox(on: on) }
                .buttonStyle(.plain).disabled(!can).opacity(can ? 1 : 0.4)
                .accessibilityLabel("Ticket \(i + 1): \(row.title)").accessibilityValue(on ? "ticked" : "not ticked")
                .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
            Text("\(i + 1)").font(.system(size: 11, weight: .semibold)).monospacedDigit().foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if let priority = row.priority.flatMap(BoardPriority.init(rawValue:)), priority != .none { PriorityGlyph(priority: priority) }
                    Text(row.title).font(.system(size: 12.5, weight: .medium)).fixedSize(horizontal: false, vertical: true)
                }
                if row.start {
                    Label("Starts the Harness's pipeline as it is made", systemImage: "play.fill").font(.system(size: 11, weight: .semibold)).foregroundStyle(InspectorInk.approval)
                }
                Text(Self.meta(row, rows: rows)).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let text = row.description {
                    Text(text).font(.system(size: 11.5)).foregroundStyle(Color.primary.opacity(0.76)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled).padding(.top, 2)
                }
                ForEach(Array(row.criteria.enumerated()), id: \.offset) { _, words in
                    Label(words, systemImage: "circle").font(.system(size: 11.5)).foregroundStyle(Color.primary.opacity(0.76)).labelStyle(CriterionStyle())
                }
                self.state(state)
            }
        }
        .opacity(on ? 1 : 0.55)
    }

    private struct CriterionStyle: LabelStyle {
        func makeBody(configuration: Configuration) -> some View {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                configuration.icon.font(.system(size: 8)).foregroundStyle(.tertiary)
                configuration.title.fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private func state(_ row: ProposalBook.RowState) -> some View {
        switch row {
        case .open: EmptyView()
        case .sending: Label("Sending…", systemImage: "ellipsis").font(.system(size: 11)).foregroundStyle(.secondary)
        case .done(let what): Label(what, systemImage: "checkmark").font(.system(size: 11.5, weight: .medium)).foregroundStyle(InspectorInk.added)
        case .failed(let why, _): failure(why)
        case .left: Text("Left out").font(.system(size: 11)).foregroundStyle(.tertiary)
        }
    }

    private func failure(_ why: String) -> some View {
        Label(why, systemImage: "exclamationmark.triangle").font(.system(size: 11)).foregroundStyle(InspectorInk.removed).fixedSize(horizontal: false, vertical: true)
    }

    private var foot: some View {
        HStack(spacing: 6) {
            if !card.pending.isEmpty || card.phase == .sending {
                Button(retries ? "Retry" : card.content.button(Array(ticked))) {
                    let shown = card.content, rows = ticked
                    Task { await desk.accept(card.id, shown: shown, rows: rows) }
                }
                .buttonStyle(InspectorButtonStyle(tone: .primary))
                .disabled(card.phase == .sending || blocked != nil || read != card.revision)
            }
            Button(retries ? "Leave it there" : "Not now") { desk.refuse(card.id) }
                .buttonStyle(InspectorButtonStyle(tone: .grey)).disabled(card.phase == .sending)
            Text(card.phase == .sending ? "Sending…" : blocked ?? (retries ? "Only what failed is sent again" : card.content.promise(Array(ticked))))
                .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, 2)
    }
}
