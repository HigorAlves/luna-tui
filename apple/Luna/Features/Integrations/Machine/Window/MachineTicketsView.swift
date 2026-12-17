#if !APPSTORE
import LunaMachine
import LunaDesign
import SwiftUI
import BuddyEngine

/// The Ticket Machine: the tickets it holds, what waits on you first.
struct MachineTicketsView: View {
    let window: MachineWindow

    var body: some View {
        let sections = window.ticketSections
        MachineListFrame(window: window, part: window.ops.tickets, noun: "The tickets", isEmpty: sections.isEmpty,
                         empty: ("No ticket here", "The Harness reads the tickets of the projects it is set up for; each shows here once it did.")) {
            ForEach(sections) { section in
                MachineSectionHeader(title: section.title, count: section.items.count)
                ForEach(section.items) { t in
                    MachineRow(window: window, id: t.key, title: t.title.isEmpty ? t.keyLabel : t.title,
                               facts: [t.statusLabel, t.repo?.label, t.scored?.facts].compactMap { $0 }.filter { !$0.isEmpty },
                               warns: t.overdue.isEmpty ? nil : "late: \(t.overdue.joined(separator: ", "))", leadWidth: 92) {
                        Text(verbatim: t.keyLabel).font(.system(size: 11, design: .monospaced)).lineLimit(1).truncationMode(.head).foregroundStyle(GitInk.strong)
                    } trailing: {
                        HStack(spacing: 6) {
                            if !t.waiting.isEmpty { MachineTag(text: t.waiting.count == 1 ? "1 draft" : "\(t.waiting.count) drafts", tone: .approval) }
                            if t.cardId != nil { MachineTag(text: "On the board") }
                        }
                    }
                }
            }
        }
    }
}

struct MachineTicketInspector: View {
    let window: MachineWindow
    let ticket: OpsTicket

    var body: some View {
        MachineInspectorFrame(window: window, id: ticket.key) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(verbatim: ticket.keyLabel).font(.system(size: 11.5, design: .monospaced))
                    Text([ticket.statusLabel, ticket.repo?.label].compactMap { $0 }.joined(separator: " · "))
                    Spacer(minLength: 4)
                    if let link = ticket.link {
                        Button { if !HookServer.isTestHost { NSWorkspace.shared.open(link) } } label: {
                            HStack(spacing: 3) { Text("Open"); Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .semibold)) }
                                .foregroundStyle(SettingsTheme.accent)
                        }
                        .buttonStyle(.plain).help(link.absoluteString)
                    }
                }
                .font(.system(size: 11.5)).foregroundStyle(.secondary)
                Text(ticket.title).font(.system(size: 15, weight: .semibold)).lineSpacing(1).fixedSize(horizontal: false, vertical: true)
                if let reporter = ticket.reporter { Text("From \(reporter)").font(.system(size: 11.5)).foregroundStyle(.secondary) }
            }
        } cards: {
            ForEach(ticket.waiting) { draft in DraftCard(window: window, ticket: ticket, draft: draft, picked: draft.id == window.ticketDraft?.id) }
            if !ticket.overdue.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "stopwatch").accessibilityHidden(true)
                    Text("Late: \(ticket.overdue.joined(separator: ", "))")
                }
                .font(.system(size: 12)).foregroundStyle(InspectorInk.approval).padding(.horizontal, 4)
            }
            if let a = ticket.scored {
                MachineCardBox(title: "What the Harness makes of it") {
                    if !a.facts.isEmpty { MachineFact("Scored", a.facts) }
                    if let recommendation = a.recommendation { MachineFact("Recommends", [recommendation, a.reason].compactMap { $0 }.joined(separator: ": ")) }
                    if let failed = a.splitFailed { MachineFact("Split", failed, tone: .approval) }
                    ForEach(a.subScores) { s in
                        HStack(spacing: 10) {
                            Text(s.name.sentence).foregroundStyle(.secondary).frame(width: 92, alignment: .leading).lineLimit(1)
                            InspectorMeter(fraction: s.value / 3).frame(maxWidth: .infinity)
                            Text("\(OpsNumbers.count(s.value)) of 3" + (s.confidence.map { " · \(OpsNumbers.percent($0)) sure" } ?? "")).monospacedDigit().foregroundStyle(.secondary)
                                .frame(width: 112, alignment: .trailing)
                        }
                        .font(.system(size: 11.5))
                    }
                }
            }
            if !ticket.linked.isEmpty { MachineCardBox(title: "Linked") { Text(ticket.linked.joined(separator: ", ")).font(.system(size: 12)) } }
            MachineTextCard(title: "What it says", text: ticket.text)
            if let card = ticket.cardId {
                MachineCardBox(title: "On the board", trailing: {
                    Button("Open its log") { window.openLog(task: card, title: ticket.title) }.buttonStyle(InspectorButtonStyle(tone: .grey, height: 22, size: 11.5))
                }) { Text("A ticket was made from it.").foregroundStyle(GitInk.strong) }
            }
        }
    }
}

/// A draft that waits: its whole text, what posting it does. The one the keys act on has the ring.
private struct DraftCard: View {
    let window: MachineWindow
    let ticket: OpsTicket
    let draft: OpsTicket.Draft
    let picked: Bool

    var body: some View {
        Button { window.pickedDraft = draft.id } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(draft.kindLabel).font(.system(size: 12.5, weight: .semibold))
                    if draft.status == "edited" { MachineTag(text: "Edited") }
                    Spacer(minLength: 4)
                    Text("Waits on you").font(.system(size: 11)).foregroundStyle(InspectorInk.approval)
                }
                if draft.isSplit, !draft.children.isEmpty {
                    ForEach(draft.children) { child in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(child.line).font(.system(size: 12, weight: .medium))
                            if !child.goal.isEmpty { Text(child.goal).font(.system(size: 11.5)).foregroundStyle(GitInk.strong) }
                            ForEach(child.criteria, id: \.self) { Text("– " + $0).font(.system(size: 11.5)).foregroundStyle(.secondary) }
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    Text(verbatim: draft.text).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(8)
                        .background(SettingsTheme.tile, in: .rect(cornerRadius: 8, style: .continuous))
                }
                Text(ticket.effect(of: draft) + ", only when you approve it").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.leading)
            .inspectorCard()
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(InspectorInk.state(.approval), lineWidth: picked ? 1.5 : 0))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(picked ? .isSelected : [])
    }
}
#endif
