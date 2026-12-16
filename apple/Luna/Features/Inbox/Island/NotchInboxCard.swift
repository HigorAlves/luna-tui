import SwiftUI
import LunaDesign
import BuddyEngine

/// How the Inbox's card shows a command: one line when it fits, else cut at
/// the end and marked, with the whole of it a click away. Never cut in the
/// middle, where an injected part would sit unseen between two harmless ends.
enum ApprovalCommand {
    /// Characters of monospace that fit the card's line.
    static let lineLength = 64

    static func fitsOnOneLine(_ command: String) -> Bool {
        !command.contains(where: \.isNewline) && command.count <= lineLength
    }

    /// The command up to its first line break of any kind.
    static func firstLine(_ command: String) -> String {
        command.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).first.map(String.init) ?? command
    }
}

/// One thing that needs you, as the Inbox draws it (docs/design/island/
/// island-redesign.html, "Inbox"): its kind and who asks, its place in the
/// queue, the title, what the kind shows (the command and the agent's
/// reason, a question's options in two columns, a plan's numbers and
/// criteria, a pull request's checks), then its buttons, the primary first.
///
/// The card is the same wherever it sits: the Inbox's queue (`.queue`, with
/// "← 1 of 4 →") or docked in a waiting session (`.docked`, "also in Inbox,
/// 1 of 4"). Its buttons and keys go through the one `InboxDeck`, so
/// answering in either place clears both.
struct NotchInboxCard: View {
    /// Where the card sits.
    enum Place: Equatable {
        /// The Inbox: the pager, its arrows stepping the queue.
        case queue(index: Int, count: Int)
        /// Docked in a session: a note in place of the pager.
        case docked(note: String)
    }

    let entry: InboxQueue.Entry
    var deck: InboxDeck = .shared
    var place: Place = .queue(index: 0, count: 1)
    /// A P0 message riding under the card, as a strip.
    var rider: InboxQueue.Entry? = nil
    var now = Date()

    private var drafts: IslandDrafts { .shared }
    @FocusState private var fieldFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            head
            titleRow
            content
            if let rider, rider.id != entry.id { NotchInboxStrip(entry: rider, now: now) }
            if let r = deck.refusal, r.id == entry.id {
                Text(r.text).font(.system(size: 11)).foregroundStyle(NotchInk.text(NotchInk.alarm)).lineLimit(1)
                    .transition(.opacity)
            }
            Spacer(minLength: 0)
            actions
        }
        .animation(Motion.fade(reduceMotion), value: deck.refusal?.text)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - The head

    private var head: some View {
        HStack(spacing: 8) {
            Text(InboxQueue.label(entry))
                .font(.system(size: 10.5, weight: .bold)).tracking(0.4)
                .foregroundStyle(Self.kindInk(entry.kind))
            Text(Self.meta(entry, place: place, now: now))
                .font(.system(size: 11)).foregroundStyle(Color.white.opacity(0.6))
            Spacer(minLength: 8)
            if case .queue(let index, let count) = place {
                NotchQueuePager(index: index, count: count) { delta in deck.step(delta) }
            }
        }
        .lineLimit(1)
    }

    /// The kind's word in its colour, lightened for text; white kinds white.
    static func kindInk(_ kind: InboxQueue.Kind) -> Color {
        kind.hex == "#FFFFFF" ? NotchInk.primary : NotchInk.text(kind.hex)
    }

    /// The meta line; docked, the age and the note: "40 s ago · also in Inbox, 1 of 4".
    nonisolated static func meta(_ e: InboxQueue.Entry, place: Place, now: Date) -> String {
        if case .docked(let note) = place { return "\(InboxQueue.age(e.since, now: now)) ago · \(note)" }
        return InboxQueue.meta(e, now: now)
    }

    private var titleRow: some View {
        HStack(spacing: 8) {
            if entry.kind == .plan, let p = entry.ticket?.priority { NotchPriority(priority: p) }
            Text(InboxQueue.title(entry))
                .font(.system(size: 15, weight: .semibold)).foregroundStyle(NotchInk.primary)
                .lineLimit(entry.kind == .question ? 2 : 1)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - What the kind shows

    @ViewBuilder private var content: some View {
        if let item = entry.machine {
            ForEach(InboxQueue.machineNotes(item).prefix(2), id: \.self) { note in
                Text(note).font(.system(size: 12)).foregroundStyle(Color.white.opacity(0.7)).lineLimit(1)
            }
            if entry.pr != nil { pull }
        } else {
        switch entry.kind {
        case .approval: approval
        case .question: question
        case .plan: plan
        case .review, .checks: pull
        case .ship, .waiting, .failed, .stale:
            if let line = entry.item?.text {
                Text(line).font(.system(size: 12)).foregroundStyle(Color.white.opacity(0.7)).lineLimit(1)
            }
        case .message:
            EmptyView()
        case .quiet:
            if let last = entry.quiet?.last {
                Text(last).font(.system(size: 12)).foregroundStyle(Color.white.opacity(0.7)).lineLimit(1)
            }
        case .proposal:
            if let place = entry.proposal?.destination {
                Text(place).font(.system(size: 12)).foregroundStyle(Color.white.opacity(0.7)).lineLimit(2)
            }
        case .step:
            if let why = entry.step?.why, !why.isEmpty {
                Text(why).font(.system(size: 12)).foregroundStyle(Color.white.opacity(0.7)).lineLimit(2)
            }
        case .pull, .machine:
            EmptyView()
        }
        }
    }

    private var approval: some View {
        let a = entry.approval
        let command = (a?.command).flatMap { $0.isEmpty ? nil : $0 } ?? a?.tool ?? "…"
        let unfolded = a != nil && drafts.unfoldedApproval == a?.id
        let fits = ApprovalCommand.fitsOnOneLine(command)
        return VStack(alignment: .leading, spacing: 5) {
            if unfolded {
                // The whole command, to read before allowing it.
                ScrollView(.vertical) {
                    Text(command).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(Color(hex: "#E8E6F0"))
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 10).padding(.vertical, 5)
                .frame(height: 46)
                .background(Color.white.opacity(0.07), in: .rect(cornerRadius: 9, style: .continuous))
            } else {
                Button {
                    if !fits { withAnimation(Motion.fade(reduceMotion)) { drafts.unfoldedApproval = a?.id } }
                } label: {
                    HStack(spacing: 6) {
                        Text(ApprovalCommand.firstLine(command))
                            .font(.system(size: 11.5, design: .monospaced)).foregroundStyle(Color(hex: "#E8E6F0"))
                            .lineLimit(1).truncationMode(.tail)
                        Spacer(minLength: 4)
                        if !fits {
                            Text("More · read all").font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(NotchInk.text(NotchInk.needsYou)).fixedSize()
                        }
                    }
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .background(Color.white.opacity(0.07), in: .rect(cornerRadius: 9, style: .continuous))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help(command)
            }
            if unfolded {
                // Folds as it unfolded.
                Button("Show less") { withAnimation(Motion.fade(reduceMotion)) { drafts.unfoldedApproval = nil } }
                    .buttonStyle(.plain).font(.system(size: 10.5)).foregroundStyle(NotchInk.tertiary)
            }
            if let reason = a?.reason, !unfolded {
                Text("“\(reason)”").font(.system(size: 12)).foregroundStyle(Color.white.opacity(0.7)).lineLimit(1)
            }
        }
    }

    @ViewBuilder private var question: some View {
        if let q = entry.question {
            if q.answerable {
                let options = InboxQueue.options(q)
                let picks = drafts.picks(for: q.stepId)
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 5), GridItem(.flexible(), spacing: 5)], alignment: .leading, spacing: 5) {
                    ForEach(Array(options.enumerated()), id: \.offset) { i, option in
                        optionCell(n: i + 1, option, on: picks.contains(option), multi: q.multiSelect)
                    }
                    if q.allowsFreeText { otherCell(n: options.count + 1, q) }
                }
            } else {
                VStack(alignment: .leading, spacing: 3) {
                    if !q.options.isEmpty {
                        Text(q.options.joined(separator: " · ")).font(.system(size: 12)).foregroundStyle(NotchInk.text(BotState.question.hex)).lineLimit(1)
                    }
                    Text("Answer in the terminal: Luna isn't holding this one.")
                        .font(.system(size: 11)).foregroundStyle(NotchInk.tertiary)
                }
            }
        }
    }

    private func optionCell(n: Int, _ option: String, on: Bool, multi: Bool) -> some View {
        let cyan = Color(hex: BotState.question.hex)
        return Button { deck.pick(n, on: entry) } label: {
            HStack(spacing: 8) {
                NotchKeycap(String(n))
                ZStack {
                    RoundedRectangle(cornerRadius: multi ? 3 : 6.5, style: .continuous)
                        .fill(on ? cyan : Color.clear)
                    RoundedRectangle(cornerRadius: multi ? 3 : 6.5, style: .continuous)
                        .strokeBorder(on ? cyan : Color.white.opacity(0.4), lineWidth: 1.5)
                    if on { Image(systemName: "checkmark").font(.system(size: 7.5, weight: .heavy)).foregroundStyle(.black) }
                }
                .frame(width: 13, height: 13)
                Text(option).font(.system(size: 12)).foregroundStyle(NotchInk.primary).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9).frame(height: 26)
            .background(Color.white.opacity(0.07), in: .rect(cornerRadius: 9, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(on ? cyan : .clear, lineWidth: 1.5))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .animation(Motion.press(reduceMotion), value: on)
    }

    private func otherCell(n: Int, _ q: PendingQuestion) -> some View {
        let typed = Binding { drafts.answer(to: q.stepId) } set: { drafts.setAnswer($0, to: q.stepId) }
        return HStack(spacing: 8) {
            NotchKeycap(String(n))
            if deck.typing || !typed.wrappedValue.isEmpty {
                TextField("Type an answer…", text: typed)
                    .textFieldStyle(.plain).font(.system(size: 12)).foregroundStyle(NotchInk.primary)
                    .focused($fieldFocused)
                    .onSubmit { deck.perform(.answer, on: entry) }
            } else {
                Text(InboxQueue.otherLabel).font(.system(size: 12)).foregroundStyle(Color.white.opacity(0.55))
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 9).frame(height: 26)
        .background(Color.white.opacity(0.07), in: .rect(cornerRadius: 9, style: .continuous))
        .contentShape(.rect)
        .onTapGesture { deck.typing = true }
        .onChange(of: deck.typing) { _, on in fieldFocused = on }
        .onChange(of: fieldFocused) { _, on in if deck.typing != on { deck.typing = on } }
    }

    @ViewBuilder private var plan: some View {
        if let t = entry.ticket {
            HStack(spacing: 14) {
                ForEach(Array(InboxQueue.planNumbers(t).enumerated()), id: \.offset) { _, n in
                    Text("\(Text(n.value).foregroundStyle(NotchInk.primary).fontWeight(.semibold)) \(n.label)")
                }
            }
            .font(.system(size: 12)).foregroundStyle(Color.white.opacity(0.75))
            if let line = InboxQueue.criteriaLine(t) {
                Text(line).font(.system(size: 11.5)).foregroundStyle(Color.white.opacity(0.6)).lineLimit(1)
            }
        }
    }

    @ViewBuilder private var pull: some View {
        if let pr = entry.pr {
            let facts = InboxQueue.pullFacts(pr)
            HStack(spacing: 12) {
                HStack(spacing: 4) {
                    ChecksGlyph(checks: pr.checks)
                    Text(facts.first ?? "").foregroundStyle(Self.checksInk(pr.checks))
                }
                ForEach(Array(facts.dropFirst().enumerated()), id: \.offset) { _, f in Text(f) }
            }
            .font(.system(size: 12)).foregroundStyle(Color.white.opacity(0.75)).lineLimit(1)
        }
    }

    static func checksInk(_ checks: GitHubPullRequest.Checks) -> Color {
        switch checks {
        case .passing: NotchInk.text(NotchInk.done)
        case .failing: NotchInk.text(NotchInk.alarm)
        case .running: NotchInk.text(NotchInk.needsYou)
        case .none: NotchInk.secondary
        }
    }

    // MARK: - The buttons

    private var actions: some View {
        let picks = deck.picks(entry).count
        let buttons = InboxQueue.buttons(entry, picks: picks)
        return HStack(spacing: 8) {
            ForEach(buttons.filter { $0.style != .link }, id: \.action) { b in
                NotchButton(b.title, kind: b.style == .primary ? .primary : .secondary, key: b.key.flatMap(Self.shownKey),
                            opensWindow: b.opensWindow) { deck.perform(b.action, on: entry) }
            }
            if entry.kind == .question, entry.question?.multiSelect == true {
                Text("Pick as many as apply").font(.system(size: 11)).foregroundStyle(Color.white.opacity(0.5))
            }
            Spacer(minLength: 8)
            ForEach(buttons.filter { $0.style == .link }, id: \.action) { b in
                NotchInboxLink(title: Self.linkTitle(b)) { deck.perform(b.action, on: entry) }
            }
            if let rider, rider.id != entry.id, let m = rider.message {
                NotchInboxLink(title: "Reply to \(m.author) ↗") { deck.perform(.replyMessage, on: rider) }
            }
        }
        .lineLimit(1)
    }

    /// The keys a capsule names: ↩, ⌫ and ⇥; S is the legend's.
    nonisolated static func shownKey(_ key: String) -> String? { ["↩", "⌫", "⇥"].contains(key) ? key : nil }

    /// "Open session ↗", "Skip ⇥".
    nonisolated static func linkTitle(_ b: InboxQueue.Button) -> String {
        [b.title, b.opensWindow ? "↗" : nil, b.key].compactMap { $0 }.joined(separator: " ")
    }
}

/// Quiet text at the end of the card's row, a click: "Open session ↗".
struct NotchInboxLink: View {
    let title: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 11)).foregroundStyle(Color.white.opacity(hovered ? 0.85 : 0.5)).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

/// A P0 message riding under the item: "P0 Mika · #incidents  beta.14
/// crashes on wake  12 m".
struct NotchInboxStrip: View {
    let entry: InboxQueue.Entry
    var now = Date()

    var body: some View {
        let m = entry.message
        HStack(spacing: 8) {
            NotchPriorityBadge(priority: .p0)
            Text([m?.author, m?.place].compactMap { $0 }.joined(separator: " · ")).font(.system(size: 11.5, weight: .bold))
                .foregroundStyle(NotchInk.primary)
            Text(m?.text ?? "").font(.system(size: 11.5)).foregroundStyle(Color.white.opacity(0.7))
                .frame(maxWidth: .infinity, alignment: .leading)
            NotchClockPill(InboxQueue.age(entry.since, now: now), tone: NotchClockPill.Tone.over)
        }
        .lineLimit(1)
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(Color(hex: NotchInk.alarm).opacity(0.14), in: .rect(cornerRadius: 10, style: .continuous))
    }
}
