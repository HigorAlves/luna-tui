import SwiftUI
import BuddyEngine
import LunaDesign

/// A coordinator's Work list beside its chat (Labs: Session tools), as
/// GxCoordinator draws it in the inspector's place: "Work · 5 items · the
/// coordinator keeps it", grouped Needs you · Blocked · Moving · Done
/// (`WorkItems.groups`); an item whose thread waits on you is Needs you.
/// It only shows: the coordinator writes it (`work_update`), a click on an
/// item with a thread opens that thread.
struct WorkPanel: View {
    let session: AgentSession
    @Environment(AgentSessionStore.self) private var store
    @Environment(BoardNavigator.self) private var navigator

    var body: some View {
        let threads = ThreadReports.threads(of: session.id, in: store.sessions)
        let waiting = Set(ThreadReports.relays(for: session.id, in: store.sessions).map(\.title))
        let groups = WorkItems.groups(session.work, waiting: waiting)
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("Work").font(.system(size: 13, weight: .semibold))
                Text(WorkItems.count(session.work)).font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
                Text("the coordinator keeps it").font(.system(size: 11)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            .overlay(alignment: .bottom) { Rectangle().fill(WindowChrome.hairline).frame(height: 1) }
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    if groups.isEmpty {
                        ContentUnavailableView("No work yet", systemImage: "checklist",
                                               description: Text("The coordinator lists its work here as it plans."))
                            .padding(.top, 24)
                    }
                    ForEach(groups, id: \.status) { group in
                        Text(WorkItems.header(group).uppercased())
                            .font(.system(size: 11, weight: .bold)).foregroundStyle(.secondary).padding(.top, 8)
                        ForEach(group.items) { item in
                            row(item, status: group.status, thread: threads.first { $0.title == item.thread })
                        }
                    }
                }
                .padding(.horizontal, 14).padding(.bottom, 14)
            }
            .scrollIndicators(.never)
        }
    }

    private func row(_ item: WorkItem, status: WorkItem.Status, thread: AgentSession?) -> some View {
        Button {
            if let thread { navigator.show(session: thread.id.uuidString) }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Circle().fill(Self.color(status)).frame(width: 7, height: 7)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title).font(.system(size: 12.5, weight: .medium)).lineLimit(2)
                    Text(WorkItems.subline(item)).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(WindowChrome.raised, in: .rect(cornerRadius: 9, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(WindowChrome.hairline))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(thread == nil)
        .help(thread == nil ? item.title : "Open \(thread?.title ?? "")")
    }

    /// The island's state colours: waiting on you, stopped, working, done.
    private static func color(_ status: WorkItem.Status) -> Color {
        switch status {
        case .needsYou: Color(hex: BotState.approval.hex)
        case .blocked: Color(hex: BotState.error.hex)
        case .moving: Color(hex: BotState.working.hex)
        case .done: Color(hex: BotState.finished.hex)
        }
    }
}
