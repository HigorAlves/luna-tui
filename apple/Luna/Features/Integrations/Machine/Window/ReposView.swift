#if !APPSTORE
import LunaMachine
import LunaDesign
import SwiftUI
import BuddyEngine

/// The repositories the machine knows, as cards: what needs you first, a filter with counts, what each one spent.
struct ReposView: View {
    let window: MachineWindow

    var body: some View {
        let rows = window.repoRows
        let all = window.ops.repos.value ?? []
        MachineListFrame(window: window, part: window.ops.repos, noun: "The repositories", isEmpty: all.isEmpty,
                         empty: ("No repository yet", "Clone one from Git, or put it where the Harness looks.")) {
            if !all.isEmpty {
                filters(all)
                spend(all).padding(.bottom, 10)
                if rows.isEmpty, window.query.isEmpty {
                    OpsChartEmpty(title: "No repository is \(window.repoFilter.rawValue.lowercased())", line: "Show all of them to see the rest.",
                                  action: ("Show all", { window.repoFilter = .all }))
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: 10, alignment: .top)], alignment: .leading, spacing: 10) {
                        ForEach(rows) { RepoCard(window: window, health: $0) }
                    }
                }
            }
        }
    }

    private func filters(_ all: [RepoHealth]) -> some View {
        OpsFilterChips(filters: RepoFilter.allCases, counts: RepoBoard.counts(all), selection: Binding(get: { window.repoFilter }, set: { window.repoFilter = $0 }))
            .padding(.bottom, 10)
    }

    /// What each repository spent in its week, longest first; nothing when no repository spent.
    @ViewBuilder private func spend(_ all: [RepoHealth]) -> some View {
        let spent = all.compactMap { h in h.activity.map { (name: h.repo.label, usd: $0.week.costUsd) } }.filter { $0.usd > 0 }.sorted { $0.usd > $1.usd }
        if let most = spent.first?.usd {
            MachineCardBox(title: "Spent by repository", trailing: { Text("7 days") }) {
                ForEach(spent, id: \.name) { item in
                    HStack(spacing: 8) {
                        Text(item.name).lineLimit(1).frame(width: 110, alignment: .leading)
                        GeometryReader { geo in
                            Capsule().fill(ChartPalette.accent).frame(width: max(3, geo.size.width * item.usd / most))
                        }
                        .frame(height: 8).accessibilityHidden(true)
                        Text(OpsNumbers.dollars(item.usd)).monospacedDigit().foregroundStyle(.secondary).frame(width: 64, alignment: .trailing)
                    }
                    .font(.system(size: 11.5))
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}

/// One repository: its status in words, its image, its last runs, its week.
struct RepoCard: View {
    let window: MachineWindow
    let health: RepoHealth

    var body: some View {
        let status = RepoBoard.status(health), on = window.pick == health.id, week = health.activity?.week
        Button { window.pick(health.id) } label: {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 8) {
                    Text(health.repo.label).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Spacer(minLength: 4)
                    if window.ops.proofs[health.id]?.isRunning == true { MachineTag(text: "Proving", tone: .working) }
                    MachineTag(text: Self.label(status), tone: Self.tone(status))
                }
                Text(health.imageLine(age: { window.age($0) })).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
                if let recent = health.activity?.recent, !recent.isEmpty { OpsRunStrip(outcomes: recent, markWidth: 6, markHeight: 12) }
                HStack(spacing: 12) {
                    fact(week.map { "\($0.runs)" } ?? OpsNumbers.none, "runs")
                    fact(OpsNumbers.percent(week?.firstPassRate), "first pass")
                    fact(OpsNumbers.dollars(week?.costUsd), "")
                    if let queued = health.activity?.queued, queued > 0 { fact("\(queued)", "queued") }
                }
                .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(12)
            .background(SettingsTheme.tile, in: .rect(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(on ? SettingsTheme.accent : status == .needsYou ? InspectorInk.approval : SettingsTheme.cardStroke, lineWidth: on || status == .needsYou ? 1.5 : 1))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .id(health.id)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func fact(_ value: String, _ unit: String) -> some View {
        HStack(spacing: 3) { Text(value).foregroundStyle(Color.primary).fontWeight(.semibold).monospacedDigit(); if !unit.isEmpty { Text(unit) } }
    }

    static func label(_ status: RepoActivity.Status) -> String {
        switch status {
        case .needsYou: "Needs you"
        case .failing: "Failing"
        case .idle: "Idle"
        case .ready, .unknown: "Ready"
        }
    }

    static func tone(_ status: RepoActivity.Status) -> BotState? {
        switch status {
        case .needsYou: .approval
        case .failing: .error
        case .ready, .unknown: .finished
        case .idle: nil
        }
    }
}

struct RepoInspector: View {
    let window: MachineWindow
    let health: RepoHealth

    var body: some View {
        MachineInspectorFrame(window: window, id: health.id) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Repository").font(.system(size: 11.5)).foregroundStyle(.secondary)
                Text(health.repo.label).font(.system(size: 15, weight: .semibold))
            }
        } cards: {
            RepoHealthCards(window: window, health: health)
            if let proof = window.ops.proofs[health.id] { ProofCard(proof: proof) }
        }
    }
}

/// A proof of luna.yaml: each check once, in a clone that is thrown away.
struct ProofCard: View {
    let proof: ConfigProof

    var body: some View {
        MachineCardBox(title: "luna.yaml", trailing: { MachineTag(text: proof.isRunning ? "Proving" : proof.state == .failed ? "Failed" : "Proved", tone: proof.isRunning ? .working : proof.state == .failed ? .error : .finished) }) {
            Text(proof.summary).foregroundStyle(GitInk.strong).fixedSize(horizontal: false, vertical: true)
            if let check = proof.check { ConfigLines(check: check) }
            ForEach(proof.checks) { check in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: check.ok ? "checkmark" : "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(check.ok ? InspectorInk.added : InspectorInk.removed)
                        .accessibilityLabel(check.ok ? "passed" : "failed")
                    Text(check.name)
                    Text(verbatim: check.cmd).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1)
                }
                if !check.ok, !check.tail.isEmpty {
                    Text(verbatim: check.tail).font(.system(size: 11, design: .monospaced)).foregroundStyle(InspectorInk.terminalText).textSelection(.enabled)
                        .lineLimit(12).frame(maxWidth: .infinity, alignment: .leading).padding(8).background(InspectorInk.terminal, in: .rect(cornerRadius: 8, style: .continuous))
                }
            }
            if let why = proof.appReason { MachineFact("The app", why, tone: .approval) }
            if !proof.refused.isEmpty { MachineFact("Refused", proof.refused.joined(separator: ", "), tone: .approval) }
            if !proof.suggestedAllow.isEmpty { MachineFact("To allow", proof.suggestedAllow.joined(separator: ", ")) }
        }
    }
}

struct ConfigLines: View {
    let check: ConfigCheck
    var body: some View {
        ForEach(check.lines) { line in
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: line.isProblem ? "xmark" : "exclamationmark.triangle").font(.system(size: 10, weight: .bold))
                    .foregroundStyle(line.isProblem ? InspectorInk.removed : InspectorInk.approval).accessibilityLabel(line.isProblem ? "problem" : "warning")
                Text(line.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            .font(.system(size: 11.5))
        }
    }
}
#endif
