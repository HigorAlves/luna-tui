import SwiftUI
import LunaDesign
import AppKit

/// The inks Jira's rows and cards use beyond Git's: the study's status
/// lozenges and its amber for a blocked sync. State colours, the same for
/// every buddy.
@MainActor
enum JiraInk {
    /// Jira's blue, on the Import sheet's diamond.
    static let mark = Color(hex: "#2B6DE5")
    /// The amber wash under the token's warning and a blocked ticket's tag.
    static let amberWash = Color(hex: "#D69715").opacity(0.13)
    /// #7A5200 on the light page.
    static let amberText = dynamic(light: (0x7A, 0x52, 0x00, 1), dark: (0xF0, 0xBE, 0x52, 1))

    static func lozengeFill(_ l: JiraLozenge) -> Color {
        switch l {
        case .todo: Color.primary.opacity(0.07)
        case .progress: Color(hex: "#3B82F6").opacity(0.16)
        case .done: Color(hex: "#14C37C").opacity(0.17)
        }
    }

    static func lozengeInk(_ l: JiraLozenge) -> Color {
        switch l {
        case .todo: Color.primary.opacity(0.78)
        case .progress: dynamic(light: (0x1D, 0x4E, 0x9E, 1), dark: (0x8C, 0xC6, 0xFF, 1))
        case .done: InspectorInk.added
        }
    }

    private static func dynamic(light: (Int, Int, Int, CGFloat), dark: (Int, Int, Int, CGFloat)) -> Color {
        Color(nsColor: NSColor(name: nil) { a in
            let c = a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(c.0) / 255, green: CGFloat(c.1) / 255, blue: CGFloat(c.2) / 255, alpha: c.3)
        })
    }
}

/// An issue's type as a 16 pt tile in its colour, an SF Symbol on it.
struct JiraTypeTile: View {
    let type: String?
    var size: CGFloat = 16

    var body: some View {
        let kind = JiraIssueKind.of(type)
        Image(systemName: kind.symbol)
            .font(.system(size: size * 0.5, weight: .heavy))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Color(hex: kind.hex), in: .rect(cornerRadius: size / 4, style: .continuous))
            .accessibilityLabel(type ?? "Task")
    }
}

/// A status as Jira writes it, in capitals on its category's colour.
struct JiraLozengeView: View {
    let status: String?
    let category: JiraStatusCategory?

    var body: some View {
        let l = JiraLozenge.of(category)
        Text((status ?? "No status").uppercased())
            .font(.system(size: 10, weight: .bold)).tracking(0.3)
            .foregroundStyle(JiraInk.lozengeInk(l))
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(JiraInk.lozengeFill(l), in: .rect(cornerRadius: 4, style: .continuous))
            .lineLimit(1).fixedSize()
    }
}

/// The ticket an issue rides on: "LUNA-41 · Ship" in the accent.
struct JiraTicketChip: View {
    let tag: JiraTicketTag

    var body: some View {
        Text(tag.text)
            .font(.system(size: 10.5)).lineLimit(1)
            .foregroundStyle(SettingsTheme.accent)
            .padding(.horizontal, 7).padding(.vertical, 1)
            .background(SettingsTheme.accent.opacity(0.11), in: Capsule())
            .fixedSize()
    }
}

/// A row of the list, as the study draws it: the type's tile, the key, the
/// summary (only it is cut), the status, the ticket or Import, the due day.
/// Picked, it wears the accent's wash.
struct JiraIssueRow: View {
    let row: JiraIssueItem
    let selected: Bool
    let due: JiraDue
    /// Its site, where two meet.
    var site: String? = nil
    /// Short of room, the site leads the summary instead of a tag of its own.
    var narrow = false
    /// Why Import is off: the machine can't be reached, or its own reason.
    var importOff: String? = nil
    var onPick: () -> Void = {}
    var onImport: () -> Void = {}
    var onOpenTicket: (UUID) -> Void = { _ in }

    /// What VoiceOver reads: the row's columns, in words.
    nonisolated static func accessibilityLabel(_ row: JiraIssueItem, due: JiraDue, site: String? = nil) -> String {
        var parts = [row.issue.issueType ?? "Issue", row.issue.key, row.issue.summary, row.issue.status ?? "no status"]
        if let site { parts.append("on \(site)") }
        parts.append(row.ticket.map { "on the board as " + $0.text } ?? "not on the board")
        parts.append(due.text == "—" ? "no due date" : "due " + due.text)
        return parts.joined(separator: ", ")
    }

    var body: some View {
        HStack(spacing: 10) {
            JiraTypeTile(type: row.issue.issueType)
            Text(row.issue.key).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                .lineLimit(1).frame(width: 64, alignment: .leading)
            Text((narrow ? site.map { $0 + " · " } ?? "" : "") + row.issue.summary).font(.system(size: 12, weight: .medium)).lineLimit(1).truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .layoutPriority(-1)
            if let site, !narrow { JiraSiteTag(name: site) }
            JiraLozengeView(status: row.issue.status, category: row.issue.statusCategory)
            if let tag = row.ticket {
                Button { onOpenTicket(tag.id) } label: { JiraTicketChip(tag: tag) }
                    .buttonStyle(.plain)
                    .help("Open the ticket on the board")
            } else {
                Button(JiraImportWords.rowChip, action: onImport)
                    .buttonStyle(.plain)
                    .font(.system(size: 11)).foregroundStyle(SettingsTheme.accent)
                    .padding(.horizontal, 6).frame(height: 20)
                    .contentShape(.rect)
                    .disabled(importOff != nil)
                    .opacity(importOff == nil ? 1 : 0.45)
                    .help(importOff.map(JiraMachineWords.off) ?? JiraImportWords.help + " (↩)")
            }
            Text(due.text)
                .font(.system(size: 11, weight: due.tone == .plain ? .regular : .semibold))
                .foregroundStyle(due.tone == .plain ? Color.secondary : InspectorInk.removed)
                .lineLimit(1).frame(width: 52, alignment: .trailing)
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(selected ? SettingsTheme.accent.opacity(0.12) : .clear, in: .rect(cornerRadius: 8, style: .continuous))
        .contentShape(.rect)
        .onTapGesture(perform: onPick)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.accessibilityLabel(row, due: due, site: site))
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
        .accessibilityAction(.default, onPick)
        .accessibilityActions {
            if let tag = row.ticket { Button("Open the ticket") { onOpenTicket(tag.id) } } else { Button(JiraImportWords.rowChip, action: onImport) }
        }
    }
}
