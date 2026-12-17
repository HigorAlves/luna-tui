import LunaMachine
import LunaDesign
import SwiftUI

/// The machine's digest in the window's Inbox, as DigestView's left column:
/// the headline, then Needs you, Shipped, Escalated and Closed. A ticket shows
/// once, in its newest group. Its stat tiles are left out: the machine's digest has no such figures.
struct InboxDigestView: View {
    struct Row: Identifiable, Equatable {
        let id: String
        let name: String
        let text: String
    }

    struct Group: Identifiable, Equatable {
        let name: MachineDigest.Name
        let rows: [Row]
        var id: String { name.rawValue }
    }

    let groups: [Group]
    let since: Date?
    var now: Date = Date()
    @Binding var focused: String?
    var offline: String?
    let onOpen: (UUID) -> Void
    let onSeen: () -> Void
    let onBack: () -> Void

    nonisolated static func title(_ name: MachineDigest.Name) -> String {
        switch name {
        case .needsYou: "Needs you"
        case .shipped: "Shipped"
        case .escalated: "Escalated"
        case .closed: "Closed"
        case .unknown: "Changed"
        }
    }

    nonisolated static func groups(_ digest: MachineDigest?, board: Board) -> [Group] {
        (digest?.ordered ?? []).map { g in
            Group(name: g.group, rows: g.taskIds.map { id in
                guard let t = UUID(uuidString: id).flatMap({ id in board.tasks.first { $0.id == id } }) else { return Row(id: id, name: "", text: "A ticket the board doesn't show") }
                let says = g.group == .closed ? nil : t.machine.map { $0.question ?? $0.reason ?? $0.words }
                return Row(id: id, name: board.displayId(of: t) ?? "", text: [t.title, says].compactMap { $0 }.joined(separator: " · "))
            })
        }
    }

    /// "2 shipped, 3 need you, 1 gave up."
    nonisolated static func headline(_ groups: [Group]) -> String {
        func n(_ name: MachineDigest.Name) -> Int { groups.first { $0.name == name }?.rows.count ?? 0 }
        let parts = [(n(.shipped), "shipped"), (n(.needsYou), n(.needsYou) == 1 ? "needs you" : "need you"), (n(.escalated), "gave up"), (n(.closed), "closed")]
            .filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }
        return parts.isEmpty ? "Nothing changed." : parts.joined(separator: ", ") + "."
    }

    private func ink(_ name: MachineDigest.Name) -> Color {
        switch name {
        case .needsYou: InspectorInk.approval
        case .shipped: InspectorInk.added
        case .escalated: InspectorInk.removed
        case .closed, .unknown: .secondary
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(Self.headline(groups)).font(.system(size: 18, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                        Text(since == nil ? "Everything so far" : "\(InboxMachineView.since(since, now: now)), when you last marked it seen").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 12)
                    Button(action: onBack) { HStack(spacing: 6) { Text("Back"); InspectorKeycap(keys: "esc") } }.buttonStyle(InspectorButtonStyle(tone: .grey))
                    Button(action: onSeen) { HStack(spacing: 6) { Text("Mark all seen"); InspectorKeycap(keys: "m", onAccent: true) } }.buttonStyle(InspectorButtonStyle(tone: .primary))
                        .disabled(offline != nil || groups.isEmpty).help(offline ?? "What changes from here on is the next digest")
                }
                ForEach(groups) { group in
                    VStack(alignment: .leading, spacing: 6) {
                        Text("\(Self.title(group.name)) · \(group.rows.count)").font(.system(size: 11, weight: .bold)).tracking(0.6).textCase(.uppercase).foregroundStyle(ink(group.name))
                        ForEach(group.rows) { row in
                            Button { focused = row.id; if let id = UUID(uuidString: row.id) { onOpen(id) } } label: {
                                HStack(spacing: 10) {
                                    Text(row.name).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).frame(width: 72, alignment: .leading)
                                    Text(row.text).font(.system(size: 12.5)).lineLimit(1)
                                    Spacer(minLength: 8)
                                    Text("Open").font(.system(size: 11.5)).foregroundStyle(SettingsTheme.accent)
                                }
                                .padding(.horizontal, 12).padding(.vertical, 8)
                                .contentShape(.rect)
                                .modifier(InboxRowFrame(on: focused == row.id))
                            }
                            .buttonStyle(.plain)
                            .disabled(row.name.isEmpty)
                        }
                    }
                }
            }
            .frame(maxWidth: 820, alignment: .leading)
            .padding(.horizontal, 24).padding(.vertical, 22)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
