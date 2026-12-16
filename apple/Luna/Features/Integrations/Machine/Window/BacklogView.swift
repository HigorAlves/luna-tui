#if !APPSTORE
import LunaMachine
import LunaDesign
import SwiftUI
import BuddyEngine

/// The backlog: candidates that are no ticket yet, by repository, in the machine's order.
struct BacklogView: View {
    let window: MachineWindow

    var body: some View {
        let sections = window.backlogSections
        MachineListFrame(window: window, part: window.ops.backlog, noun: "The backlog", isEmpty: sections.isEmpty,
                         empty: ("The backlog is empty", "What the Harness finds worth doing later lands here, scored.")) {
            ForEach(sections) { section in
                MachineSectionHeader(title: section.title, count: section.items.count)
                ForEach(section.items) { item in
                    MachineRow(window: window, id: item.id, title: item.title, facts: [item.reports, String(format: "score %.2f", item.score)],
                               warns: item.waitsFor ?? (item.stale ? "stale" : nil)) {
                        MachineTag(text: item.size.isEmpty ? "–" : item.size)
                    } trailing: {
                        if let age = window.age(item.addedAt) { Text(age) }
                    }
                }
            }
        }
    }
}

struct BacklogInspector: View {
    let window: MachineWindow
    let item: BacklogItem

    var body: some View {
        MachineInspectorFrame(window: window, id: item.id) {
            VStack(alignment: .leading, spacing: 4) {
                Text([item.repo?.label ?? "No repository", item.reports].joined(separator: " · ")).font(.system(size: 11.5)).foregroundStyle(.secondary)
                Text(item.title).font(.system(size: 15, weight: .semibold)).lineSpacing(1).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    if !item.size.isEmpty { MachineTag(text: "Size \(item.size)") }
                    MachineTag(text: String(format: "Score %.2f", item.score))
                    if item.stale { MachineTag(text: "Stale", tone: .approval) }
                }
            }
        } cards: {
            if !item.isSchedulable {
                MachineCardBox(title: "It can't be a ticket yet") {
                    if item.blockedBy.isEmpty { Text("It waits for something it depends on.").foregroundStyle(GitInk.strong) }
                    ForEach(item.blockedBy, id: \.id) { b in
                        MachineFact("Waits for", b.words, tone: .approval)
                    }
                }
            }
            MachineTextCard(title: "What it says", text: item.text)
            if !item.sources.isEmpty {
                MachineCardBox(title: "Where it came from", trailing: { Text("\(item.sources.count)") }) {
                    ForEach(Array(item.sources.enumerated()), id: \.offset) { _, source in
                        MachineSourceLine(label: source.label, link: source.link)
                    }
                }
            }
        }
    }
}

/// A source: its name, opened where it lives when it has a web address.
struct MachineSourceLine: View {
    let label: String
    let link: URL?
    var body: some View {
        if let link {
            Button { if !HookServer.isTestHost { NSWorkspace.shared.open(link) } } label: {
                HStack(spacing: 4) {
                    Text(label).lineLimit(1)
                    Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .semibold))
                    Spacer(minLength: 0)
                }
                .foregroundStyle(SettingsTheme.accent).contentShape(.rect)
            }
            .buttonStyle(.plain).help(link.absoluteString)
        } else {
            Text(label).foregroundStyle(GitInk.strong)
        }
    }
}
#endif
