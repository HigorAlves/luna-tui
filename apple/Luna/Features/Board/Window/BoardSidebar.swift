import SwiftUI
import LunaDesign
import AppKit
import BuddyEngine

/// The board's sidebar, framed as Sessions' is: Find a task (`/`), the views
/// (everything, agents working, due soon), the projects with a status line,
/// the templates, the line saying "Waiting on you" is the Inbox now, New
/// project at the foot. Rows are `ThemedSidebarRow`s, so the chosen one wears
/// the accent.
struct BoardSidebar: View {
    @Environment(IslandState.self) private var island
    @Environment(SlackInbox.self) private var slackInbox
    @Environment(TeamsInbox.self) private var teamsInbox
    /// The built-in views. "Waiting on you" was one: it is the Inbox now
    /// (`Inbox.opensInbox`), and its name stays reserved.
    enum SavedView: String, CaseIterable, Identifiable {
        case everything, running, due
        var id: String { rawValue }
        var label: String {
            switch self {
            case .everything: "Everything"
            case .running: "Agents working"
            case .due: "Due soon"
            }
        }
        var symbol: String {
            switch self {
            case .everything: "rectangle.split.3x1"
            case .running: "play.circle"
            case .due: "flag"
            }
        }
    }

    @Binding var filter: BoardLogic.Filter
    @Binding var query: String
    @Environment(BoardStore.self) private var store
    @Environment(RunController.self) private var runs
    @State private var renaming: UUID?
    @Environment(BoardNavigator.self) private var nav

    /// Which built-in view the filter is: the one it was picked as, else
    /// Everything when nothing narrows it.
    nonisolated static func savedView(_ f: BoardLogic.Filter) -> SavedView? {
        if let v = f.view { return SavedView.allCases.first { $0.label == v } }
        return f.activeCount == 0 ? .everything : nil
    }

    /// A built-in view as a filter: its tokens and its name.
    nonisolated static func filter(for v: SavedView, query: String = "") -> BoardLogic.Filter {
        var f = BoardLogic.Filter(query: query)
        switch v {
        case .everything: return f
        case .running: f.runs = [.running]
        case .due: f.dues = [.soon]
        }
        f.view = v.label
        return f
    }

    /// A saved view picked: its tokens, under its name.
    nonisolated static func filter(for saved: BoardSavedView, query: String = "") -> BoardLogic.Filter {
        var f = saved.filter
        f.query = query; f.view = saved.name
        return f
    }

    /// Whether the view a filter names is still there: a built-in one, or a
    /// saved one not deleted (here or on another Mac).
    nonisolated static func viewExists(_ name: String, in board: Board) -> Bool {
        SavedView.allCases.contains { $0.label == name } || board.savedViews.contains { $0.name == name } || Inbox.opensInbox(view: name)
    }

    /// The view token's glyph: the built-in view's, else a saved view's.
    nonisolated static func symbol(forView name: String, in board: Board) -> String {
        SavedView.allCases.first { $0.label == name }?.symbol ?? "line.3.horizontal.decrease"
    }

    /// "3 open · 1 waiting", or "quiet".
    nonisolated static func subline(open: Int, running: Int, waiting: Int, hasFolder: Bool) -> String {
        var parts = ["\(open) open"]
        if running > 0 { parts.append("\(running) running") }
        if waiting > 0 { parts.append("\(waiting) waiting") }
        if !hasFolder { parts.append("no folder") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        let b = store.board
        let waiting = runs.waiting(in: b), running = runs.running(in: b)
        let current = Self.savedView(filter)
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                header("Views")
                ForEach(SavedView.allCases) { v in
                    let on = current == v
                    let count: Int = switch v {
                    case .everything: b.tasks.filter { !$0.isDone }.count
                    case .running: running.count
                    case .due: BoardLogic.filtered(b.tasks, board: b, filter: Self.filter(for: .due)).count
                    }
                    ThemedSidebarRow(selected: on, horizontal: 10, vertical: 6, action: { pick(v) }) {
                        HStack(spacing: 8) {
                            Image(systemName: v.symbol).font(.system(size: 13)).frame(width: 16)
                                .foregroundStyle(on ? SettingsTheme.onAccent : Color.primary)
                            Text(v.label).font(.system(size: 13, weight: on ? .semibold : .regular))
                            Spacer(minLength: 4)
                            if count > 0 {
                                Text("\(count)").font(.system(size: 11)).monospacedDigit()
                                    .foregroundStyle(SidebarRowStyle.subtitle(selected: on))
                            }
                        }
                    }
                }
                ForEach(b.savedViews) { v in
                    let on = filter.view == v.name
                    let count = BoardLogic.filtered(b.tasks.filter { !$0.isDone }, board: b, filter: v.filter, waiting: waiting, running: running).count
                    ThemedSidebarRow(selected: on, horizontal: 10, vertical: 6, action: { pickSaved(v) }) {
                        HStack(spacing: 8) {
                            Image(systemName: "line.3.horizontal.decrease").font(.system(size: 13)).frame(width: 16)
                                .foregroundStyle(on ? SettingsTheme.onAccent : Color.primary)
                            Text(v.name).font(.system(size: 13, weight: on ? .semibold : .regular)).lineLimit(1)
                            Spacer(minLength: 4)
                            if count > 0 {
                                Text("\(count)").font(.system(size: 11)).monospacedDigit()
                                    .foregroundStyle(SidebarRowStyle.subtitle(selected: on))
                            }
                        }
                    }
                    .contextMenu {
                        Button("Delete view", systemImage: "trash", role: .destructive) {
                            store.deleteView(v.id)
                            if on { filter = filter.cleared }
                        }
                    }
                }
                header("Projects")
                ForEach(b.projects.filter { !$0.archived && !$0.paused }) { p in
                    let on = filter.project == p.id
                    let open = b.tasks.filter { $0.projectId == p.id && !$0.isDone }
                    let hasFolder = store.folder(of: p.id) != nil
                    ThemedSidebarRow(selected: on, horizontal: 10, vertical: 6, action: { filter = BoardLogic.Filter(query: filter.query, project: on ? nil : p.id) }) {
                        HStack(alignment: .top, spacing: 8) {
                            Circle().fill(Color(hex: BoardPalette.hex(p.hue))).frame(width: 6, height: 6).padding(.top, 6)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(p.name).font(.system(size: 13, weight: on ? .semibold : .regular)).lineLimit(1)
                                Text(Self.subline(open: open.count, running: open.filter { running.contains($0.id) }.count,
                                                  waiting: open.filter { waiting.contains($0.id) }.count, hasFolder: hasFolder))
                                    .font(.system(size: 11)).foregroundStyle(SidebarRowStyle.subtitle(selected: on))
                            }
                            Spacer(minLength: 4)
                            if hasFolder {
                                Image(systemName: "play.circle").font(.system(size: 11)).foregroundStyle(SidebarRowStyle.glyph(selected: on))
                                    .padding(.top, 3)
                                    .help("Has a folder on this Mac: its tickets can be started")
                            }
                        }
                    }
                    .contextMenu {
                        Button("Project settings…", systemImage: "gearshape") { island.openSettings(at: .projects) }
                        if let folder = store.folder(of: p.id) {
                            Button("Show in Finder", systemImage: "folder") { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
                        }
                    }
                }
                if b.settings.templates {
                    header("Templates")
                    if b.templates.isEmpty {
                        Text("Save a task as a template: the \(Image(systemName: "square.on.square")) in its inspector, or right-click a card.")
                            .font(.system(size: 11.5)).foregroundStyle(.secondary)
                            .padding(.horizontal, 10).padding(.vertical, 2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(b.templates) { tpl in
                        HStack(spacing: 8) {
                            Image(systemName: "square.on.square").font(.system(size: 13)).foregroundStyle(.secondary).frame(width: 16)
                            Text(tpl.title).font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(1)
                            Spacer()
                            if let m = tpl.estimateMinutes { Text(BoardLogic.duration(minutes: m)).font(.system(size: 11)).foregroundStyle(.secondary) }
                        }
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .contentShape(.rect)
                        // A click makes the task in Intake and opens it.
                        .onTapGesture { if let t = store.use(template: tpl.id) { nav.openTask = t.id } }
                        .onDrag { nav.dragging = .template(tpl.id); return NSItemProvider(object: "template:\(tpl.id.uuidString)" as NSString) }
                        .contextMenu {
                            Button("Add to today", systemImage: "sun.max") { _ = store.use(template: tpl.id, day: store.today) }
                            Button("Add to Intake", systemImage: "tray") { _ = store.use(template: tpl.id) }
                            Button("Delete template", systemImage: "trash", role: .destructive) { store.deleteTemplate(tpl.id) }
                        }
                        .help("Click for a new task from it, drag it onto a day or a time, or right-click")
                    }
                }
            }
            .padding(.horizontal, 10).padding(.bottom, 6)
        }
        .scrollIndicators(.never)
        // In the sidebar itself: the window has no toolbar for `.searchable`.
        .safeAreaInset(edge: .top, spacing: 0) {
            SidebarSearchField(text: $query, prompt: "Find a task", keycap: "/", focusAsk: nav.searchAsks)
                .padding(.horizontal, 10).padding(.top, 4).padding(.bottom, 2)
        }
        .safeAreaInset(edge: .bottom) {
          VStack(alignment: .leading, spacing: 0) {
            // The Slack study's line: the connection, once the machine serves Slack; it opens Slack's tab.
            let slack = slackInbox
            if let foot = InboxSlack.foot(setUp: slack.isSetUp, state: slack.state, socket: slack.socket,
                                          account: slack.settings.account, readEveryMinutes: slack.settings.readEveryMinutes) {
                Button { nav.showInbox(tab: InboxSlack.tabId) } label: {
                    HStack(spacing: 6) {
                        Circle().fill(Self.footInk(foot.tone)).frame(width: 7, height: 7)
                        Text(foot.text).lineLimit(1)
                    }
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 18).padding(.top, 6)
                .help(foot.help)
            }
            // Teams' line under Slack's: when it was last read; it opens Teams' tab.
            let teams = teamsInbox
            if let foot = InboxTeams.foot(shows: teams.showsTab,
                                          state: teams.state, lastRead: teams.lastRead, account: teams.settings.account,
                                          settings: teams.settings, now: teams.now) {
                Button { nav.showInbox(tab: InboxTeams.tabId) } label: {
                    HStack(spacing: 6) {
                        Circle().fill(Self.footInk(foot.tone)).frame(width: 7, height: 7)
                        Text(foot.text).lineLimit(1)
                    }
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 18).padding(.top, 4)
                .help(foot.help)
            }
            // The study's line at the sidebar's foot: the old view's new home, one click away.
            Button { nav.showInbox() } label: {
                Text(Self.movedLine).font(.system(size: 11)).foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 18).padding(.top, 6)
            .help("Open the Inbox: what needs your click, oldest first (I)")
            Button { newProject() } label: {
                Label("New project", systemImage: "folder.badge.plus").font(.system(size: 12))
                    .frame(maxWidth: .infinity).frame(height: 30)
                    .background(WindowChrome.raised.opacity(0.6), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .padding(10)
          }
          // Its own ground, the sidebar's foot colour, over a hairline: the
          // list scrolls under it (the inset keeps its last row reachable)
          // and nothing of it shows through the lines at the window's least height.
          .background(SettingsTheme.sidebarBottom)
          .overlay(alignment: .top) { Rectangle().fill(WindowChrome.hairline).frame(height: 1) }
        }
    }

    /// The Slack and Teams lines' dot: green live (or read lately), amber down, grey with no live updates (or no read yet).
    static func footInk(_ tone: InboxChat.Foot.Tone) -> Color {
        switch tone {
        case .live: Color(hex: BotState.finished.hex)
        case .down: Color(hex: BotState.approval.hex)
        case .off: Color.secondary.opacity(0.6)
        }
    }

    /// The foot's line, the study's words.
    nonisolated static let movedLine = "“\(Inbox.legacyView)” moved: it is the Inbox now."

    private func pick(_ v: SavedView) {
        filter = Self.filter(for: v, query: filter.query)
    }

    /// A saved view picked; one that still carries the old view's name (saved
    /// before it was reserved) opens the Inbox instead.
    private func pickSaved(_ v: BoardSavedView) {
        if Inbox.opensInbox(view: v.name) { nav.showInbox(); return }
        filter = Self.filter(for: v, query: filter.query)
    }

    /// New project is the machine's Add: Settings → Machine → Projects.
    private func newProject() { island.openSettings(at: .projects) }

    private func header(_ title: String) -> some View {
        Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            .padding(.horizontal, 10).padding(.top, 10).padding(.bottom, 2)
            .accessibilityAddTraits(.isHeader)
    }
}
