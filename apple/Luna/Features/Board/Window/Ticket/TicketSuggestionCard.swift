import LunaMachine
import LunaDesign
import SwiftUI

/// What the machine's hints say in words, pure.
enum TicketHints {
    /// "Triage suggests 4 h and labels backend, billing", for what is left to take.
    nonisolated static func sentence(estimate: Int?, labels: [String]) -> String {
        var parts: [String] = []
        if let estimate { parts.append(BoardLogic.duration(minutes: estimate)) }
        if !labels.isEmpty { parts.append("labels " + labels.joined(separator: ", ")) }
        return "Triage suggests " + parts.joined(separator: " and ")
    }

    /// The board card's quiet chip while a suggestion waits: the hours when they are suggested, else the labels.
    nonisolated static func chip(_ s: TicketCard.Suggestion?) -> String? {
        guard let s, s.isOpen else { return nil }
        if s.pending.contains(.estimateMinutes), let m = s.estimateMinutes { return "Suggested " + BoardLogic.duration(minutes: m) }
        return "Suggested labels"
    }

    /// "2 comments since this plan"; nothing when none were added.
    nonisolated static func commentsSince(_ n: Int) -> String? {
        n > 0 ? "\(n) comment\(n == 1 ? "" : "s") since this plan" : nil
    }
}

/// Triage's suggested hours and labels, while some are left to take (not dismissed): who made it, what it says, each value with a
/// check to take just that one, Accept for both and a quiet Dismiss. Nothing is applied by itself; once taken the values are the
/// person's own, once dismissed the card is gone. A refusal (a value set meanwhile, dismissed) is the machine's own words.
struct TicketSuggestionCard: View {
    let ticket: MachineTicket
    /// Label names by id, the planner's; one that is gone is not shown.
    let names: [String: String]
    let verbs: TicketVerbs
    var offline: String?

    var body: some View {
        if let s = ticket.card.record?.suggestion, s.isOpen {
            let labels = s.labels.compactMap { names[$0] }
            let estimate = s.pending.contains(.estimateMinutes) ? s.estimateMinutes : nil
            let takesLabels = s.pending.contains(.labels) && !labels.isEmpty
            if estimate != nil || takesLabels {
                VStack(alignment: .leading, spacing: 9) {
                    HStack(alignment: .top, spacing: 8) {
                        TaskAvatar(actor: .init(kind: .system, name: "Triage"), size: 18)
                        Text(TicketHints.sentence(estimate: estimate, labels: takesLabels ? labels : [])).font(.system(size: 12.5, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                    }
                    WrapLayout(spacing: 6) {
                        if let estimate { value(BoardLogic.duration(minutes: estimate), "Take the hours") { take(estimate: true, labels: false) } }
                        if takesLabels { value(labels.joined(separator: ", "), "Take the labels") { take(estimate: false, labels: true) } }
                    }
                    HStack(spacing: 8) {
                        Button("Accept") { take(estimate: estimate != nil, labels: takesLabels) }.buttonStyle(InspectorButtonStyle(tone: .primary, height: 24))
                        Button("Dismiss") { verbs.send { try await $0.dismissSuggestion(ticket: ticket.id) } }.buttonStyle(InspectorButtonStyle(tone: .grey, height: 24))
                    }
                    .disabled(offline != nil)
                }
                .inspectorCard()
                .accessibilityElement(children: .contain)
            }
        }
    }

    /// A suggested value with its check: taking just this one.
    private func value(_ text: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        HStack(spacing: 6) {
            Text(text).font(.system(size: 11.5, weight: .medium)).lineLimit(1)
            Button(action: action) {
                Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(SettingsTheme.accent)
                    .frame(width: 18, height: 18).background(SettingsTheme.accentWash, in: Circle()).contentShape(Circle())
            }
            .buttonStyle(.plain).disabled(offline != nil).help(offline ?? help).accessibilityLabel(help)
        }
        .padding(.leading, 9).padding(.trailing, 4).frame(height: 24)
        .background(Color.primary.opacity(0.05), in: Capsule())
    }

    private func take(estimate: Bool, labels: Bool) {
        guard let seq = ticket.seq else { return }
        verbs.send { try await $0.acceptSuggestion(ticket: ticket.id, estimateMinutes: estimate, labels: labels, seq: seq) }
    }
}
