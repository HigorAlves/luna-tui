import LunaMachine
import LunaDesign
import SwiftUI
import BuddyEngine

/// The words of the Plan tab after approval, pure.
enum TicketPlanWords {
    /// "~25 lines · needs step 1".
    nonisolated static func stepMeta(lines: Int?, needs: [Int]) -> String? {
        let needs = needs.isEmpty ? nil : "needs step\(needs.count == 1 ? "" : "s") " + needs.map(String.init).joined(separator: ", ")
        let line = [lines.map { "~\($0) lines" }, needs].compactMap { $0 }.joined(separator: " · ")
        return line.isEmpty ? nil : line
    }

    nonisolated static func groups(count: Int, largest: Int) -> String { "\(count) independent group\(count == 1 ? "" : "s"), largest \(largest)" }

    nonisolated static func triageHead(_ r: TicketCard.Record) -> String {
        let who = r.decidedByPerson ? "corrected by a person (\(r.editedFields.isEmpty ? "record" : r.editedFields.joined(separator: ", ")))" : "decided by the machine"
        return "Triage record v\(r.version ?? 1) · \(who)"
    }

    /// "P2 · who 2, what 2, impact 1, time 1, demand 3".
    nonisolated static func priority(_ r: TicketCard.Record) -> String? {
        guard let p = r.priority else { return nil }
        return r.priorityScores.isEmpty ? p : "\(p) · " + r.priorityScores.map { "\($0.label) \($0.value)" }.joined(separator: ", ")
    }

    /// "22 Oct 09:55": a 24-hour clock whatever the locale.
    nonisolated static func when(_ iso: String?, in zone: TimeZone = .current) -> String? {
        guard let iso, let date = TaskTimes.date(iso) else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = zone
        f.dateFormat = "d MMM HH:mm"
        return f.string(from: date)
    }

    /// "Low", "Medium", "High" and where the risk meter's mark sits on its bar (0 to 1).
    nonisolated static func risk(_ level: String) -> (words: String, mark: Double) {
        switch level.lowercased() {
        case "low": ("Low", 0.12)
        case "high": ("High", 0.88)
        default: ("Medium", 0.5)
        }
    }

    /// What a check of the machine said, in words.
    nonisolated static func verdict(_ verdict: String) -> String {
        switch verdict {
        case "proceed": "Clear"
        case "flag": "Flagged"
        case "ask": "Unsure"
        default: verdict.sentence
        }
    }

    nonisolated static func stale(_ behind: Int) -> String {
        "Stale: the graph is \(behind > 0 ? String(behind) : "many") commits behind the default branch; treat the map as a lead"
    }
}

/// What a plan that isn't a plan says: the reply it would post, why it archives, the split.
struct TicketPlanOutcome: View {
    let page: PlanPage

    var body: some View {
        if let reply = page.reply { TicketBlock(title: "The reply it would post") { TicketText(reply).inspectorCard() } }
        if let reason = page.archiveReason { TicketBlock(title: "Why archive it") { TicketNote(reason.replacingOccurrences(of: "_", with: " ").sentence) } }
        if !page.children.isEmpty {
            TicketBlock(title: "Split into", count: "\(page.children.count)") {
                VStack(spacing: 0) {
                    ForEach(Array(page.children.enumerated()), id: \.offset) { i, child in
                        TicketRow(title: child.repo.map { "\($0): \(child.title)" } ?? child.title, detail: child.criteria.isEmpty ? nil : child.criteria.joined(separator: "\n"), end: child.lines.map { "~\($0) lines" }) {
                            Text("\(i + 1)").font(.system(size: 11)).foregroundStyle(.tertiary)
                        }
                    }
                }
            }
        }
    }
}

/// The plan, laid out the same on Review (at its gate) and on Plan (once answered): the brief and its guardrails, the criteria, the steps
/// in full and the plan's history; beside them (below, when narrow) the code map, risk and approvals, and the triage record. Read-only,
/// from the latest plan gate whatever its decision. At the gate it adds what you decide on: what to look at first, each criterion's
/// scenarios, and the machine's checks.
struct TicketPlanView: View {
    let page: PlanPage
    let record: TicketCard.Record?
    /// At its gate.
    var review = false
    /// The wide window: the facts are a column beside the plan; else they follow it.
    var wide = false

    var body: some View {
        if wide {
            HStack(alignment: .top, spacing: TaskPageLayout.gutter) {
                main.frame(maxWidth: .infinity, alignment: .topLeading)
                facts.frame(width: 300, alignment: .topLeading)
            }
        } else {
            VStack(alignment: .leading, spacing: 18) { main; facts }
        }
    }

    // MARK: Main

    private var main: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let line = TicketHints.commentsSince(page.commentsSince) { Label(line, systemImage: "text.bubble").font(.system(size: 12)).foregroundStyle(.secondary) }
            if review { flags }
            TicketPlanOutcome(page: page)
            guardrails
            if !page.criteria.isEmpty {
                TicketBlock(title: "Acceptance criteria", count: "\(page.criteria.count)") {
                    VStack(alignment: .leading, spacing: review ? 8 : 6) { ForEach(page.criteria) { criterion($0) } }
                }
            }
            if !page.steps.isEmpty {
                TicketBlock(title: "Steps", count: "\(page.steps.count)") {
                    VStack(alignment: .leading, spacing: 8) {
                        if let groups = page.groups { TicketNote(TicketPlanWords.groups(count: groups.count, largest: groups.largest)) }
                        VStack(spacing: 0) { ForEach(Array(page.steps.enumerated()), id: \.offset) { i, step in stepRow(i, step) } }
                    }
                }
            }
            history
        }
    }

    @ViewBuilder private var flags: some View {
        if !page.flags.isEmpty {
            TicketBlock(title: "Look at first", count: "\(page.flags.count)") {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(page.flags, id: \.self) { flag in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: "flag.fill").font(.system(size: 10)).foregroundStyle(InspectorInk.approval)
                            Text(flag).font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .inspectorCard()
            }
        }
    }

    private func criterion(_ c: PlanPage.Criterion) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(c.id).font(.system(size: 11, design: .monospaced)).foregroundStyle(.tertiary).frame(width: 26, alignment: .leading)
                Text(c.text).font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true)
            }
            if review {
                ForEach(c.scenarios) { s in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        InspectorPill(text: [s.kind, s.layer].compactMap { $0 }.joined(separator: " · "), fill: Color.primary.opacity(0.05), ink: .secondary, weight: .regular)
                        Text(s.title).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.leading, 34)
                }
                if page.gaps.contains(where: { $0.id == c.id }) {
                    Text("No scenario proves it").font(.system(size: 11.5)).foregroundStyle(InspectorInk.approval).padding(.leading, 34)
                }
            }
        }
    }

    @ViewBuilder private var guardrails: some View {
        let any = page.brief != nil || page.rollback != nil || !page.outOfScope.isEmpty || page.migration != nil || !page.assumptions.isEmpty
        if any {
            TicketBlock(title: "Brief & guardrails") {
                VStack(alignment: .leading, spacing: 12) {
                    if let brief = page.brief { TicketText(brief) }
                    if let rollback = page.rollback { labelled("Rollback") { TicketText(rollback) } }
                    list("Out of scope", page.outOfScope)
                    if let migration = page.migration { labelled("Migration") { TicketText(migration) } }
                    list("Assumptions", page.assumptions)
                }
            }
        }
    }

    private func labelled<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            content()
        }
    }

    @ViewBuilder private func list(_ title: String, _ lines: [String]) -> some View {
        if !lines.isEmpty {
            labelled(title) {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { Text("· \($0.element)").font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true) }
                }
            }
        }
    }

    private func stepRow(_ i: Int, _ step: PlanPage.Step) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text("\(i + 1)").font(.system(size: 11)).foregroundStyle(.tertiary).monospacedDigit().frame(width: 18, alignment: .leading)
            VStack(alignment: .leading, spacing: 3) {
                Text(step.text).font(.system(size: 12.5, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                if !step.files.isEmpty { Text(step.files.joined(separator: " · ")).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                if !step.newFiles.isEmpty { Text("new · " + step.newFiles.joined(separator: " · ")).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                if !step.doneWhen.isEmpty {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Done when").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                        ForEach(Array(step.doneWhen.enumerated()), id: \.offset) { Text("· \($0.element)").font(.system(size: 12)).fixedSize(horizontal: false, vertical: true) }
                    }
                }
                if let meta = TicketPlanWords.stepMeta(lines: step.lines, needs: step.needs) { Text(meta).font(.system(size: 11)).foregroundStyle(.secondary) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
    }

    @ViewBuilder private var history: some View {
        if !page.historyEntries.isEmpty {
            let plans = Set(page.historyEntries.map(\.plan)).count
            TicketBlock(title: "Plan history", count: "\(page.historyEntries.count)") {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(page.historyEntries.enumerated()), id: \.offset) { i, entry in
                        if plans > 1, i == 0 || page.historyEntries[i - 1].plan != entry.plan {
                            Text("Plan v\(entry.plan)").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).padding(.top, i == 0 ? 0 : 6)
                        }
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(TicketPlanWords.when(entry.at) ?? "").font(.system(size: 11)).foregroundStyle(.tertiary).monospacedDigit().frame(width: 84, alignment: .leading)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.text.sentence).font(.system(size: 12.5)).foregroundStyle(entry.text.hasPrefix("sent back") || entry.text == "rejected" ? InspectorInk.removed : Color.primary)
                                if let reason = entry.reason { Text(reason).font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: Facts

    private var facts: some View {
        VStack(alignment: .leading, spacing: 18) {
            codeMap
            risk
            if review { checks }
            triage
        }
    }

    @ViewBuilder private var checks: some View {
        if !page.checks.isEmpty {
            TicketBlock(title: "Checks") {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(page.checks, id: \.name) { check in
                        InspectorFactRow(label: check.name.sentence) {
                            Text(TicketPlanWords.verdict(check.verdict)).foregroundStyle(check.isFlagged ? InspectorInk.approval : .primary)
                        }
                    }
                }
                .inspectorCard()
            }
        }
    }

    private var codeMap: some View {
        TicketBlock(title: "Code map") {
            if let map = page.codeMap {
                VStack(alignment: .leading, spacing: 2) {
                    if !map.components.isEmpty { InspectorFactRow(label: "Components") { Text(map.components.joined(separator: ", ")).fixedSize(horizontal: false, vertical: true) } }
                    ForEach(map.byRole, id: \.role) { group in
                        InspectorFactRow(label: group.role.sentence) {
                            VStack(alignment: .leading, spacing: 1) {
                                ForEach(group.paths, id: \.self) { Text($0).font(.system(size: 11, design: .monospaced)).fixedSize(horizontal: false, vertical: true) }
                            }
                        }
                    }
                    if !map.entryPoints.isEmpty { InspectorFactRow(label: "Entry") { Text(map.entryPoints.joined(separator: ", ")).fixedSize(horizontal: false, vertical: true) } }
                    InspectorFactRow(label: "Owners") { Text(map.owners.isEmpty ? "None found" : map.owners.joined(separator: ", ")).fixedSize(horizontal: false, vertical: true) }
                    if let confidence = map.confidence { InspectorFactRow(label: "Confidence") { Text(confidence) } }
                    if let note = map.note { Text(note).font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.top, 4) }
                    if let behind = map.stale { Text(TicketPlanWords.stale(behind)).font(.system(size: 11.5)).foregroundStyle(InspectorInk.approval).fixedSize(horizontal: false, vertical: true).padding(.top, 4) }
                }
                .inspectorCard()
            } else {
                TicketNote("No code map: " + (page.mapNote ?? "the plan was written without one"))
            }
        }
    }

    @ViewBuilder private var risk: some View {
        let approvers = page.approvers
        if page.riskLevel != nil || page.lane != nil || approvers.rule != nil || !approvers.names.isEmpty || page.council != nil {
            TicketBlock(title: "Risk & approvals") {
                VStack(alignment: .leading, spacing: 2) {
                    if let level = page.riskLevel { RiskMeter(level: level).padding(.bottom, 6) }
                    ForEach(page.riskScores, id: \.label) { s in InspectorFactRow(label: s.label) { Text(s.value) } }
                    if let lane = page.lane { InspectorFactRow(label: "Lane") { Text([lane, page.laneNote].compactMap { $0 }.joined(separator: " · ")).fixedSize(horizontal: false, vertical: true) } }
                    if let rule = approvers.rule { InspectorFactRow(label: "Approval") { Text(rule).fixedSize(horizontal: false, vertical: true) } }
                    if !approvers.names.isEmpty { InspectorFactRow(label: "Approved by") { Text(approvers.names.joined(separator: ", ")) } }
                    if let council = page.council { InspectorFactRow(label: "Council") { Text(council.sentence) } }
                }
                .inspectorCard()
            }
        }
    }

    @ViewBuilder private var triage: some View {
        if let r = record {
            TicketBlock(title: "Triage record") {
                VStack(alignment: .leading, spacing: 2) {
                    Text(TicketPlanWords.triageHead(r)).font(.system(size: 11.5)).foregroundStyle(.secondary).padding(.bottom, 4)
                    if let summary = r.summary, !summary.isEmpty { Text(summary).font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true).padding(.bottom, 4) }
                    InspectorFactRow(label: "Kind") { Text(r.kind.sentence) }
                    if let type = r.typeOfWork { InspectorFactRow(label: "Type") { Text(type.sentence) } }
                    InspectorFactRow(label: "Size") { Text(r.size.uppercased()) }
                    if let priority = TicketPlanWords.priority(r) { InspectorFactRow(label: "Priority") { Text(priority).fixedSize(horizontal: false, vertical: true) } }
                    if let risk = r.riskPrelim { InspectorFactRow(label: "Risk") { Text(risk.sentence) } }
                }
                .inspectorCard()
            }
        }
    }
}

/// The Tests tab as luna-tui draws it: "N cases over M criteria · verifying x/y", the scenarios under the criterion each proves, each with
/// what verifying said. Read-only.
struct TicketCasesView: View {
    let page: TestsPage

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(page.summary).font(.system(size: 12)).foregroundStyle(.secondary)
            ForEach(page.groups) { group in
                TicketBlock(title: group.criterionId.map { "\($0) · \(group.text)" } ?? group.text, count: "\(group.cases.count) case\(group.cases.count == 1 ? "" : "s")") {
                    VStack(spacing: 0) {
                        ForEach(group.cases) { c in
                            TicketRow(title: c.title, detail: c.approach.isEmpty ? nil : c.approach, end: c.tag.isEmpty ? nil : c.tag) {
                                TicketMark(ok: c.verdict == .pass ? true : c.verdict == .fail ? false : nil)
                            }
                        }
                    }
                }
            }
        }
    }
}

/// The plan's risk as a meter: the level in words over a green-to-red bar with a mark at its place.
struct RiskMeter: View {
    let level: String

    var body: some View {
        let r = TicketPlanWords.risk(level)
        VStack(alignment: .leading, spacing: 6) {
            Text(r.words).font(.system(size: 22, weight: .bold))
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    LinearGradient(colors: [Color(hex: BotState.finished.hex), Color(hex: BotState.approval.hex), Color(hex: BotState.error.hex)],
                                   startPoint: .leading, endPoint: .trailing).frame(height: 5).clipShape(Capsule()).opacity(0.7)
                    Rectangle().fill(Color.primary).frame(width: 2, height: 11).offset(x: g.size.width * r.mark - 1)
                }
            }
            .frame(height: 11)
            .accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Risk: \(r.words)")
    }
}
