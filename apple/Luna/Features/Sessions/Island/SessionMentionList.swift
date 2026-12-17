import SwiftUI
import LunaDesign

/// `@` in the docked composer: the tickets, pull requests, Jira issues and
/// threads it can name (`MentionSources`), five at most, over the feed on
/// the island's black. Drawn in place and driven from the field's keys
/// (↑↓ move, ↩ or ⇥ picks, esc closes), so typing never leaves the field.
struct SessionMentionList: View {
    static let limit = 5

    let rows: [MentionCandidate]
    let highlighted: Int
    let pick: (MentionCandidate) -> Void

    var body: some View {
        NotchPopoverSurface {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 4) {
                    Text("Mention").font(.system(size: 10, weight: .semibold)).foregroundStyle(NotchInk.tertiary)
                    Spacer()
                    NotchKeycap("↩")
                    NotchKeycap("esc")
                }
                .padding(.horizontal, 8).padding(.top, 5).padding(.bottom, 3)
                ForEach(Array(rows.enumerated()), id: \.element.id) { i, row in
                    Button { pick(row) } label: { line(row, lit: i == highlighted) }
                        .buttonStyle(.plain)
                        .help(row.detail)
                }
            }
            .padding(.horizontal, 3).padding(.bottom, 3)
        }
        .frame(width: 440)
    }

    private func line(_ row: MentionCandidate, lit: Bool) -> some View {
        HStack(spacing: 7) {
            Image(systemName: row.symbol).font(.system(size: 10)).foregroundStyle(NotchInk.secondary).frame(width: 14)
            Text("@" + row.token).font(.system(size: 11, weight: .medium, design: .monospaced)).foregroundStyle(NotchInk.primary)
                .lineLimit(1).layoutPriority(1)
            Text(row.title).font(.system(size: 11)).foregroundStyle(NotchInk.secondary).lineLimit(1)
            Spacer(minLength: 6)
            Text(row.detail).font(.system(size: 10)).foregroundStyle(NotchInk.tertiary).lineLimit(1)
        }
        .padding(.horizontal, 7).frame(height: 24)
        .background(lit ? NotchInk.fill : Color.clear, in: .rect(cornerRadius: 7, style: .continuous))
        .contentShape(.rect)
    }
}
