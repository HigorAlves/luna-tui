import LunaMachine
import LunaDesign
import SwiftUI
import BuddyEngine

/// A section's heading and what is under it.
struct TicketBlock<Content: View>: View {
    let title: String
    var count: String? = nil
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TaskHeading(title: title, count: count)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Text the machine or a person wrote, as Markdown.
struct TicketText: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        MarkdownView(text: text, baseSize: 12.5, tint: .primary, lineSpacing: 2.5, codeFill: Color.primary.opacity(0.05))
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A quiet line: nothing here yet, and why.
struct TicketNote: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
}

/// One of a list: a leading mark, the words, a quiet end.
struct TicketRow<Lead: View>: View {
    let title: String
    var detail: String? = nil
    var end: String? = nil
    var on = false
    @ViewBuilder let lead: () -> Lead

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            lead().frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true)
                if let detail { Text(detail).font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 8)
            if let end { Text(end).font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit().lineLimit(1) }
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(on ? SettingsTheme.accentWash : .clear, in: .rect(cornerRadius: 8, style: .continuous))
        .contentShape(.rect)
    }
}

/// Passed, failed, not said: a 16 pt disc in the state's colours.
struct TicketMark: View {
    /// nil: not said yet.
    let ok: Bool?
    var body: some View {
        Image(systemName: ok.map { $0 ? "checkmark.circle.fill" : "xmark.circle.fill" } ?? "circle.dashed")
            .font(.system(size: 12.5))
            .foregroundStyle(ok.map { $0 ? InspectorInk.added : InspectorInk.removed } ?? Color.secondary)
            .accessibilityLabel(ok.map { $0 ? "Passed" : "Failed" } ?? "Not run")
    }
}

/// Output in the dark block the shell has.
struct TicketOutput: View {
    let lines: [String]
    var earlier = 0
    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            if earlier > 0 { Text("⋯ \(earlier) lines before").foregroundStyle(InspectorInk.terminalDim) }
            ForEach(Array(lines.enumerated()), id: \.offset) { Text(verbatim: $0.element).textSelection(.enabled) }
        }
        .font(.system(size: 11, design: .monospaced)).foregroundStyle(InspectorInk.terminalText)
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(InspectorInk.terminal, in: .rect(cornerRadius: 8, style: .continuous))
    }
}

// MARK: - Tests

// MARK: - Question

struct TicketQuestionView: View {
    let page: QuestionPage
    @Binding var answers: [String: String]
    let canAnswer: Bool
    let onAnswer: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let error = page.error { Text(error).font(.system(size: 12)).foregroundStyle(InspectorInk.removed).fixedSize(horizontal: false, vertical: true) }
            if let note = page.note { TicketNote(note) }
            ForEach(Array(page.questions.enumerated()), id: \.element.id) { i, q in
                VStack(alignment: .leading, spacing: 6) {
                    Text("\(i + 1). \(q.text)").font(.system(size: 13, weight: .medium)).fixedSize(horizontal: false, vertical: true)
                    TextField("", text: Binding(get: { answers[q.text] ?? "" }, set: { answers[q.text] = $0 }), prompt: Text(q.recommended ?? "Your answer").foregroundStyle(.tertiary), axis: .vertical)
                        .accessibilityLabel(q.text)
                        .textFieldStyle(.plain).font(.system(size: 12.5)).lineLimit(1...6)
                        .padding(.horizontal, 11).padding(.vertical, 8)
                        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.primary.opacity(0.12)))
                        .disabled(!canAnswer)
                    if let recommended = q.recommended {
                        Button("Take “\(recommended)”") { answers[q.text] = recommended }.buttonStyle(.plain).foregroundStyle(SettingsTheme.accent).font(.system(size: 11.5)).disabled(!canAnswer)
                    }
                }
            }
            if !page.questions.isEmpty {
                HStack {
                    Spacer()
                    Button("Answer") { onAnswer() }.buttonStyle(InspectorButtonStyle(tone: .primary, height: 28)).disabled(!canAnswer || answers.values.allSatisfy { $0.trimmingCharacters(in: .whitespaces).isEmpty })
                }
            }
            if !page.candidates.isEmpty {
                TicketBlock(title: "Could be the same as", count: "\(page.candidates.count)") {
                    VStack(spacing: 0) { ForEach(page.candidates) { c in TicketRow(title: c.title, end: c.why) { Text("\(c.slot)").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary) } } }
                }
            }
            if !page.missing.isEmpty {
                TicketBlock(title: "It still needs") {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(page.missing, id: \.self) { Text("· \($0.sentence)").font(.system(size: 12.5)) }
                        Text("Give it with :context").font(.system(size: 11.5)).foregroundStyle(.secondary)
                    }
                }
            }
            if !page.settled.isEmpty {
                TicketBlock(title: "Settled by the council") {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(page.settled.enumerated()), id: \.offset) { _, s in
                            VStack(alignment: .leading, spacing: 1) {
                                Text(s.question).font(.system(size: 12)).foregroundStyle(.secondary)
                                Text(s.answer).font(.system(size: 12.5))
                            }
                        }
                    }
                }
            }
            if !page.changes.isEmpty {
                TicketBlock(title: "Changes") {
                    VStack(spacing: 0) { ForEach(Array(page.changes.enumerated()), id: \.offset) { _, c in TicketRow(title: c.pack, detail: c.why, end: c.what) { EmptyView() } } }
                }
            }
            if !page.rules.isEmpty { TicketBlock(title: "Rules it would keep", count: "\(page.rules.count)") { VStack(alignment: .leading, spacing: 4) { ForEach(page.rules, id: \.self) { Text("· \($0)").font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true) } } } }
            if let config = page.config { TicketBlock(title: "Proposed luna.yaml") { TicketOutput(lines: config.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)) } }
            if let base = page.baseImage {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle").font(.system(size: 11.5)).foregroundStyle(InspectorInk.approval)
                    Text("Approving this doesn't approve its base image, \(base).").font(.system(size: 12))
                }
            }
        }
    }
}

// MARK: - Stopped, Now, Result

struct TicketStoppedView: View {
    let page: StoppedPage
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 12.5)).foregroundStyle(InspectorInk.removed)
                    Text(page.head).font(.system(size: 13, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                }
                if let sentence = page.sentence { Text(sentence).font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true) }
                if let how = page.how { Text(how).font(.system(size: 11.5)).foregroundStyle(.secondary) }
                if let at = page.resumesAt { Text("Goes on at \(at)").font(.system(size: 11.5)).foregroundStyle(.secondary) }
                if page.auto { Text(page.held ? "On hold: it waits for you" : "The Harness answers it by itself unless you hold it").font(.system(size: 11.5)).foregroundStyle(.secondary) }
            }
            .inspectorCard(padding: EdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 14))
            if let summary = page.summary { TicketText(summary) }
            ForEach(page.questions) { q in TicketRow(title: q.text, detail: q.recommended) { Image(systemName: "questionmark.circle").font(.system(size: 12)).foregroundStyle(InspectorInk.question) } }
            if !page.output.isEmpty { TicketBlock(title: "Output") { TicketOutput(lines: page.output, earlier: page.earlier) } }
        }
    }
}

struct TicketResultView: View {
    let page: ResultPage
    let workspace: TicketWorkspace
    let canEditReview: Bool
    let onDismiss: (ResultPage.Finding) -> Void
    let canDismiss: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let question = page.releaseQuestion {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        if page.isHighRisk { Image(systemName: "flag.fill").font(.system(size: 11)).foregroundStyle(InspectorInk.approval) }
                        Text(question).font(.system(size: 13, weight: .semibold))
                        if page.isHighRisk { Text("High risk").font(.system(size: 11)).foregroundStyle(InspectorInk.approval) }
                    }
                }
                .inspectorCard()
            }
            if let review = page.review { TicketReviewDraft(review: review, workspace: workspace, canEdit: canEditReview) }
            if !page.checklist.isEmpty {
                TicketBlock(title: "Ship checklist", count: "\(page.checklist.count { $0.ok }) of \(page.checklist.count)") {
                    VStack(spacing: 0) { ForEach(page.checklist, id: \.id) { item in TicketRow(title: TicketWords.checklist(item.id), end: item.detail) { TicketMark(ok: item.ok) } } }
                }
            }
            if let what = page.what {
                TicketBlock(title: "Summary") {
                    VStack(alignment: .leading, spacing: 6) {
                        TicketText(what)
                        if let why = page.why { HStack(alignment: .firstTextBaseline, spacing: 8) { Text("Why").font(.system(size: 11.5)).foregroundStyle(.secondary); Text(why).font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true) } }
                    }
                }
            }
            if !page.findings.isEmpty {
                TicketBlock(title: "Findings", count: "\(page.findings.count) open") { VStack(alignment: .leading, spacing: 8) { ForEach(page.findings) { finding($0) } } }
            }
            if !page.settled.isEmpty {
                TicketBlock(title: "Settled") { VStack(spacing: 0) { ForEach(Array(page.settled.enumerated()), id: \.offset) { _, s in TicketRow(title: s.title, end: s.how) { TicketMark(ok: true) } } } }
            }
        }
    }

    private func finding(_ f: ResultPage.Finding) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                InspectorPill(text: ResultPage.label(f.level).uppercased(), fill: (f.level == "blocker" ? InspectorInk.removed : f.level == "nit" ? Color.secondary : InspectorInk.approval).opacity(0.14),
                              ink: f.level == "blocker" ? InspectorInk.removed : f.level == "nit" ? .secondary : InspectorInk.approval)
                Text(f.title).font(.system(size: 12.5, weight: .medium)).fixedSize(horizontal: false, vertical: true)
                if f.unsure { Text("unsure").font(.system(size: 11)).foregroundStyle(.secondary) }
                Spacer(minLength: 8)
                Button("Dismiss…") { onDismiss(f) }.buttonStyle(InspectorButtonStyle(tone: .grey, height: 22, size: 11)).disabled(!canDismiss || f.id.hasPrefix(f.level + "-"))
            }
            if let body = f.body { Text(body).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            HStack(spacing: 8) {
                if let place = f.place { Text(place).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary) }
                if let c = f.criterion { Text(c).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary) }
            }
        }
        .inspectorCard()
    }
}

// MARK: - Runs, Diff, Evidence, Design, PR, Activity, Engines, Overview

struct TicketRunsView: View {
    let runs: [TicketRun]
    let row: Int
    let onPick: (Int) -> Void
    var body: some View {
        if runs.isEmpty { TicketNote("Nothing ran yet.") } else {
            TicketBlock(title: "Runs", count: "\(runs.count)") {
                VStack(spacing: 0) {
                    ForEach(Array(runs.enumerated()), id: \.element.id) { i, run in
                        Button { onPick(i) } label: {
                            TicketRow(title: TicketWords.state(run.stage).sentence + (run.attempt > 1 ? " #\(run.attempt)" : ""),
                                      detail: [run.engine, run.outcome.map { $0.replacingOccurrences(of: "_", with: " ") }, run.turns.map { "\($0) turns" }].compactMap { $0 }.joined(separator: " · "),
                                      end: [run.costUsd.map { "$" + String(format: "%.2f", $0) }, TicketWhen.took(run.startedAt, run.endedAt)].compactMap { $0 }.joined(separator: " · "), on: i == row) {
                                if run.status == "running" { Circle().fill(Color(hex: BotState.working.hex)).frame(width: 7, height: 7) } else { TicketMark(ok: run.status == "passed" ? true : run.status == "failed" ? false : nil) }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }
}

struct TicketDiffView: View {
    let diff: TicketDiff?
    let patch: TicketDiff?
    let file: String?
    let onFile: (String) -> Void
    var body: some View {
        if let diff, !diff.files.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    Text("\(diff.files.count) file\(diff.files.count == 1 ? "" : "s")").font(.system(size: 12, weight: .semibold))
                    Text("+\(diff.added)").foregroundStyle(InspectorInk.added)
                    Text("−\(diff.removed)").foregroundStyle(InspectorInk.removed)
                    Spacer()
                    Text("\(diff.head.prefix(7)) against \(diff.base.prefix(7))").foregroundStyle(.secondary)
                }
                .font(.system(size: 11.5, design: .monospaced))
                VStack(spacing: 0) {
                    ForEach(diff.files) { f in
                        Button { onFile(f.path) } label: {
                            TicketRow(title: f.path, end: "+\(f.added) −\(f.removed)", on: f.path == file) {
                                Text(f.status).font(.system(size: 11, weight: .semibold, design: .monospaced)).foregroundStyle(f.status == "A" ? InspectorInk.added : f.status == "D" ? InspectorInk.removed : InspectorInk.approval)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                if let text = patch?.patch {
                    DiffView(lines: Self.lines(text), path: file)
                    if patch?.truncated == true { TicketNote("Cut at 512 KB.") }
                } else if file != nil { TicketNote("Reading…") }
            }
        } else { TicketNote("No changes yet: Build makes the branch.") }
    }

    nonisolated static func lines(_ patch: String) -> [DiffLine] {
        patch.split(separator: "\n", omittingEmptySubsequences: false).compactMap { line in
            if line.hasPrefix("@@") { return DiffLine(mark: .hunk, text: String(line)) }
            if line.hasPrefix("+++") || line.hasPrefix("---") || line.hasPrefix("diff ") || line.hasPrefix("index ") { return nil }
            if line.hasPrefix("+") { return DiffLine(mark: .added, text: String(line.dropFirst())) }
            if line.hasPrefix("-") { return DiffLine(mark: .removed, text: String(line.dropFirst())) }
            return DiffLine(mark: .same, text: String(line.hasPrefix(" ") ? line.dropFirst() : line))
        }
    }
}

struct TicketEvidenceView: View {
    let evidence: TicketEvidence?
    let artifacts: [TicketArtifact]
    let row: Int
    let canRate: Bool
    let onRate: (Bool) -> Void
    let onOpen: (TicketArtifact) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let e = evidence {
                TicketBlock(title: "Evidence", count: [e.revision.map { "pack \($0)" }, e.published ? "published" : nil].compactMap { $0 }.joined(separator: " · ")) {
                    VStack(alignment: .leading, spacing: 10) {
                        TicketText(e.summary)
                        if let note = e.note { TicketNote(note) }
                        if !e.scenarios.isEmpty { VStack(spacing: 0) { ForEach(Array(e.scenarios.enumerated()), id: \.offset) { _, s in TicketRow(title: s.text, end: s.test) { TicketMark(ok: s.result == "pass" ? true : s.result == "fail" ? false : nil) } } } }
                        if let how = e.howToVerify { InspectorFactRow(label: "How to check") { Text(how).fixedSize(horizontal: false, vertical: true) } }
                        if let risk = e.risk, risk != "none" { InspectorFactRow(label: "Risk") { Text(risk.sentence) } }
                        if !e.outOfMap.isEmpty { InspectorFactRow(label: "Outside the plan") { Text(e.outOfMap.joined(separator: ", ")).foregroundStyle(InspectorInk.approval).fixedSize(horizontal: false, vertical: true) } }
                        HStack(spacing: 6) {
                            Text("Was it useful?").font(.system(size: 12)).foregroundStyle(.secondary)
                            Button { onRate(true) } label: { HStack(spacing: 5) { Text("Yes"); InspectorKeycap(keys: "y") } }.buttonStyle(InspectorButtonStyle(tone: .grey, height: 24)).disabled(!canRate)
                            Button { onRate(false) } label: { HStack(spacing: 5) { Text("No…"); InspectorKeycap(keys: "n") } }.buttonStyle(InspectorButtonStyle(tone: .grey, height: 24)).disabled(!canRate)
                        }
                    }
                }
            }
            if !artifacts.isEmpty {
                TicketBlock(title: "Files", count: "\(artifacts.count)") {
                    VStack(spacing: 0) {
                        ForEach(Array(artifacts.enumerated()), id: \.element.id) { i, a in
                            Button { onOpen(a) } label: { TicketRow(title: a.label.isEmpty ? a.name ?? a.kind : a.label, detail: a.name, end: a.kind, on: i == row) { Image(systemName: Self.symbol(a.kind)).font(.system(size: 11.5)).foregroundStyle(.secondary) } }.buttonStyle(.plain)
                        }
                    }
                }
            }
            if evidence == nil, artifacts.isEmpty { TicketNote("No evidence yet: Verify makes it.") }
        }
    }

    nonisolated static func symbol(_ kind: String) -> String {
        switch kind {
        case "screenshot", "cover": "photo"
        case "video": "play.rectangle"
        case "har": "network"
        default: "doc.text"
        }
    }
}

struct TicketDesignView: View {
    let page: DesignPage
    let row: Int
    let canWaive: Bool
    let onWaive: (DesignPage.Finding, TicketWaiver.Kind) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if page.frames.isEmpty { TicketNote("No frames were compared.") }
            ForEach(Array(page.frames.enumerated()), id: \.element.id) { i, frame in
                VStack(alignment: .leading, spacing: 6) {
                    TicketRow(title: frame.title, detail: frame.verdict, on: i == row) { Image(systemName: "rectangle.on.rectangle").font(.system(size: 11.5)).foregroundStyle(.secondary) }
                    ForEach(frame.findings) { finding($0) }
                }
            }
            if !page.other.isEmpty { TicketBlock(title: "Not in a frame") { VStack(alignment: .leading, spacing: 6) { ForEach(page.other) { finding($0) } } } }
        }
    }

    private func finding(_ f: DesignPage.Finding) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                InspectorPill(text: ResultPage.label(f.severity).uppercased(), fill: Color.primary.opacity(0.06), ink: f.severity == "blocker" ? InspectorInk.removed : .secondary)
                Text(f.title).font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if let settled = f.settled { Text(settled).font(.system(size: 11)).foregroundStyle(.secondary) } else if page.isOpen {
                    Button("Accept…") { onWaive(f, .accepted) }.buttonStyle(InspectorButtonStyle(tone: .grey, height: 22, size: 11)).disabled(!canWaive)
                    Button("Not a difference…") { onWaive(f, .notADifference) }.buttonStyle(InspectorButtonStyle(tone: .grey, height: 22, size: 11)).disabled(!canWaive)
                }
            }
            if f.expected != nil || f.actual != nil { Text([f.expected.map { "expected \($0)" }, f.actual.map { "built \($0)" }].compactMap { $0 }.joined(separator: " · ")).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary) }
        }
        .padding(.leading, 24)
    }
}

/// The machine's times, as the window says them.
enum TicketWhen {
    static func ago(_ iso: String, now: Date = Date()) -> String { MachineBoardMap.date(iso).map { BoardLogic.ago($0, now: now) } ?? "" }
    static func took(_ from: String?, _ to: String?, now: Date = Date()) -> String? {
        guard let start = MachineBoardMap.date(from) else { return nil }
        return Inbox.span((MachineBoardMap.date(to) ?? now).timeIntervalSince(start))
    }
}
