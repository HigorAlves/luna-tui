#if !APPSTORE
import Charts
import LunaMachine
import LunaDesign
import SwiftUI
import BuddyEngine

/// The drafts the machine wrote for you, by kind: what waits first.
struct ComplianceView: View {
    let window: MachineWindow

    var body: some View {
        let sections = window.complianceSections
        let all = window.ops.drafts.value ?? []
        MachineListFrame(window: window, part: window.ops.drafts, noun: "The drafts", isEmpty: sections.isEmpty && all.isEmpty,
                         empty: ("No draft here", "Change evidence, reviews, reports and release notes wait here before anything leaves the Harness.")) {
            MachineJobs(window: window, kinds: MachineJobForm.compliance)
            if !all.isEmpty { ComplianceOverview(window: window, drafts: all) }
            if sections.isEmpty, !all.isEmpty, window.query.isEmpty {
                OpsChartEmpty(title: "No draft is \(window.complianceFilter.rawValue.lowercased())", line: "Show all of them to see the rest.",
                              action: ("Show all", { window.complianceFilter = .all }))
            }
            ForEach(sections) { section in
                MachineSectionHeader(title: section.title, count: section.items.count)
                ForEach(section.items) { d in
                    MachineRow(window: window, id: d.id, title: d.title.isEmpty ? d.kindLabel : d.title,
                               facts: [d.repo.label, d.period, d.summary].compactMap { $0 }.filter { !$0.isEmpty },
                               warns: d.error.map { "failed: \($0)" }, dim: d.isSettled, leadWidth: 64) {
                        MachineTag(text: d.statusLabel, tone: ComplianceView.tone(d))
                    } trailing: {
                        if let age = window.age(d.updatedAt) { Text(age) }
                    }
                }
            }
        }
    }

    nonisolated static func tone(_ d: ComplianceDraft) -> BotState? {
        d.isWaiting ? .approval : d.status == "posted" ? .finished : d.status == "posting" ? .working : nil
    }
}

/// Where the drafts stand: three counts, one bar of every stage, what each kind holds, and a filter.
private struct ComplianceOverview: View {
    let window: MachineWindow
    let drafts: [ComplianceDraft]

    private static let stages: [ComplianceFilter] = [.waiting, .posting, .posted, .failed, .ignored]

    private func color(_ stage: ComplianceFilter) -> Color {
        switch stage {
        case .waiting: ChartPalette.warning
        case .posting: ChartPalette.accent
        case .posted: ChartPalette.good
        case .failed: ChartPalette.critical
        case .all, .ignored: ChartPalette.other
        }
    }

    var body: some View {
        let counts = ComplianceBoard.counts(drafts), kinds = ComplianceBoard.kinds(drafts)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                OpsTileView(tile: .init(id: "waiting", label: "Waiting on you", value: "\(counts[.waiting] ?? 0)", change: nil, risingIs: .bad, spark: [],
                                        needsYou: (counts[.waiting] ?? 0) > 0, note: "of \(drafts.count) drafts"))
                OpsTileView(tile: .init(id: "posted", label: "Posted", value: "\(counts[.posted] ?? 0)", change: nil, risingIs: .good, spark: [], note: "settled"))
                OpsTileView(tile: .init(id: "failed", label: "Failed", value: "\(counts[.failed] ?? 0)", change: nil, risingIs: .bad, spark: [], note: "last tap failed"))
            }
            MachineCardBox(title: "Where they stand", trailing: { Text("\(drafts.count) drafts") }) {
                Chart(Self.stages.filter { (counts[$0] ?? 0) > 0 }, id: \.self) { stage in
                    BarMark(x: .value("Drafts", counts[stage] ?? 0), y: .value("Drafts", "Drafts"), height: .fixed(22))
                        .foregroundStyle(by: .value("Stage", stage.rawValue))
                }
                .chartForegroundStyleScale(domain: Self.stages.map(\.rawValue), range: Self.stages.map(color))
                .chartLegend(.hidden).chartXAxis(.hidden).chartYAxis(.hidden)
                .frame(height: 26)
                .accessibilityLabel("Drafts by stage")
                .accessibilityValue(Self.stages.map { "\($0.rawValue) \(counts[$0] ?? 0)" }.joined(separator: ", "))
                LegendRow(items: Self.stages.filter { (counts[$0] ?? 0) > 0 }.map { ("\($0.rawValue) \(counts[$0] ?? 0)", color($0)) })
                if kinds.count > 1 {
                    Divider().padding(.vertical, 2)
                    ForEach(kinds) { kind in
                        HStack(spacing: 8) {
                            Text(kind.label).lineLimit(1).frame(width: 130, alignment: .leading)
                            GeometryReader { geo in
                                let most = Double(kinds.map(\.total).max() ?? 1)
                                ZStack(alignment: .leading) {
                                    Capsule().fill(ChartPalette.other.opacity(0.5)).frame(width: max(3, geo.size.width * Double(kind.total) / most))
                                    Capsule().fill(ChartPalette.warning).frame(width: kind.waiting == 0 ? 0 : max(3, geo.size.width * Double(kind.waiting) / most))
                                }
                            }
                            .frame(height: 7).accessibilityHidden(true)
                            Text(kind.waiting > 0 ? "\(kind.total) · \(kind.waiting) wait" : "\(kind.total)").monospacedDigit().foregroundStyle(.secondary)
                                .frame(width: 84, alignment: .trailing)
                        }
                        .font(.system(size: 11.5)).accessibilityElement(children: .combine)
                    }
                }
            }
            OpsFilterChips(filters: ComplianceFilter.allCases, counts: counts, selection: Binding(get: { window.complianceFilter }, set: { window.complianceFilter = $0 }))
        }
        .padding(.bottom, 10)
    }
}

struct ComplianceInspector: View {
    let window: MachineWindow
    let draft: ComplianceDraft
    @State private var showsOriginal = false
    @State private var position = ScrollPosition(edge: .top)

    var body: some View {
        MachineInspectorFrame(window: window, id: draft.id) {
            VStack(alignment: .leading, spacing: 4) {
                Text([draft.kindLabel, draft.repo.label, draft.period].compactMap { $0 }.joined(separator: " · ")).font(.system(size: 11.5)).foregroundStyle(.secondary)
                Text(draft.title).font(.system(size: 15, weight: .semibold)).lineSpacing(1).fixedSize(horizontal: false, vertical: true)
            }
        } cards: {
            if let error = draft.error {
                MachineCardBox(title: "The last tap failed") { Text(error).foregroundStyle(InspectorInk.removed).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
            }
            MachineCardBox(title: draft.isWaiting ? "Waits on you" : draft.statusLabel, trailing: { MachineTag(text: draft.statusLabel, tone: ComplianceView.tone(draft)) }) {
                ForEach(Array(draft.targets.enumerated()), id: \.offset) { i, target in MachineFact(i == 0 ? "Goes to" : "And to", target.label) }
                if draft.targets.isEmpty { MachineFact("Goes to", "Nowhere the Harness named") }
                if !draft.summary.isEmpty { MachineFact("Summary", draft.summary) }
                if draft.isWaiting { Text("Sent only when you approve it").font(.system(size: 11)).foregroundStyle(.secondary) }
            }
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(InspectorInk.state(.approval), lineWidth: draft.isWaiting ? 1.5 : 0))
            MachineCardBox(title: "The text", trailing: {
                if draft.original != nil {
                    ThemedSegments(segments: [ThemedSegment(id: false, label: "Yours"), ThemedSegment(id: true, label: "Original")], selection: $showsOriginal, raised: true)
                        .frame(width: 160)
                }
            }) {
                ScrollView {
                    MarkdownView(text: showsOriginal ? draft.original ?? draft.text : draft.text, baseSize: 12, tint: .primary, lineSpacing: 2, codeFill: Color.primary.opacity(0.07))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: 120, maxHeight: 340)
                .scrollPosition($position)
            }
            if !draft.history.isEmpty {
                MachineCardBox(title: "What happened to it") {
                    ForEach(Array(draft.history.enumerated()), id: \.offset) { _, step in
                        MachineFact(step.did.sentence, [step.from, window.age(step.at).map { "\($0) ago" }].compactMap { $0 }.joined(separator: " · "))
                    }
                }
            }
        }
        .onChange(of: window.scrolled) { was, now in
            offset = max(0, offset + CGFloat(now - was) * 18)
            position.scrollTo(y: offset)
        }
    }

    @State private var offset: CGFloat = 0
}

/// Minutes of work under way or just failed, above a list: what it is, how long, Stop.
struct MachineJobs: View {
    let window: MachineWindow
    let kinds: [MachineJob.Kind]

    var body: some View {
        ForEach(window.ops.jobs.filter { kinds.contains($0.kind) && (!$0.isOver || $0.state == .failed) }.prefix(4)) { job in
            HStack(spacing: 10) {
                if job.isOver {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(InspectorInk.approval).frame(width: 16)
                } else {
                    Circle().fill(InspectorInk.state(.working)).frame(width: 7, height: 7).frame(width: 16)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text([job.kind.title, job.about, job.repo?.label].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                    Text(job.problem ?? (job.state == .queued ? "Waits its turn" : "Working · started \(GitInbox.age(job.startedAt, now: window.now())) ago")).font(.system(size: 11))
                        .foregroundStyle(job.problem == nil ? Color.secondary : InspectorInk.removed).lineLimit(2)
                }
                Spacer(minLength: 8)
                if job.isOver {
                    InspectorIconButton(symbol: "xmark", help: "Put it away") { window.ops.dismiss(job) }
                } else {
                    Button("Stop") { Task { await window.ops.cancel(job) } }.buttonStyle(InspectorButtonStyle(tone: .grey, height: 24, size: 11.5))
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(SettingsTheme.tile, in: .rect(cornerRadius: 8, style: .continuous))
            .padding(.top, 6)
        }
    }
}
#endif
