import AppKit
import LunaDesign
import LunaMachine
import SwiftUI
import BuddyEngine

/// What the ticket asks, and the buttons that answer it: the machine's own
/// actions, the one it waits for first. One that can't run is there, dimmed, and says why.
struct TicketBar: View {
    let workspace: TicketWorkspace
    let offline: String?
    let desk: KeyDesk

    var body: some View {
        let status = workspace.status
        VStack(alignment: .leading, spacing: 8) {
            if let offline {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle").font(.system(size: 12)).foregroundStyle(InspectorInk.approval)
                    Text(offline).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                }
            }
            // Too narrow for the words beside their buttons, the buttons go under, then one under another.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    said(status)
                    Spacer(minLength: 8)
                    buttons
                }
                VStack(alignment: .leading, spacing: 10) {
                    said(status)
                    HStack(spacing: 8) { buttons }
                }
                VStack(alignment: .leading, spacing: 6) {
                    said(status).padding(.bottom, 4)
                    buttons
                }
            }
            if let hold = workspace.ticket?.hold { Text(MachineBoardMap.facts(workspace.ticket!).hold ?? hold.kind).font(.system(size: 12)).foregroundStyle(InspectorInk.removed) }
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background, in: .rect(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(status.waits ? Color(hex: BotState.approval.hex) : Color.primary.opacity(0.08), lineWidth: status.waits ? 1.5 : 1))
    }

    private func said(_ status: (text: String, waits: Bool)) -> some View {
        HStack(spacing: 8) {
            if status.waits { Image(systemName: "hourglass").font(.system(size: 12)).foregroundStyle(InspectorInk.approval).accessibilityHidden(true) }
            Text(status.text).font(.system(size: 13, weight: .semibold)).lineLimit(3)
        }
    }

    /// The gate's keys as buttons, heaviest last: the registry's own rows, so a button and its key are one.
    private var buttons: some View {
        let rows = Self.shown(desk.shown.rows, part: TicketPage.gatePart)
        return ForEach(rows) { row in
            Button { desk.fire(row) } label: {
                HStack(spacing: 6) { Text(ReviewWords.gateTitle(row.title, ships: TicketGateKeys.action(of: row.id, part: row.id.part) == .ship, ticket: workspace.ticket)); InspectorKeycap(keys: row.keycap, onAccent: row.id == rows.last?.id) }.fixedSize()
            }
            .buttonStyle(InspectorButtonStyle(tone: row.id == rows.last?.id ? .primary : .grey, height: 28))
            .disabled(!row.isOn)
            .help(row.reason.map { "Off: \($0)" } ?? row.label)
        }
    }

    /// At most three: the gate's own, the primary last.
    nonisolated static func shown(_ rows: [KeyRow], part: Int) -> [KeyRow] {
        let gate = rows.filter { $0.group == .gate && $0.id.part == part && TicketGateKeys.action(of: $0.id, part: $0.id.part) != nil && $0.isOn }
        let wanted = gate.sorted { $0.weight < $1.weight }.suffix(3)
        return Array(wanted)
    }
}

/// The session that holds the ticket: opened, its hold ended, or the ticket handed to the machine.
struct TicketSessionButtons: View {
    let desk: KeyDesk
    /// Opens it, when it is this Mac's.
    var live: (() -> Void)?

    nonisolated static func rows(_ rows: [KeyRow]) -> [KeyRow] {
        rows.filter { $0.id.part == TicketPage.gatePart && [.handOff, .endSession].contains(TicketGateKeys.action(of: $0.id, part: $0.id.part)) }
            .sorted { $0.risk == .destructive && $1.risk != .destructive }
    }

    var body: some View {
        let rows = Self.rows(desk.shown.rows)
        if !rows.isEmpty {
            HStack(spacing: 8) {
                if let live { Button("Open the session") { live() }.buttonStyle(InspectorButtonStyle(tone: .grey, height: 28)) }
                ForEach(rows) { row in
                    Button { desk.fire(row) } label: { HStack(spacing: 6) { Text(row.title); InspectorKeycap(keys: row.keycap) }.fixedSize() }
                        .buttonStyle(InspectorButtonStyle(tone: .grey, height: 28, ink: row.risk == .destructive ? InspectorInk.removed : nil))
                        .disabled(!row.isOn).help(row.reason.map { "Off: \($0)" } ?? row.label)
                }
            }
            .padding(.top, 14)
        }
    }
}

/// A ticket you made that the machine didn't answer for: why, made again, or let go of.
struct TicketUnmade: View {
    let task: BoardTask
    let store: BoardStore
    let offline: String?
    let desk: KeyDesk
    let onBack: () -> Void

    struct Target: KeyTarget {
        let id: UUID
        let name: String
        static let many = "tickets"
    }

    /// What you wrote goes: y alone.
    static func prompt(_ task: BoardTask, store: BoardStore, then: @escaping @MainActor () -> Void) -> KeyPrompt {
        .destroy(Target(id: task.id, name: "“\(task.title)”"), question: "Let go of “\(task.title)”?", facts: [.init(label: "Goes", value: "What you wrote: the Harness doesn't have it")], verb: "Let go", as: nil,
                 stillValid: { [weak store] t in store?.task(t.id)?.machine?.unmade != nil }) { [weak store] t in
            store?.letGo(t.id)
            then()
        }
    }

    var body: some View {
        if let why = task.machine?.unmade {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 12)).foregroundStyle(InspectorInk.removed).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("The Harness didn't make it. It is kept here as you wrote it.").font(.system(size: 12.5, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                    Text(why).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Button("Let go…") { desk.ask(Self.prompt(task, store: store, then: onBack)) }.buttonStyle(InspectorButtonStyle(tone: .grey, height: 24, ink: InspectorInk.removed))
                Button("Try again") { store.tryAgain(task.id) }.buttonStyle(InspectorButtonStyle(tone: .primary, height: 24)).disabled(offline != nil)
                    .help(offline ?? "The same request: it is made once")
            }
            .padding(.horizontal, 14).padding(.vertical, 11).frame(maxWidth: .infinity, alignment: .leading)
            .background(InspectorInk.removed.opacity(0.1), in: .rect(cornerRadius: 10, style: .continuous))
        }
    }
}

/// Your text a conflict kept: what it says, sent again or let go.
struct TicketConflicts: View {
    let workspace: TicketWorkspace
    let task: BoardTask

    var body: some View {
        if let conflicts = task.machine?.conflicts, !conflicts.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(Dictionary(grouping: conflicts, by: \.id).sorted { $0.key < $1.key }), id: \.key) { id, fields in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Image(systemName: "arrow.triangle.branch").font(.system(size: 11.5)).foregroundStyle(InspectorInk.approval)
                            Text("It wasn't saved. Your text is kept here.").font(.system(size: 12.5, weight: .semibold))
                            Spacer()
                            Button("Discard mine") { workspace.source.dismiss(conflict: id, on: MachineBoardMap.wire(task.id)) }.buttonStyle(InspectorButtonStyle(tone: .grey, height: 24))
                            Button("Send mine again") { Task { try? await workspace.source.resend(conflict: id, on: MachineBoardMap.wire(task.id)) } }
                                .buttonStyle(InspectorButtonStyle(tone: .primary, height: 24)).disabled(workspace.source.refusal != nil)
                        }
                        ForEach(fields) { f in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(f.field.sentence).font(.system(size: 11)).foregroundStyle(.secondary)
                                Text(f.text).font(.system(size: 12.5)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 11).frame(maxWidth: .infinity, alignment: .leading)
            .background(InspectorInk.approval.opacity(0.1), in: .rect(cornerRadius: 10, style: .continuous))
        }
    }
}

/// What the ticket points to: tab walks them, ↩ opens, space folds.
struct TicketReferences: View {
    let workspace: TicketWorkspace
    let onOpen: (TicketReference) -> Void

    var body: some View {
        let all = workspace.references
        if !all.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                Button { workspace.foldsReferences.toggle() } label: {
                    HStack(spacing: 6) {
                        Text("References").font(.system(size: 12, weight: .semibold))
                        Text("\(all.count)").font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit()
                        Spacer(minLength: 4)
                        InspectorKeycap(keys: "⇥")
                        Image(systemName: workspace.foldsReferences ? "chevron.right" : "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(.tertiary).accessibilityHidden(true)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain).padding(.bottom, 4).accessibilityHint(workspace.foldsReferences ? "Shows them" : "Folds them")
                if !workspace.foldsReferences {
                    ForEach(all) { r in
                        Button { onOpen(r) } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(r.label).font(.system(size: 11.5)).foregroundStyle(.secondary).frame(width: 78, alignment: .leading).lineLimit(1)
                                Text(verbatim: r.title).font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 4)
                                if r.url != nil { Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(.tertiary).accessibilityHidden(true) }
                            }
                            .padding(.horizontal, 6).frame(height: 26)
                            .background(workspace.reference?.id == r.id ? SettingsTheme.accentWash : .clear, in: .rect(cornerRadius: 6, style: .continuous))
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain).disabled(r.url == nil && r.ticket == nil)
                        .help(r.url?.absoluteString ?? (r.ticket == nil ? "The Harness no longer lists it" : "Open the ticket"))
                    }
                }
            }
        }
    }
}

/// The parts of a split ticket (`TicketParts`): a click opens a part's ticket, its PR opens in the browser.
struct TicketPartsList: View {
    let parts: [TicketPart]
    let onOpen: (TicketReference) -> Void

    var body: some View {
        if !parts.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("Parts").font(.system(size: 12, weight: .semibold))
                    Text("\(parts.count)").font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit()
                }
                .padding(.bottom, 4)
                ForEach(parts) { part in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Button { onOpen(part.reference) } label: {
                            VStack(alignment: .leading, spacing: 1) {
                                HStack(spacing: 6) {
                                    Text("\(part.n)").font(.system(size: 11)).foregroundStyle(.tertiary).monospacedDigit()
                                    if let repo = part.repo { Text(verbatim: repo).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(.secondary) }
                                    Text(verbatim: part.title).font(.system(size: 12)).lineLimit(1).truncationMode(.tail)
                                }
                                Text([part.state, part.waitsLine].compactMap { $0 }.joined(separator: " · ")).font(.system(size: 11)).foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
                        }
                        .buttonStyle(.plain).disabled(!part.known).help(part.known ? "Open the ticket" : "This Mac doesn't hold this part")
                        if let pr = part.prReference {
                            Button { onOpen(pr) } label: { Text(part.prLine).font(.system(size: 11.5)).foregroundStyle(SettingsTheme.accent) }
                                .buttonStyle(.plain).help(pr.url?.absoluteString ?? "")
                        } else {
                            Text(part.prLine).font(.system(size: 11)).foregroundStyle(.tertiary)
                        }
                    }
                    .padding(.horizontal, 6).padding(.vertical, 4)
                }
            }
        }
    }
}

/// The keys at the foot, as Git's legend is drawn.
struct TicketFooter: View {
    let desk: KeyDesk
    var body: some View {
        KeyFooter(desk: desk)
    }
}

/// The ticket as last read, while the machine is away and Luna starts.
struct TicketOfflineBody: View {
    let task: BoardTask
    let why: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if task.machine?.unmade == nil, let reason = task.machine?.reason { TicketNote(reason) }
            if !task.brief.isEmpty { TicketText(task.brief) }
            if !task.acceptance.isEmpty { TicketBlock(title: "Acceptance criteria") { VStack(spacing: 0) { ForEach(task.acceptance) { c in TicketRow(title: c.text) { TicketMark(ok: nil) } } } } }
            if !task.comments.isEmpty { TicketBlock(title: "Comments") { VStack(alignment: .leading, spacing: 10) { ForEach(task.comments) { CommentRow(comment: $0) } } } }
        }
    }
}

/// The board's question, on the surface in front.
@MainActor
enum TicketAsking {
    struct Target: KeyTarget {
        let id: UUID
        let name: String
        static let many = "tickets"
    }

    static func prompt(_ ask: BoardAsk, _ store: BoardStore) -> KeyPrompt {
        KeyPrompt(Target(id: ask.id, name: ask.title), question: ask.title, facts: ask.wantsReason ? [] : [.init(label: "Then", value: ask.message)], verb: ask.verb,
                  accepts: ask.destructive ? .yOnly : .yOrReturn, tone: ask.destructive ? .red : .plain,
                  body: ask.wantsReason ? .text(.init(hint: ask.message, needed: "Say why")) : .none, stillValid: { _ in true }) { _, reply in
            store.clearAsking()
            if case .text(let words) = reply { ask.yes(words) } else { ask.yes(nil) }
        }
    }

    static func show(_ store: BoardStore, on desk: KeyDesk) {
        guard let ask = store.asking else { return }
        desk.ask(prompt(ask, store))
        // Put away without an answer, it is asked again only by another try.
        store.clearAsking()
    }
}

extension TicketKeyFacts {
    @MainActor
    static func of(_ task: BoardTask?, workspace: TicketWorkspace?, board: Board, runs: RunController, onBoard: Bool) -> TicketKeyFacts {
        of(task, ticket: workspace?.ticket, detail: workspace?.detail, board: board, runs: runs, onBoard: onBoard)
    }

    @MainActor
    static func of(_ task: BoardTask?, ticket: MachineTicket?, detail: TicketDetail?, board: Board, runs: RunController, onBoard: Bool, marked: Int = 0) -> TicketKeyFacts {
        guard let task, let machine = task.machine, machine.unmade == nil else { return TicketKeyFacts(offline: board.machine?.readOnly, onBoard: onBoard, marked: marked) }
        let plan = ticket.flatMap { $0.atPlanGate ? PlanPage($0, detail) : nil }
        return TicketKeyFacts(ticket: machine, offline: board.machine?.readOnly, onBoard: onBoard, asksDedup: ticket?.asksDedup == true, gaps: plan?.gaps.count ?? 0, hasRecord: ticket?.card.record != nil,
                              hasPR: detail?.ship?.pr != nil || task.pullRequest != nil, hasIssue: ticket.flatMap(issue) != nil, hasJira: task.jira != nil, hasRepo: ticket?.repo != nil,
                              hasRun: runs.liveSession(for: task) != nil || detail?.runs.isEmpty == false || onBoard, blockedHere: runs.blockedHere(task), marked: marked)
    }

    /// The issue it came from, or its Jira issue.
    static func issue(_ ticket: MachineTicket) -> URL? {
        let source = ticket.card.sourceDetail
        let text = source?["url"]?.string ?? source?["permalink"]?.string ?? ticket.card.jira?.url
        guard let text, let url = URL(string: text), ["https", "http"].contains(url.scheme) else { return nil }
        return url
    }
}

/// The `:` commands on a ticket, through the same verbs its keys take.
@MainActor
struct TicketCommands {
    let verbs: TicketVerbs
    let ticket: () -> MachineTicket?
    let detail: () -> TicketDetail?
    let store: BoardStore
    let onOpen: (UUID) -> Void
    let help: () -> Void
    var onBoard: ((PaletteCommand) -> PaletteProblem?)? = nil

    var commands: KeySource.Commands { .init(run: run, ask: ask) }

    private func found(_ text: String) -> MachineTicket? {
        let wanted = text.lowercased()
        return verbs.source.tickets.values.sorted { $0.id < $1.id }.first { verbs.name($0).lowercased() == wanted }
            ?? verbs.source.tickets.values.sorted { $0.id < $1.id }.first { wanted.count >= 4 && $0.id.hasPrefix(wanted) }
    }

    private func run(_ command: PaletteCommand) -> PaletteProblem? {
        switch command {
        case .open(let text):
            guard let found = found(text), let id = UUID(uuidString: found.id) else { return PaletteProblem("No ticket is \(text)") }
            onOpen(id)
            return nil
        case .start:
            guard let ticket = ticket() else { return PaletteProblem("No ticket is picked") }
            if let action = ticket.action("start"), !action.allowed { return PaletteProblem(action.reason ?? "It can't be started") }
            verbs.run(.start, ticket)
            return nil
        case .finding(let severity, let title):
            guard let ticket = ticket() else { return PaletteProblem("No ticket is picked") }
            verbs.addFinding(ticket, TicketNewFinding(title: title, severity: severity == .blocker ? .blocker : severity == .nit ? .nit : .shouldFix))
            return nil
        case .context(let field, let value):
            guard let ticket = ticket() else { return PaletteProblem("No ticket is picked") }
            guard field != .repo else { return PaletteProblem("Set the repository with R or :repo") }
            verbs.send { try await $0.giveContext(ticket: ticket.id, [field.rawValue: value]) }
            return nil
        default: return onBoard?(command) ?? (onBoard == nil ? PaletteProblem("Not here: open the board") : nil)
        }
    }

    private func ask(_ command: PaletteCommand) -> Result<KeyPrompt, PaletteProblem> {
        guard let ticket = ticket() else { return .failure(PaletteProblem("No ticket is picked")) }
        let prompt: KeyPrompt?
        switch command {
        case .duplicateOf(let text):
            guard let other = found(text), other.id != ticket.id else { return .failure(PaletteProblem("No other ticket is \(text)")) }
            prompt = verbs.duplicate(ticket, of: other)
        case .undoDuplicate: prompt = ticket.card.mergedInto == nil ? nil : verbs.undoDuplicate(ticket)
        case .dedup: prompt = verbs.dedup(ticket)
        case .jira(.some): prompt = verbs.prompt(.jira, ticket)
        case .whole: prompt = verbs.keepWhole(ticket)
        case .dismiss(let id, _): prompt = ResultPage(ticket, detail()).findings.first { $0.id == id }.map { verbs.dismiss(ticket, $0) }
        case .waive(let id, _): prompt = design(id).map { verbs.waive(ticket, $0, .notADifference) }
        case .accept(let id, _): prompt = design(id).map { verbs.waive(ticket, $0, .accepted) }
        default: prompt = nil
        }
        return prompt.map { .success($0) } ?? .failure(PaletteProblem("Not now on this ticket"))
    }

    private func design(_ id: String) -> DesignPage.Finding? {
        guard let page = detail().flatMap(DesignPage.init) else { return nil }
        return (page.frames.flatMap(\.findings) + page.other).first { $0.id == id }
    }
}
