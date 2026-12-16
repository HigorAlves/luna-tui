import SwiftUI
import LunaDesign
import AppKit
import BuddyEngine

/// One card, as the Luna UI Study draws it at 150 pt: priority, the ticket id
/// and the project's dot, the title, one line about now, chips only when they
/// say something, the harness's phase as a thin bar. What the ticket asks of you
/// is the footer band at the card's foot (the card study's Option A): a state icon,
/// the ask in words and a go-arrow that opens the ticket; a live permission request
/// is the same band with Allow and Deny. Start is a small play button on the id row.
/// While its agent works the border is the band. Nothing else on a card moves by itself.
struct BoardCardView: View {
    @Environment(IslandState.self) private var island
    @Environment(RunController.self) private var runs
    let task: BoardTask
    let context: Context
    let view: BoardViewOptions
    /// The card's newest session, when it still exists.
    let session: AgentSession?
    let runState: RunState?
    let focused: Bool
    var selected = false
    /// The project has a folder on this Mac and this is the direct build.
    var canStart = false
    /// Its stage, said on the card where cards are laid out by day.
    var statusColumn: BoardStage? = nil
    let onToggleDone: () -> Void
    let onStart: () -> Void
    var onApprove: () -> Void = {}
    /// Opens the ticket in the inspector: a ticket that was not made or not saved.
    var onEdit: () -> Void = {}
    let onOpenSession: () -> Void
    let onOpenPullRequest: () -> Void

    /// What a card reads from its board, and nothing more: SwiftUI compares a card's inputs on every update, so a
    /// card that held the board had every ticket compared again for each card on screen.
    struct Context: Equatable {
        struct Dot: Equatable { let name: String; let hue: Int }
        var displayId: String?
        /// The project's dot: the machine's, else this board's.
        var project: Dot?
        var readOnly = false
        var dueDates = false
        /// The hue of each of the card's labels the board knows, by the label as the card writes it.
        var labelHues: [String: Int] = [:]

        init(_ task: BoardTask, in board: Board) {
            displayId = board.displayId(of: task)
            project = task.machine?.project.map { Dot(name: $0.name, hue: $0.hue) } ?? board.project(task.projectId).map { Dot(name: $0.name, hue: $0.hue) }
            readOnly = board.machine?.readOnly != nil
            dueDates = board.settings.dueDates
            for name in task.labels { labelHues[name] = board.labels.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.hue }
        }
    }

    static let corner: CGFloat = 8
    /// The footer band's height: the one thing a card grows by.
    static let footerHeight: CGFloat = 28
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The run row's text: the harness's reason while it waits on you, else the session's state.
    nonisolated static func runLine(task: BoardTask, session: AgentSession?, state: RunState? = nil, now: Date = Date()) -> String {
        guard let run = task.runs.last else { return "" }
        let name = run.harnessId.flatMap { id in HarnessRecipe.builtIns.first { $0.id == id }?.name } ?? task.agent.displayName
        if BoardLogic.isWaitingOnYou(state), let why = run.waitingReason { return "\(name) · \(why)" }
        if session == nil, let state, !BoardLogic.isOpen(state) { return "\(name) · \(state.label.lowercased())" }
        let step = session?.messages.last(where: { $0.role == .tool })?.tool?.label
        let reply = session?.messages.last(where: { $0.role == .assistant })?.text
        var line = BoardLogic.runLine(kind: task.agent, status: session?.status, lastStep: step,
                                      approval: session?.pendingApproval?.detail, idleSince: session?.lastActivity, reply: reply, now: now)
        if let i = run.phaseIndex, let n = run.totalPhases { line += " · \(i)/\(n)" }
        else if let phase = run.phase { line += " · \(phase)" }
        return line
    }

    /// The hover actions a card offers: start when it can and nothing runs, the session when one does, the PR when there is one.
    nonisolated static func actions(task: BoardTask, session: AgentSession?, canStart: Bool = true) -> [String] {
        var out: [String] = []
        if canStart, session == nil || session?.status == .ended { out.append("start") }
        if session != nil { out.append("session") }
        if task.pullRequest != nil { out.append("pr") }
        return out
    }

    /// Whether hovering swaps the card's Start for its action buttons. Not in Intake: there Start is often the top row's
    /// only item, so hiding it shrank the card under the pointer and the hover flickered.
    nonisolated static func revealsOnHover(_ stage: BoardStage) -> Bool { stage != .intake }

    /// The time chip: "14:00 · 45m" for a timeboxed card, "45m" for an estimate.
    nonisolated static func timeChip(_ task: BoardTask) -> String? {
        let estimate = task.estimateMinutes.map { BoardLogic.duration(minutes: $0) }
        guard let start = task.startMinute else { return estimate }
        let clock = String(format: "%02d:%02d", start / 60, start % 60)
        return estimate.map { "\(clock) · \($0)" } ?? clock
    }

    enum Tone: Equatable { case plain, good, warn, bad }

    /// The card's one line about now: the run, else what it waits for.
    nonisolated static func nowLine(task: BoardTask, session: AgentSession?, state: RunState?, showsPR: Bool = true) -> String? {
        if let machine = task.machine {
            let line = machineLine(machine, isDone: task.isDone)
            // The pull request is what a card in Ship says about now, unless something asks you or stopped it.
            guard showsPR, let pr = task.pullRequest, !task.isDone, !machine.waitingOnYou, machine.hold == nil, !machine.isStopped, machine.unmade == nil else { return line }
            return "PR #\(pr.number)" + (pr.checks == .running ? " · CI running" : "")
        }
        let run = runLine(task: task, session: session, state: state)
        if !run.isEmpty { return run }
        let stage = BoardLogic.stage(of: task)
        if BoardLogic.readyForApproval(task) { return "Ready for your approval" }
        if showsPR, let pr = task.pullRequest, !task.isDone {
            return "PR #\(pr.number)" + (pr.checks == .running && stage == .verify ? " · CI running" : "")
        }
        return nil
    }

    /// The phase a card's bar shows: the machine's Build slice, else the harness's own report.
    nonisolated static func phase(_ task: BoardTask) -> (n: Int, of: Int, name: String?)? {
        if let phase = task.machine?.phase, phase.of > 0 { return (phase.n, phase.of, phase.name) }
        guard let run = task.runs.last, let i = run.phaseIndex, let n = run.totalPhases, n > 0 else { return nil }
        return (i, n, run.phase)
    }

    /// What the running stage does now, under the card's line: "Rebasing onto main".
    nonisolated static func activityLine(_ task: BoardTask) -> String? {
        task.isDone ? nil : task.machine?.activity?.label
    }

    /// A Ship watch that only watches its pull request: nothing works on the card, so the band does not turn; a round that rebases, merges or fixes is work again.
    nonisolated static func isWatching(_ task: BoardTask) -> Bool {
        guard let m = task.machine, !task.isDone else { return false }
        return m.running && m.state == "awaiting_ship" && m.activity == nil && !m.waitingOnYou
    }

    /// "4/4 criteria" once the stages passed some; a count that only says how many were planned says nothing on a card.
    nonisolated static func criteriaChip(_ m: BoardMachineFacts) -> String? {
        guard m.criteriaTotal > 0, m.criteriaDone > 0 else { return nil }
        return "\(m.criteriaDone)/\(m.criteriaTotal) \(m.criteriaTotal == 1 ? "criterion" : "criteria")"
    }

    /// "unit (macos) failing", the first check by name; else how many.
    nonisolated static func checksChip(failed: Int?, first: String?) -> String {
        if let first { return failed.map { $0 > 1 ? "\(first) + \($0 - 1) failing" : "\(first) failing" } ?? "\(first) failing" }
        return failed.map { "\($0) check\($0 == 1 ? "" : "s") failing" } ?? "Checks failing"
    }

    /// A machine's ticket, in its words: what it asks, why it stopped, who has it, what it does.
    nonisolated static func machineLine(_ m: BoardMachineFacts, isDone: Bool) -> String? {
        guard !isDone else { return nil }
        if m.unmade != nil { return "Not made: no answer" }
        if let hold = m.hold { return hold }
        if m.isStopped { return ["Stopped", m.reason].compactMap { $0 }.joined(separator: " · ") }
        if m.atPlanGate { return "Ready for your approval" }
        if m.waitingOnYou { return m.question ?? "Waits on you" }
        if let session = m.session { return [session.agent, session.summary ?? session.status].compactMap { $0 }.joined(separator: " · ") }
        if m.queued { return "Waits for a free slot" }
        if m.running, m.state == "awaiting_ship", m.activity == nil { return "Watching · " + (m.shipWait.map { $0.ready ? "ready to merge" : $0.why } ?? "the pull request") }
        if m.running { return [m.words.sentence, m.phase.map { "\($0.n)/\($0.of)" }].compactMap { $0 }.joined(separator: " · ") }
        return m.isPending ? "Being saved" : nil
    }

    /// What the foot of a card says a ticket needs of you, as the card study's Option A draws it.
    struct Footer: Equatable {
        enum Tone: Equatable { case warn, bad, ok, accent }
        /// Where a click on the band goes: the ticket (its tab by what it asks), the ticket to make again, or the pull request.
        enum Opens: Equatable { case ticket, edit, pullRequest }
        let tone: Tone
        let symbol: String
        let text: String
        var sub: String? = nil
        var opens = Opens.ticket
    }

    /// The footer a machine's ticket asks for; nil while it runs, is done, or asks nothing here. `over`: the gate has waited past its limit.
    nonisolated static func footer(_ task: BoardTask, over: Bool = false) -> Footer? {
        guard let m = task.machine, !task.isDone else { return nil }
        if m.unmade != nil || !m.conflicts.isEmpty { return Footer(tone: .bad, symbol: "exclamationmark.triangle", text: "Open the ticket", opens: .edit) }
        // Ready, and only a person merges it: the foot says so, as a plan at its gate does, while the watch keeps watching.
        if m.running, !m.waitingOnYou, m.shipWait?.ready == true, m.activity == nil { return Footer(tone: .ok, symbol: "arrow.triangle.merge", text: "Ready to merge", opens: .pullRequest) }
        if m.running, !m.waitingOnYou { return nil }
        let sub = over ? "Over · waiting on you" : nil
        if m.isStopped { return Footer(tone: .bad, symbol: "stop.circle", text: "Open the stop", sub: sub) }
        if m.atPlanGate { return Footer(tone: .warn, symbol: "doc.text", text: "Review plan", sub: sub) }
        if m.waitingOnYou, let question = m.question, question.hasPrefix("Answer") { return Footer(tone: .warn, symbol: "questionmark.bubble", text: question, sub: sub) }
        if let pr = task.pullRequest {
            if pr.checks == .failing || m.failedCheck != nil {
                return Footer(tone: .bad, symbol: "exclamationmark.triangle", text: pr.failed.map { "Fix the \($0) check\($0 == 1 ? "" : "s")" } ?? "Fix the checks", opens: .pullRequest)
            }
            if pr.checks == .passing, ["awaiting_ship", "pr_watch"].contains(m.state) { return Footer(tone: .ok, symbol: "arrow.triangle.merge", text: "Merge on GitHub", opens: .pullRequest) }
        }
        guard m.waitingOnYou else { return nil }
        if let evidence = m.evidence, evidence.count > 0 { return Footer(tone: .accent, symbol: "eye", text: "Look at the evidence", sub: sub) }
        return Footer(tone: .warn, symbol: "questionmark.circle", text: m.question ?? "Waits on you", sub: sub)
    }

    private var status: AgentStatus? { session?.status }
    /// A plan at its gate says so in the footer, so its line stays out.
    private var atPlan: Bool { !task.isDone && task.machine?.atPlanGate == true }
    private var waiting: Bool { !task.isDone && !atPlan && (task.machine?.waitingOnYou ?? BoardLogic.isWaitingOnYou(runState)) }
    /// The card's clock: the waiting gate, or a stage running long, as the machine counts them.
    private var clock: BoardClocks.Clock? { BoardClocks.cardClock(task) }
    /// Past the waiting gate: the footer says it has waited too long on you.
    private var overGate: Bool { waiting && clock?.kind == .waiting && clock?.tone == .over }
    private var stage: BoardStage { BoardLogic.stage(of: task) }

    var body: some View {
        let watching = Self.isWatching(task)
        let turning = (task.machine.map { $0.running && !task.isDone } ?? BoardLogic.bandTurns(status)) && !waiting && !watching
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                if showsTopRow { topRow }
                Text(task.title).font(.system(size: 12, weight: .medium))
                    .strikethrough(task.isDone).foregroundStyle(task.isDone ? .secondary : .primary)
                    .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                let now = view.showRuns && !atPlan ? Self.nowLine(task: task, session: session, state: runState, showsPR: view.properties.contains("pr")) : nil
                if let line = now {
                    // The line opens the thread: the reply is one click away.
                    HStack(spacing: 5) {
                        if watching { Image(systemName: "eye").font(.system(size: 9.5)).foregroundStyle(.secondary).help("Watching the pull request: nothing runs on it now") }
                        Text(line).font(.system(size: 10.5)).lineLimit(1)
                            .foregroundStyle(task.machine?.isStopped == true || task.machine?.hold != nil || task.machine?.unmade != nil ? InspectorInk.removed : waiting ? InspectorInk.waitingLine : Color.secondary)
                        if session?.unread == true { Circle().fill(SettingsTheme.accent).frame(width: 5, height: 5) }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { if session != nil { onOpenSession() } }
                    .help(session == nil ? line : "Open the session (O)")
                }
                if view.showRuns, let activity = Self.activityLine(task) {
                    HStack(spacing: 5) {
                        ProgressView().controlSize(.mini)
                        Text(activity).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                    }
                    .help(activity)
                }
                if turning, let phase = Self.phase(task) {
                    // The phase the harness or the machine's Build is on; it changes on a report, never animated.
                    PhaseBar(fraction: Double(phase.n) / Double(phase.of)).help("Phase \(phase.n) of \(phase.of)\(phase.name.map { ": \($0)" } ?? "")")
                }
                if let evidence = task.machine?.evidence, evidence.count > 0, !task.isDone { evidenceRow(evidence, thumbs: task.machine?.thumbs ?? []) }
                chipsRow
            }
            .padding(.horizontal, 9).padding(.top, 8).padding(.bottom, hasFooter ? 6 : 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            footerBand
        }
        .background(WindowChrome.raised, in: RoundedRectangle(cornerRadius: Self.corner))
        .clipShape(RoundedRectangle(cornerRadius: Self.corner))
        .overlay {
            if turning {
                LiveBand(corner: Self.corner)
            } else {
                RoundedRectangle(cornerRadius: Self.corner).strokeBorder(Color.primary.opacity(0.08))
            }
        }
        .overlay(alignment: .topTrailing) {
            if revealing, !Self.actions(task: task, session: session, canStart: canStart).isEmpty {
                hoverActions.padding(4)
                    .transition(.opacity.combined(with: .scale(scale: Motion.scale(0.9, reduceMotion), anchor: .topTrailing)))
            }
        }
        .overlay {
            if focused || selected {
                RoundedRectangle(cornerRadius: Self.corner).strokeBorder(SettingsTheme.accent, lineWidth: 2).padding(1)
            }
        }
        .onHover { hovering = $0 }
        .contentShape(RoundedRectangle(cornerRadius: Self.corner))
        // Transitions answer the user; nothing on a card moves by itself but the band.
        .animation(Motion.press(reduceMotion), value: revealing)
        .animation(Motion.press(reduceMotion), value: focused)
        .animation(Motion.fade(reduceMotion), value: turning)
    }

    /// The pointer is on the card and its stage swaps Start for the action buttons.
    private var revealing: Bool { hovering && Self.revealsOnHover(stage) }

    private var showsStart: Bool {
        task.machine?.action("start")?.allowed == true && !context.readOnly && !revealing
    }

    /// A personal task with no id, no project and no priority has no top row: only a dash would show.
    private var showsTopRow: Bool {
        context.displayId != nil || task.projectId != nil || task.machine?.project != nil || task.effectivePriority != .none || showsStart
    }

    /// Priority, the ticket's id, the project's dot; Start on the right in Intake.
    private var topRow: some View {
        HStack(spacing: 5) {
            // Priority leads every card (the study's Priority page), whatever Display shows.
            PriorityGlyph(priority: task.effectivePriority)
            if view.properties.contains("id"), let id = context.displayId {
                Text(id).font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1)
            }
            if view.properties.contains("project"), let p = context.project {
                Circle().fill(Color(hex: BoardPalette.hex(p.hue))).frame(width: 6, height: 6).help(p.name)
            }
            Spacer(minLength: 0)
            if showsStart {
                Button(action: onStart) { Image(systemName: "play.fill").font(.system(size: 8.5)).frame(width: 20, height: 20)
                    .background(SettingsTheme.accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 6)).foregroundStyle(SettingsTheme.accent) }
                    .buttonStyle(.plain).help("Start it (a)").accessibilityLabel("Start it")
            }
        }
        .frame(minHeight: 14)
    }

    /// What the card asks of you, at its foot: Allow or Deny while this Mac's live session of the ticket waits on a tool, else the
    /// ticket's ask in words with a go-arrow. A card never answers a gate: the band opens what does.
    /// The tool request this Mac's live session of the ticket holds, while the ticket waits on you.
    private var permission: ApprovalInfo? {
        guard waiting, let live = session, case .claudeApproval(let a) = AgentCards.pending(for: live, approval: island.pendingApproval, question: island.pendingQuestion) else { return nil }
        return a
    }

    private var hasFooter: Bool { permission != nil || Self.footer(task, over: overGate) != nil }

    @ViewBuilder private var footerBand: some View {
        if let a = permission {
            band(.warn) {
                Text("Allow \(a.command.isEmpty ? a.tool : a.command)?").font(.system(size: 10, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.78)
                Spacer(minLength: 4)
                decision("checkmark", .ok, "Allow, as the notch would") { runs.decide(.allow, for: a.id) }
                decision("xmark", .bad, "Deny") { runs.decide(.deny, for: a.id) }
            }
        } else if let footer = Self.footer(task, over: overGate) {
            let tone = footer.tone
            Button(action: { open(footer.opens) }) {
                band(tone) {
                    Image(systemName: footer.symbol).font(.system(size: 10, weight: .semibold)).foregroundStyle(tone.ink)
                    Text(footer.text).font(.system(size: 10, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.78)
                    if let sub = footer.sub { Text("· \(sub)").font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1) }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.system(size: 7.5, weight: .heavy)).foregroundStyle(Color(nsColor: .controlBackgroundColor))
                        .frame(width: 15, height: 15).background(tone.ink, in: Circle())
                }
            }
            .buttonStyle(.plain)
            .help(footer.opens == .pullRequest ? "Open the pull request (P)" : footer.opens == .edit ? "Open the ticket" : "Open the ticket to answer it: \(task.machine?.question ?? task.machine?.reason ?? "it needs you")")
        }
    }

    /// The footer's frame: a fixed band bleeding to the card's edges, softly tinted, a hairline above.
    private func band<Content: View>(_ tone: Footer.Tone, @ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 5, content: content)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: Self.footerHeight, maxHeight: Self.footerHeight, alignment: .leading)
            .background(tone.fill)
            .overlay(alignment: .top) { Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 1) }
            .contentShape(Rectangle())
    }

    private func decision(_ symbol: String, _ tone: Footer.Tone, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 9, weight: .bold)).foregroundStyle(tone.ink)
                .frame(width: 20, height: 20).background(tone.fill, in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain).help(help).accessibilityLabel(help)
    }

    private func open(_ target: Footer.Opens) {
        switch target {
        case .ticket: onApprove()
        case .edit: onEdit()
        case .pullRequest: if task.pullRequest != nil { onOpenPullRequest() } else { onApprove() }
        }
    }

    private var chipsRow: some View {
        let chips = tagChips
        return Group {
            if !chips.isEmpty {
                WrapLayout(spacing: 4) {
                    ForEach(chips, id: \.text) { chip in
                        HStack(spacing: 3) {
                            if let dot = chip.dot { Circle().fill(dot).frame(width: 5, height: 5) }
                            if let mark = chip.mark { HarnessMark(engine: mark, size: 8) }
                            if let symbol = chip.symbol { Image(systemName: symbol).font(.system(size: 8.5, weight: .semibold)) }
                            Text(chip.text)
                        }
                        .font(.system(size: 10)).monospacedDigit().lineLimit(1)
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(chip.fill, in: Capsule())
                        .foregroundStyle(chip.ink)
                    }
                }
            }
        }
    }

    private struct Chip {
        let text: String
        var tone: Tone = .plain
        var dot: Color? = nil
        /// Only the clock's chip carries one: the timer.
        var symbol: String? = nil
        /// The engine chip's mark: the ticket picked its engine.
        var mark: HarnessEngine? = nil
        var fill: Color {
            switch tone {
            case .plain: Color.primary.opacity(0.05)
            case .good: Color(hex: BotState.finished.hex).opacity(0.15)
            case .warn: Color(hex: BotState.approval.hex).opacity(0.15)
            case .bad: Color(hex: BotState.error.hex).opacity(0.14)
            }
        }
        @MainActor var ink: Color {
            switch tone {
            case .plain: .secondary
            case .good: InspectorInk.added
            case .warn: InspectorInk.approval
            case .bad: InspectorInk.removed
            }
        }
    }

    /// Chips only when they say something: no glyphs, neutral unless they warn.
    private var tagChips: [Chip] {
        var out: [Chip] = []
        if let statusColumn { out.append(Chip(text: statusColumn.name)) }
        if let m = task.machine, !m.conflicts.isEmpty { out.append(Chip(text: "Not saved", tone: .bad)) }
        // A draft moved to Done was cancelled: archived, and it stays in Done.
        if task.isDone, task.machine?.archiveReason == "cancelled" { out.append(Chip(text: "Cancelled")) }
        // The engine the ticket picked for itself; one it inherits says nothing here.
        if let engine = task.engine { out.append(Chip(text: engine.name, mark: engine.engine)) }
        if let clock {
            let tone: Tone = switch clock.tone { case .plain: .plain; case .warn: .warn; case .over: .bad }
            out.append(Chip(text: BoardClocks.text(clock, prefix: true), tone: tone, symbol: clock.kind == .waiting ? "timer" : nil))
        }
        if let pr = task.pullRequest, !task.isDone {
            if pr.checks == .failing || task.machine?.failedCheck != nil { out.append(Chip(text: Self.checksChip(failed: pr.failed, first: task.machine?.failedCheck), tone: .bad)) }
            else if pr.checks == .passing, ["awaiting_ship", "pr_watch"].contains(task.machine?.state) { out.append(Chip(text: "Ready to merge", tone: .good)) }
        }
        if let text = task.machine?.suggestion { out.append(Chip(text: text, symbol: "sparkles")) }
        if let m = task.machine, let text = Self.criteriaChip(m) { out.append(Chip(text: text, tone: m.criteriaDone == m.criteriaTotal ? .good : .plain)) }
        if view.properties.contains("estimate"), let time = Self.timeChip(task) { out.append(Chip(text: time)) }
        if context.dueDates, let due = task.dueAt, !task.isDone, let chip = BoardLogic.dueChip(due) {
            out.append(Chip(text: chip.text, tone: chip.late ? .bad : .plain))
        }
        if view.properties.contains("type"), task.kind == .bug { out.append(Chip(text: "bug", tone: .bad)) }
        if view.properties.contains("labels"), let m = task.machine, !m.labels.isEmpty {
            out += m.labels.prefix(3).map { Chip(text: $0.name, dot: Color(hex: BoardPalette.hex($0.hue))) }
        } else if view.properties.contains("labels") {
            out += task.labels.prefix(3).map { name in Chip(text: name, dot: context.labelHues[name].map { Color(hex: BoardPalette.hex($0)) }) }
        }
        if let m = task.machine { if m.subtasks > 0 { out.append(Chip(text: "\(m.subtasksDone)/\(m.subtasks)")) } }
        else if !task.checklist.isEmpty { out.append(Chip(text: "\(task.checklist.filter(\.done).count)/\(task.checklist.count)")) }
        if task.rolledCount > 0, !task.isDone {
            out.append(Chip(text: task.rolledCount == 1 ? "Rolled over" : "Rolled \(task.rolledCount)×", tone: .warn))
        }
        if view.properties.contains("branch"), let b = task.branch { out.append(Chip(text: b)) }
        if view.properties.contains("effort"), let e = task.effort { out.append(Chip(text: e)) }
        if view.properties.contains("updated") { out.append(Chip(text: BoardLogic.ago(task.updatedAt, now: Date()))) }
        if view.showCost, let cost = session?.costUSD { out.append(Chip(text: String(format: "$%.2f", cost))) }
        return out
    }

    /// The pack's thumbnails, 40 × 26, as many as it holds up to two, then "+n"; the tick says you rated it.
    private func evidenceRow(_ evidence: BoardMachineFacts.Evidence, thumbs: [BoardMachineFacts.Thumb]) -> some View {
        HStack(spacing: 3) {
            ForEach(0..<min(2, evidence.count), id: \.self) { i in
                CardThumb(thumb: thumbs.indices.contains(i) ? thumbs[i] : nil, ticket: task.machine?.ticketId)
            }
            if evidence.count > 2 { Text("+\(evidence.count - 2)").font(.system(size: 10)).foregroundStyle(.secondary).padding(.horizontal, 5).padding(.vertical, 1).background(Color.primary.opacity(0.05), in: Capsule()) }
            Spacer(minLength: 0)
            if evidence.seen { Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(InspectorInk.added).help("You rated it") }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Evidence: \(evidence.count) item\(evidence.count == 1 ? "" : "s")\(evidence.seen ? ", rated" : "")")
    }

    private var hoverActions: some View {
        HStack(spacing: 2) {
            ForEach(Self.actions(task: task, session: session, canStart: canStart), id: \.self) { a in
                switch a {
                case "start":   Button { onStart() } label: { Image(systemName: "play.fill") }.help("Start it: the Harness's pipeline (a)")
                case "session": Button { onOpenSession() } label: { Image(systemName: "bubble.left") }.help("Open the session (O)")
                default:        Button { onOpenPullRequest() } label: { Image(systemName: "arrow.up.right.square") }.help("Open the pull request (P)")
                }
            }
        }
        .buttonStyle(.borderless).controlSize(.mini)
        .padding(3)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
    }
}

extension BoardCardView.Footer.Tone {
    /// The band's soft wash: the state's own colour, as the chips wear it.
    @MainActor var fill: Color {
        switch self {
        case .warn: Color(hex: BotState.approval.hex).opacity(0.15)
        case .bad: Color(hex: BotState.error.hex).opacity(0.14)
        case .ok: Color(hex: BotState.finished.hex).opacity(0.15)
        case .accent: SettingsTheme.accent.opacity(0.14)
        }
    }

    /// The icon, the go-arrow's disc and the decision glyphs.
    @MainActor var ink: Color {
        switch self {
        case .warn: InspectorInk.approval
        case .bad: InspectorInk.removed
        case .ok: InspectorInk.added
        case .accent: SettingsTheme.accent
        }
    }
}

/// One of the pack's thumbnails, 40 × 26: the machine's image once read, the plain tile until then or without one.
struct CardThumb: View {
    let thumb: BoardMachineFacts.Thumb?
    let ticket: String?
    @Environment(CardThumbs.self) private var thumbs

    var body: some View {
        RoundedRectangle(cornerRadius: 4).fill(SettingsTheme.accent.opacity(0.14)).frame(width: 40, height: 26)
            .overlay {
                if let thumb, let image = thumbs.images[thumb.href] {
                    Image(nsImage: image).resizable().scaledToFill().frame(width: 40, height: 26).clipShape(RoundedRectangle(cornerRadius: 4))
                } else {
                    Image(systemName: thumb?.kind == "video" ? "play.fill" : "photo").font(.system(size: 10)).foregroundStyle(SettingsTheme.accent.opacity(0.7))
                }
            }
            .help(thumb?.label ?? "")
            // Read when the card shows, once; nothing reads them again by itself.
            .task(id: thumb?.href) { if let thumb { await thumbs.load(thumb) } }
    }
}

/// Priority as SF Symbols: bars for low to high, a red square for urgent, a dash for none.
struct PriorityGlyph: View {
    let priority: BoardPriority

    var body: some View {
        let s = priority.symbol
        Image(systemName: s.name, variableValue: s.value)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(priority == .urgent ? Color(hex: BotState.error.hex) : priority == .none ? Color.secondary.opacity(0.6) : Color.primary.opacity(0.75))
            .frame(width: 12, height: 12)
            .help(priority.label)
            .accessibilityLabel(priority.label)
    }
}

/// A run's phase: a 3 pt bar in the working colour.
struct PhaseBar: View {
    let fraction: Double
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.07))
                Capsule().fill(Color(hex: BotState.working.hex)).frame(width: g.size.width * min(1, max(0, fraction)))
            }
        }
        .frame(height: 3)
    }
}

/// The small ring on the run row, in the session's state colour.
struct RunRing: View {
    let status: AgentStatus?
    var body: some View {
        Circle()
            .strokeBorder(status.map { Color(hex: $0.hex) } ?? Color.secondary.opacity(0.4), lineWidth: 1.5)
            .frame(width: 10, height: 10)
    }
}
