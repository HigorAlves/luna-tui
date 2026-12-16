import SwiftUI
import LunaDesign

/// The follow-ups waiting for the next turn, over the composer
/// (docs/notch/SESSION-ROADMAP.md §3.11): each one numbered in the order it will
/// go, its words, and on hover move earlier or later, edit, merge with the
/// next, steer now and remove. The store's own calls (`moveQueued`,
/// `editQueued`, `mergeQueued`, `steerNow`, `cancelQueued`); nothing sends
/// but the queue as it already does.
struct QueueChips: View {
    let session: AgentSession
    @State private var editing: UUID?
    @State private var text = ""

    private var store: AgentSessionStore { .shared }
    private var queued: [AgentMessage] {
        session.queue.compactMap { id in session.messages.first { $0.id == id && $0.waiting == .queued } }
    }

    var body: some View {
        let items = queued
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text("NEXT TURN").font(.system(size: 11, weight: .bold)).tracking(0.6).foregroundStyle(SettingsTheme.accent)
                    Text("\(items.count) queued").font(.system(size: 11)).foregroundStyle(.secondary)
                    Spacer()
                }
                ForEach(Array(items.enumerated()), id: \.element.id) { i, m in
                    QueueRow(number: i + 1, message: m, first: i == 0, last: i == items.count - 1, busy: session.isBusy,
                             editing: Binding(get: { editing == m.id }, set: { editing = $0 ? m.id : nil }), text: $text,
                             onMove: { store.moveQueued(m.id, by: $0, in: session.id) },
                             onSave: { store.editQueued(m.id, text: text, in: session.id); editing = nil },
                             onMerge: { store.mergeQueued(m.id, in: session.id) },
                             onSteer: { let s = session.id; Task { _ = await store.steerNow(m.id, in: s) } },
                             onRemove: { _ = store.cancelQueued(m.id, in: session.id) })
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(SettingsTheme.card, in: .rect(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(SettingsTheme.cardStroke, lineWidth: 1))
        }
    }
}

private struct QueueRow: View {
    let number: Int
    let message: AgentMessage
    let first: Bool
    let last: Bool
    let busy: Bool
    @Binding var editing: Bool
    @Binding var text: String
    let onMove: (Int) -> Void
    let onSave: () -> Void
    let onMerge: () -> Void
    let onSteer: () -> Void
    let onRemove: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            Text("\(number)").font(.system(size: 10.5, weight: .semibold)).monospacedDigit()
                .foregroundStyle(.secondary).frame(width: 18, height: 18)
                .background(Color.primary.opacity(0.06), in: Circle())
            if editing {
                TextField("Follow-up", text: $text, axis: .vertical)
                    .textFieldStyle(.plain).font(.system(size: 12)).lineLimit(1...4)
                    .onSubmit(onSave)
                Button("Save", action: onSave).controlSize(.small)
                Button("Cancel") { editing = false }.controlSize(.small)
            } else {
                Text(message.text).font(.system(size: 12)).lineLimit(1).truncationMode(.tail)
                    .onTapGesture(count: 2) { text = message.text; editing = true }
                Spacer(minLength: 8)
                if hovering {
                    icon("arrow.up", "Earlier", disabled: first) { onMove(-1) }
                    icon("arrow.down", "Later", disabled: last) { onMove(1) }
                    icon("pencil", "Edit") { text = message.text; editing = true }
                    icon("arrow.triangle.merge", "Merge with the next", disabled: last, action: onMerge)
                    if busy { icon("arrow.turn.down.right", "Steer into this turn now", action: onSteer) }
                    icon("trash", "Remove", action: onRemove)
                }
            }
        }
        .frame(minHeight: 24)
        .onHover { hovering = $0 }
    }

    private func icon(_ name: String, _ help: String, disabled: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name).font(.system(size: 11)).frame(width: 22, height: 22).contentShape(.rect)
        }
        .buttonStyle(.plain).foregroundStyle(.secondary).disabled(disabled).help(help)
    }
}
