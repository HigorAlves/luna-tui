import LunaMachine
import SwiftUI
import LunaDesign

// What the page's tabs hold that the machine's typed answers fill: the activity and the comments with their box, the tests'
// verdicts, the pull request's live facts and the engines each pack ran on.

/// What happened, newest first, in the machine's own sentences: who, what, when, and what was said under it.
struct TaskActivityList: View {
    let timeline: TaskTimeline?
    var problem: String?

    /// Every entry of every stage but the waiting bands (the Timeline draws those), newest first.
    nonisolated static func entries(_ timeline: TaskTimeline) -> [TaskTimeline.Entry] {
        timeline.stages.flatMap(\.entries).filter { $0.kind != .waitingOnYou && $0.kind != .waitingForStart }.sorted { $0.at > $1.at }
    }

    var body: some View {
        if let timeline {
            let entries = Self.entries(timeline)
            if entries.isEmpty { TicketNote("Nothing yet.") } else {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(entries) { entry in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            TaskAvatar(actor: entry.actor, size: 20).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 4 }
                            VStack(alignment: .leading, spacing: 3) {
                                Text("\(Text(Self.who(entry.actor)).fontWeight(.semibold)) \(entry.text)").font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true)
                                    .foregroundStyle(entry.tone == .back ? InspectorInk.removed : Color.primary)
                                if let quote = TaskEntryRow.quote(entry) { TaskQuote(text: quote, tone: entry.tone) }
                            }
                            Spacer(minLength: 8)
                            Text(TaskTimes.hour(entry.at) ?? "").font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                }
            }
        } else {
            TicketNote(problem ?? "Reading…")
        }
    }

    nonisolated static func who(_ actor: TaskTimeline.Actor) -> String { actor.kind == .person ? "You" : actor.name.isEmpty ? "Harness" : actor.name }
}

/// The comments, newest last, as they were said.
struct TaskCommentsList: View {
    let comments: [BoardComment]

    var body: some View {
        if comments.isEmpty { TicketNote("No comments yet.") } else {
            VStack(alignment: .leading, spacing: 10) { ForEach(comments) { CommentRow(comment: $0) } }
        }
    }
}

/// "Comment, or tell the agent…": the foot of Activity and of the inspector.
struct TaskCommentBox: View {
    @Binding var text: String
    let canComment: Bool
    /// A session holds the ticket: ↩ may reach it. A pipeline ticket has no agent to talk to.
    var toAgent = false
    let onSend: () -> Void
    var focus: FocusState<Bool>.Binding?

    var body: some View {
        HStack(spacing: 10) {
            field
            HStack(spacing: 5) {
                InspectorKeycap(keys: "↩"); Text(toAgent ? "to the agent" : "comment")
            }
            .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize()
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(WindowChrome.raised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.12)))
    }

    @ViewBuilder private var field: some View {
        let base = TextField("", text: $text, prompt: Text(toAgent ? "Comment, or tell the agent…" : "Comment…").foregroundStyle(.tertiary), axis: .vertical)
            .accessibilityLabel("Comment").textFieldStyle(.plain).font(.system(size: 12.5)).lineLimit(1...6)
            .disabled(!canComment)
            .onKeyPress(.return, phases: .down) { press in
                if press.modifiers.contains(.shift) { return .ignored }
                if canComment, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { onSend() }
                return .handled
            }
        if let focus { base.focused(focus) } else { base }
    }
}

/// The plan's cases with what verifying said of each, the coverage of the lines it added and the mutation score.
struct TaskTestsView: View {
    let tests: TaskTests
    /// The plan's own scenarios are drawn above instead (`TicketCasesView`).
    var cases = true

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if cases {
                TicketBlock(title: "Cases", count: Self.count(tests)) {
                    VStack(spacing: 0) {
                        ForEach(tests.cases) { c in
                            TicketRow(title: c.title, detail: c.criterion, end: [c.layer, c.ranIn.map { "in \($0)" }].compactMap { $0 }.joined(separator: " · ")) {
                                TicketMark(ok: c.verdict == .pass ? true : c.verdict == .fail ? false : nil)
                            }
                        }
                    }
                }
            }
            if let coverage = tests.coverage {
                TicketBlock(title: "Coverage", count: "\(coverage.covered) of \(coverage.added) added lines") {
                    VStack(spacing: 0) { ForEach(coverage.files, id: \.path) { f in TicketRow(title: f.path, end: "\(f.covered) of \(f.added)") { TicketMark(ok: f.covered == f.added ? true : nil) } } }
                }
            }
            if let mutation = tests.mutation {
                TicketBlock(title: "Mutation") { InspectorFactRow(label: "Score") { Text(Self.score(mutation)) }.inspectorCard() }
            }
        }
    }

    /// "3 of 4 passed · 1 failed".
    nonisolated static func count(_ tests: TaskTests) -> String {
        let t = tests.totals, all = tests.cases.count
        return ["\(t.passed) of \(all) passed", t.failed > 0 ? "\(t.failed) failed" : nil, t.pending > 0 ? "\(t.pending) not run" : nil].compactMap { $0 }.joined(separator: " · ")
    }

    nonisolated static func score(_ m: TaskTests.Mutation) -> String {
        let plain = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...1)).locale(Locale(identifier: "en_US"))
        let score = m.score.formatted(plain)
        return m.min.map { "\(score) against the \($0.formatted(plain)) it needs" } ?? score
    }
}

/// The pull request: its live facts, when they were read, and what the machine could not read.
struct TaskPRView: View {
    let read: TaskPrRead?
    /// What the detail holds locally, until the facts are read.
    let local: TaskPr?
    let ship: TicketShip?
    let session: TicketSession?
    var problem: String?
    let onOpen: (URL) -> Void
    var now = Date()

    var body: some View {
        let pr = read?.pr ?? local
        let url = pr.flatMap { URL(string: $0.url) } ?? ship?.pr.flatMap { URL(string: $0.url) } ?? session?.pr.flatMap { URL(string: "https://\($0.repo)/pull/\($0.number)") }
        let number = pr?.number ?? ship?.pr?.number ?? session?.pr?.number
        VStack(alignment: .leading, spacing: 14) {
            if let number, let url {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.triangle.pull").font(.system(size: 12)).foregroundStyle(.secondary)
                    Text(verbatim: "Pull request #\(number)").font(.system(size: 13, weight: .semibold))
                    if let state = pr?.state, state != .unknown { InspectorPill(text: Self.state(state, draft: pr?.draft == true), fill: Color.primary.opacity(0.06), ink: .secondary) }
                    Spacer()
                    Button { onOpen(url) } label: { HStack(spacing: 5) { Text("Open ↗"); InspectorKeycap(keys: "O") } }.buttonStyle(InspectorButtonStyle(tone: .grey))
                }
                .inspectorCard()
            }
            if let pr, read?.pr != nil {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Self.facts(pr), id: \.0) { fact in InspectorFactRow(label: fact.0) { Text(fact.1) } }
                }
                .inspectorCard()
            }
            if let at = read?.at, let d = TaskTimes.date(at) { TicketNote("Read \(BoardLogic.ago(d, now: now)).") }
            ForEach(read?.problems ?? [], id: \.code) { p in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle").font(.system(size: 11)).foregroundStyle(InspectorInk.approval)
                    Text(p.message).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                }
            }
            if let problem { TicketNote(problem) }
            if read == nil && problem == nil && number != nil { TicketNote("Reading its checks…") }
            if let ship {
                VStack(spacing: 0) { ForEach(ship.checklist, id: \.id) { item in TicketRow(title: TicketWords.checklist(item.id), end: item.detail) { TicketMark(ok: item.ok) } } }
                if let auto = ship.autoMerge { TicketNote(auto.allowed ? "It merges by itself once every item passes." : auto.reason ?? "A person merges it.") }
                if ship.fixRounds > 0 && pr?.fixRounds == nil { TicketNote("\(ship.fixRounds) fix\(ship.fixRounds == 1 ? "" : "es") pushed after review.") }
            }
            if number == nil { TicketNote("No pull request yet.") }
        }
    }

    nonisolated static func state(_ state: TaskPr.State, draft: Bool) -> String { draft && state == .open ? "Draft" : state.rawValue.sentence }

    /// What the machine read, one line each; a fact it didn't read is left out.
    nonisolated static func facts(_ pr: TaskPr) -> [(String, String)] {
        var out: [(String, String)] = []
        if let checks = pr.checks, checks.state != .unknown {
            let words: String = switch checks.state {
            case .passing: "\(checks.passed) of \(checks.total) passing"
            case .failing: "\(checks.failed.count) failing" + (checks.failed.isEmpty ? "" : ": \(checks.failed.joined(separator: ", "))")
            case .pending: "\(checks.passed) of \(checks.total) done, running"
            case .none, .unknown: "None"
            }
            out.append(("Checks", words))
        }
        if let review = pr.reviewDecision, review != .unknown {
            out.append(("Review", review == .approved ? "Approved" : review == .changesRequested ? "Changes requested" : review == .reviewRequired ? "Review required" : "None yet"))
        }
        if let mergeable = pr.mergeable, mergeable != .unknown { out.append(("Merge", mergeable == .mergeable ? "Can merge" : "Conflicts with \(pr.baseRef ?? "the base")")) }
        if let threads = pr.unresolvedThreads { out.append(("Threads", threads == 0 ? "All resolved" : "\(threads) unresolved")) }
        if let auto = pr.autoMerge { out.append(("Auto merge", auto ? "On" : "Off")) }
        if let rounds = pr.fixRounds, rounds > 0 { out.append(("Fix rounds", "\(rounds)")) }
        if let head = pr.headRef { out.append(("Branch", pr.baseRef.map { "\(head) → \($0)" } ?? head)) }
        return out
    }
}

/// What each pack ran on for this ticket: the engine it was given, the one it ran on, effort, runs and cost; the ones not started can be picked.
struct TaskEnginesView: View {
    let uses: [TaskEngineUse]
    let page: EnginesPage
    let row: Int
    let onPick: (EnginesPage.Row) -> Void

    var body: some View {
        if uses.isEmpty && page.rows.isEmpty { TicketNote("The Harness's engines weren't read yet.") } else {
            TicketBlock(title: "Engines by stage") {
                VStack(spacing: 0) {
                    ForEach(Array(uses.enumerated()), id: \.element.id) { i, use in
                        let picker = page.rows.first { $0.pack == use.pack }
                        Button { if let picker, !picker.isFixed { onPick(picker) } } label: {
                            TicketRow(title: "\(use.stage.isEmpty ? use.pack.replacingOccurrences(of: "_", with: " ").sentence : use.stage) · \(use.pack.replacingOccurrences(of: "_", with: " "))",
                                      detail: Self.detail(use), end: Self.end(use), on: i == row) {
                                Image(systemName: "cpu").font(.system(size: 11.5)).foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain).disabled(picker.map(\.isFixed) ?? true)
                        .help(picker.map { $0.isFixed ? "Its stage started: its engine can't change" : "Pick this stage's engine (E)" } ?? "")
                    }
                }
            }
        }
    }

    /// "chosen claude:opus, the default is claude:sonnet · ran on Opus 5.5 · High".
    nonisolated static func detail(_ use: TaskEngineUse) -> String {
        let given = use.chosen.map { "Picked on this ticket: \($0)" + (use.defaultEngine.map { ", the default is \($0)" } ?? "") } ?? use.defaultEngine.map { "The default: \($0)" } ?? "The stage's own"
        let ran = use.ranOn.map { "Ran on \(TaskRunWords.model(use.modelId) ?? $0)" + (use.effort.map { " · \($0.capitalized)" } ?? "") }
        return [given, ran].compactMap { $0 }.joined(separator: " · ")
    }

    /// "2 runs · 96 turns · $5.20".
    nonisolated static func end(_ use: TaskEngineUse) -> String {
        guard use.runs > 0 else { return "not run" }
        return ["\(use.runs) run\(use.runs == 1 ? "" : "s")", use.turns > 0 ? "\(use.turns) turns" : nil, "$" + String(format: "%.2f", use.costUsd)].compactMap { $0 }.joined(separator: " · ")
    }
}
