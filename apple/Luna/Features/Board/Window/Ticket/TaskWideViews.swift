import LunaMachine
import LunaDesign
import SwiftUI
import BuddyEngine

// The workspace's views on a wide window, as the wide mock draws them: Tests, Engines, Evidence and Result, each from the machine's
// typed answers. What isn't there is a quiet line, never a blank panel.

/// A titled card: a 11 pt label over its content, on the window's raised ground.
struct WideCard<Content: View>: View {
    let title: String?
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title { Text(title.uppercased()).font(.system(size: 10.5, weight: .semibold)).tracking(0.6).foregroundStyle(.secondary) }
            content()
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(WindowChrome.raised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.07)))
    }
}

/// A big number over what it counts.
struct WideStat: View {
    let value: String
    let label: String
    var ink: Color = .primary

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.system(size: 22, weight: .bold)).monospacedDigit().foregroundStyle(ink)
            Text(label).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
        }
        .padding(12).frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

private struct WidePill: View {
    let text: String
    let tone: Tone
    enum Tone { case good, warn, bad, plain }
    var body: some View {
        let ink: Color = switch tone { case .good: InspectorInk.added; case .warn: InspectorInk.approval; case .bad: InspectorInk.removed; case .plain: .secondary }
        Text(text).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(ink).padding(.horizontal, 7).padding(.vertical, 1.5)
            .background(ink.opacity(0.14), in: Capsule()).fixedSize()
    }
}

// MARK: - Tests

struct TaskTestsWide: View {
    let tests: TaskTests
    /// The plan's own scenarios are drawn above instead (`TicketCasesView`).
    var scenarios = true

    /// "9 / 9" per layer, for the layers the cases name.
    nonisolated static func layers(_ tests: TaskTests) -> [(layer: String, pass: Int, total: Int)] {
        let names = tests.cases.compactMap(\.layer)
        return Array(NSOrderedSet(array: names)).compactMap { $0 as? String }.map { layer in
            let all = tests.cases.filter { $0.layer == layer }
            return (layer, all.count { $0.verdict == .pass }, all.count)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                ForEach(Self.layers(tests), id: \.layer) { l in WideStat(value: "\(l.pass) / \(l.total)", label: "\(l.layer) pass", ink: l.pass == l.total ? .primary : InspectorInk.removed) }
                if let c = tests.coverage, c.added > 0 { WideStat(value: "\(Int((Double(c.covered) / Double(c.added) * 100).rounded()))%", label: "patch coverage · \(c.added) added lines") }
                if let m = tests.mutation { WideStat(value: m.score.formatted(.number.precision(.fractionLength(0...1)).locale(Locale(identifier: "en_US"))), label: m.min.map { "mutation score · needs \(Int($0))" } ?? "mutation score") }
            }
            if scenarios { WideCard(title: "Scenarios · \(TaskTestsView.count(tests))") {
                VStack(spacing: 0) {
                    ForEach(tests.cases) { c in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            TicketMark(ok: c.verdict == .pass ? true : c.verdict == .fail ? false : nil)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(c.title).font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true)
                                if let criterion = c.criterion { Text(criterion).font(.system(size: 11)).foregroundStyle(.secondary) }
                            }
                            Spacer(minLength: 8)
                            if !c.artifacts.isEmpty { Text("\(c.artifacts.count) file\(c.artifacts.count == 1 ? "" : "s")").font(.system(size: 11)).foregroundStyle(.secondary) }
                            if let layer = c.layer { Text(layer).font(.system(size: 11)).foregroundStyle(.secondary) }
                            WidePill(text: c.verdict == .pass ? "pass" : c.verdict == .fail ? "fail" : "not run", tone: c.verdict == .pass ? .good : c.verdict == .fail ? .bad : .plain)
                        }
                        .padding(.vertical, 7)
                    }
                }
            } }
        }
    }
}

// MARK: - Engines

struct TaskEnginesWide: View {
    let uses: [TaskEngineUse]
    let page: EnginesPage
    let runs: [TicketRun]
    let packs: [TicketPack]
    let spent: Double?
    let ceiling: Double?
    let onPick: (EnginesPage.Row) -> Void

    /// Tokens in and out of a pack's runs: the runs of the states it covers.
    nonisolated static func tokens(of pack: String, runs: [TicketRun], packs: [TicketPack]) -> (input: Int, output: Int)? {
        let states = Set(packs.first { $0.id == pack }?.states ?? [])
        let all = runs.filter { states.contains($0.stage) }.compactMap(\.tokens)
        return all.isEmpty ? nil : (all.reduce(0) { $0 + $1.input }, all.reduce(0) { $0 + $1.output })
    }

    nonisolated static func short(_ n: Int) -> String { n >= 1000 ? "\(n / 1000)k" : "\(n)" }

    var body: some View {
        if uses.isEmpty { TicketNote("Nothing ran yet, so no engine has been used.") } else {
            VStack(spacing: 14) {
                WideCard(title: "Engines by stage") {
                    VStack(spacing: 0) {
                        HStack(spacing: 10) {
                            Text("Stage").frame(width: 90, alignment: .leading)
                            Text("Engine that ran").frame(maxWidth: .infinity, alignment: .leading)
                            Text("Effort").frame(width: 70, alignment: .leading)
                            Text("Runs").frame(width: 40, alignment: .leading)
                            Text("Cost").frame(width: 170, alignment: .leading)
                            Text("Tokens in / out").frame(width: 110, alignment: .leading)
                            Text("Override").frame(width: 90, alignment: .leading)
                        }
                        .font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.secondary).padding(.bottom, 6)
                        ForEach(uses) { use in
                            Divider().opacity(0.5)
                            row(use).padding(.vertical, 8)
                        }
                    }
                }
                WideCard(title: nil) {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(TaskRunWords.spend(spent, nil) ?? "$0.00").font(.system(size: 22, weight: .bold)).monospacedDigit()
                        if let ceiling { Text("of $\(ceiling.formatted(.number.precision(.fractionLength(0...2)).locale(Locale(identifier: "en_US")))) ticket ceiling").font(.system(size: 12)).foregroundStyle(.secondary) }
                        if let spent, let ceiling, ceiling > 0 {
                            Capsule().fill(Color.primary.opacity(0.08)).frame(height: 6).overlay(alignment: .leading) { GeometryReader { g in Capsule().fill(Color(hex: BotState.working.hex)).frame(width: g.size.width * min(1, spent / ceiling)) } }
                        }
                    }
                }
            }
        }
    }

    private func row(_ use: TaskEngineUse) -> some View {
        let picker = page.rows.first { $0.pack == use.pack }
        let engine = use.ranOn.flatMap { TaskRunWords.engineName($0) }
        let total = max(uses.reduce(0) { $0 + $1.costUsd }, 0.0001)
        return HStack(spacing: 10) {
            Text(use.stage.isEmpty ? use.pack : use.stage).font(.system(size: 12.5, weight: .semibold)).frame(width: 90, alignment: .leading)
            HStack(spacing: 6) {
                if let id = use.ranOn, let mark = HarnessEngine(rawValue: String(id.split(separator: ":").first ?? "")) { HarnessMark(engine: mark, size: 14) }
                Text(TaskRunWords.model(use.modelId) ?? engine ?? "Not run").font(.system(size: 12.5))
            }.frame(maxWidth: .infinity, alignment: .leading)
            Text(use.effort?.capitalized ?? "—").font(.system(size: 12)).frame(width: 70, alignment: .leading)
            Text("\(use.runs)").font(.system(size: 12)).monospacedDigit().frame(width: 40, alignment: .leading)
            HStack(spacing: 8) {
                Capsule().fill(Color.primary.opacity(0.08)).frame(height: 4).overlay(alignment: .leading) { GeometryReader { g in Capsule().fill(Color(hex: BotState.working.hex)).frame(width: g.size.width * use.costUsd / total) } }
                Text("$" + String(format: "%.2f", use.costUsd)).font(.system(size: 12)).monospacedDigit()
            }.frame(width: 170, alignment: .leading)
            Text(Self.tokens(of: use.pack, runs: runs, packs: packs).map { "\(Self.short($0.input)) / \(Self.short($0.output))" } ?? "—").font(.system(size: 12)).monospacedDigit().foregroundStyle(.secondary).frame(width: 110, alignment: .leading)
            Group {
                if let picker { Button { onPick(picker) } label: { (Text(use.chosen.map { TaskRunWords.engineName($0) ?? $0 } ?? "Default") + Text(" ▾")).lineLimit(1) }
                    .buttonStyle(InspectorButtonStyle(tone: .grey, height: 24)).disabled(picker.isFixed).help(picker.isFixed ? "Its stage started: its engine can't change" : "Pick this stage's engine (E)") }
                else { Text("—").foregroundStyle(.secondary) }
            }.frame(width: 90, alignment: .leading)
        }
    }
}

// MARK: - Evidence and Result

struct TaskEvidenceWide: View {
    let evidence: TicketEvidence?
    let artifacts: [TicketArtifact]
    let summary: EvidenceSummary?
    let canRate: Bool
    let onRate: (Bool) -> Void
    let onOpen: (TicketArtifact) -> Void
    @State private var picked = 0

    /// The six headline numbers of a pack: scenarios that pass, that don't, findings, fixes, media, revision.
    nonisolated static func numbers(_ e: TicketEvidence) -> [(String, String)] {
        [("\(e.scenarios.count { $0.result == "pass" })", "scenarios pass"), ("\(e.scenarios.count { $0.result != "pass" })", "not passing"), ("\(e.findingsDetail.count)", "findings"),
         ("\(e.fixes.count)", "fixes after review"), ("\(e.media.count)", "media in the pack"), (e.revision.map { "r\($0)" } ?? "—", "pack revision")]
    }

    var body: some View {
        if let e = evidence {
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 10) {
                    let media = e.media
                    RoundedRectangle(cornerRadius: 10, style: .continuous).fill(InspectorInk.terminal).aspectRatio(16 / 10, contentMode: .fit)
                        .overlay {
                            VStack(spacing: 6) {
                                Image(systemName: Self.symbol(media.indices.contains(picked) ? media[picked].kind : "")).font(.system(size: 28)).foregroundStyle(InspectorInk.terminalDim)
                                Text(media.indices.contains(picked) ? media[picked].label : "No media in this pack").font(.system(size: 12)).foregroundStyle(InspectorInk.terminalText)
                            }
                        }
                        .overlay(alignment: .topLeading) { if let n = Optional(e.summary), !n.isEmpty { Text(e.summary).font(.system(size: 11)).foregroundStyle(InspectorInk.terminalDim).lineLimit(2).padding(10) } }
                    HStack(spacing: 8) {
                        ForEach(Array(media.enumerated()), id: \.offset) { i, m in
                            Button { picked = i } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Image(systemName: Self.symbol(m.kind)).font(.system(size: 14)).foregroundStyle(.secondary)
                                    Text(m.label).font(.system(size: 11, weight: .semibold)).lineLimit(1)
                                    Text(m.kind).font(.system(size: 10)).foregroundStyle(.secondary)
                                }
                                .padding(8).frame(width: 130, alignment: .leading)
                                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(i == picked ? SettingsTheme.accent : .clear, lineWidth: 1.5))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    if !artifacts.isEmpty {
                        HStack { ForEach(artifacts) { a in Button { onOpen(a) } label: { Text(a.label.isEmpty ? (a.name ?? a.kind) : a.label) }.buttonStyle(InspectorButtonStyle(tone: .grey, height: 24)) } }
                    }
                }
                .frame(maxWidth: .infinity)
                VStack(alignment: .leading, spacing: 12) {
                    Text("WHAT THE PACK PROVES").font(.system(size: 10.5, weight: .semibold)).tracking(0.6).foregroundStyle(.secondary)
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                        ForEach(Array(Self.numbers(e).enumerated()), id: \.offset) { _, n in WideStat(value: n.0, label: n.1) }
                    }
                    Text("SCENARIOS").font(.system(size: 10.5, weight: .semibold)).tracking(0.6).foregroundStyle(.secondary).padding(.top, 4)
                    ForEach(Array(e.scenarios.enumerated()), id: \.offset) { _, s in
                        HStack(spacing: 8) { TicketMark(ok: s.result == "pass" ? true : s.result == "fail" ? false : nil); Text(s.text).font(.system(size: 12)); Spacer(minLength: 4); WidePill(text: s.result, tone: s.result == "pass" ? .good : s.result == "fail" ? .bad : .warn) }
                    }
                    HStack(spacing: 8) {
                        Button { onRate(true) } label: { HStack(spacing: 6) { Text("Looks right"); InspectorKeycap(keys: "y", onAccent: true) } }.buttonStyle(InspectorButtonStyle(tone: .primary, height: 28)).disabled(!canRate)
                        Button { onRate(false) } label: { HStack(spacing: 6) { Text("Needs changes…"); InspectorKeycap(keys: "n") } }.buttonStyle(InspectorButtonStyle(tone: .grey, height: 28)).disabled(!canRate)
                    }
                    if summary?.seen == true { Text("You rated this pack.").font(.system(size: 11)).foregroundStyle(.secondary) }
                }
                .frame(width: 420)
            }
        } else {
            TicketNote("No evidence pack yet: it is made once the change is verified.")
        }
    }

    nonisolated static func symbol(_ kind: String) -> String {
        switch kind { case "video": "play.rectangle"; case "screenshot", "image": "photo"; case "report": "doc.text"; default: "paperclip" }
    }
}

struct TaskResultWide: View {
    let what: String?
    let why: String?
    let files: [TicketDiff.File]
    let pr: TaskPrRead?
    let local: TaskPr?
    /// The review's line comments by file, and the click that jumps to a file's.
    var findings: [String: Int] = [:]
    var onFindings: (String) -> Void = { _ in }

    /// The widest file's changes are the bars' full length.
    nonisolated static func share(_ file: TicketDiff.File, in files: [TicketDiff.File]) -> Double {
        let most = max(1, files.map { $0.added + $0.removed }.max() ?? 1)
        return Double(file.added + file.removed) / Double(most)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            WideCard(title: "What changed and why") {
                if let what { TicketText(what) } else { TicketNote("The pack hasn't said what changed yet.") }
                if let why { TicketNote(why) }
                if !files.isEmpty {
                    Text("FILES · +\(files.reduce(0) { $0 + $1.added }) −\(files.reduce(0) { $0 + $1.removed }) IN \(files.count)").font(.system(size: 10.5, weight: .semibold)).tracking(0.6).foregroundStyle(.secondary).padding(.top, 4)
                    ForEach(files) { f in
                        HStack(spacing: 10) {
                            Text(f.path).font(.system(size: 11.5, design: .monospaced)).lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
                            GeometryReader { g in
                                let w = g.size.width * Self.share(f, in: files), total = max(1, f.added + f.removed)
                                HStack(spacing: 0) {
                                    Rectangle().fill(Color(hex: BotState.finished.hex)).frame(width: w * Double(f.added) / Double(total))
                                    Rectangle().fill(Color(hex: BotState.error.hex)).frame(width: w * Double(f.removed) / Double(total))
                                }.frame(height: 4).clipShape(Capsule())
                            }.frame(width: 120, height: 4)
                            Text("+\(f.added) −\(f.removed)").font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary).frame(width: 70, alignment: .trailing)
                            if !findings.isEmpty {
                                // A file with none keeps the column, so the rows line up.
                                Group {
                                    if let n = findings[f.path] {
                                        Button("\(n) finding\(n == 1 ? "" : "s")") { onFindings(f.path) }.buttonStyle(.plain).foregroundStyle(InspectorInk.working).help("Jump to its findings")
                                    } else { Text("") }
                                }
                                .font(.system(size: 11, weight: .medium)).frame(width: 70, alignment: .trailing)
                            }
                        }
                    }
                }
            }
            WideCard(title: (pr?.pr ?? local).map { "Pull request #\($0.number)" + ($0.state.map { " · \($0.rawValue)" } ?? "") } ?? "Pull request") {
                if let live = pr?.pr {
                    ForEach(TaskPRView.facts(live), id: \.0) { fact in
                        HStack { Text(fact.0).font(.system(size: 12)).foregroundStyle(.secondary).frame(width: 90, alignment: .leading); Text(fact.1).font(.system(size: 12)) }
                    }
                } else { TicketNote(local == nil ? "No pull request yet." : "Its checks are read when you open PR.") }
            }
            .frame(width: 300)
        }
    }
}
