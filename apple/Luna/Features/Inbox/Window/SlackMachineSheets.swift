import LunaMachine
import LunaDesign
import SwiftUI

/// A ticket from a thread, in the machine's backlog: its title, then Create.
/// The machine quotes and links the thread; a private one's words stay out of it.
struct SlackTicketSheet: View {
    let item: SlackItem
    let slack: SlackInbox
    let close: () -> Void
    @State private var title: String
    @State private var making = false
    @State private var problem: String?
    @FocusState private var focused: Bool

    init(item: SlackItem, slack: SlackInbox, close: @escaping () -> Void) {
        self.item = item
        self.slack = slack
        self.close = close
        _title = State(initialValue: SlackItems.ticketTitle(item))
    }

    private var words: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        GitSheetFrame(title: "Make a ticket from \(SlackWords.place(item.channel))?") {
            TextField("Title", text: $title, axis: .vertical).textFieldStyle(.plain).font(.system(size: 12.5)).lineLimit(1...4)
                .padding(.horizontal, 11).padding(.vertical, 9)
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.primary.opacity(0.12)))
                .focused($focused).onSubmit(make).accessibilityLabel("Title")
            Text("The Harness keeps it in its backlog, with the thread quoted and linked. From a private channel or a DM, no words of it go in.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            GitSheetFailure(text: problem)
            HStack(spacing: 6) {
                Spacer()
                Button("Cancel", action: close).buttonStyle(InspectorButtonStyle(tone: .grey)).keyboardShortcut(.cancelAction)
                Button(making ? "Creating…" : "Create", action: make).buttonStyle(InspectorButtonStyle(tone: .primary)).disabled(words.isEmpty || making)
            }
            .padding(.top, 4)
        }
        .onAppear { focused = true }
    }

    private func make() {
        guard !words.isEmpty, !making else { return }
        making = true
        problem = nil
        Task {
            do {
                _ = try await slack.makeMachineTicket(item.id, title: words)
                close()
            } catch is CancellationError {
                making = false
            } catch {
                problem = error.localizedDescription
                making = false
            }
        }
    }
}

/// What the machine reads for you besides mentions and DMs: user groups,
/// words, channels and the broadcasts, each workspace's own; on or off, with a
/// floor. From JiraSettings' rows; each change goes at once, and a refusal is
/// said where it was made.
struct SlackWatchesSheet: View {
    let slack: SlackInbox
    let close: () -> Void
    @State var picked: String?
    @State private var problem: (id: String, text: String)?
    @State private var adding = false
    @State private var keys = KeyDesk()

    private var watches: [MachineSlackWatch] { slack.machineWatches }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Watches").font(.system(size: 15, weight: .bold))
                Text("What the Harness reads for you besides your mentions and DMs.").font(.system(size: 12)).foregroundStyle(.secondary)
            }
            ScrollView {
                SettingsCard {
                    if watches.isEmpty { note("No watch yet.") }
                    ForEach(watches) { row($0) }
                }
            }
            .frame(maxHeight: 340)
            if let problem, problem.id.isEmpty { failure(problem.text) }
            KeyFooter(desk: keys)
            HStack(spacing: 6) {
                Button("Add…") { adding = true }.buttonStyle(InspectorButtonStyle(tone: .grey)).disabled(teams.isEmpty)
                    .help(teams.isEmpty ? "Off: the Harness has no workspace" : "A user group, a word or a channel (n)")
                Spacer()
                Button("Close", action: close).buttonStyle(InspectorButtonStyle(tone: .primary)).keyboardShortcut(.cancelAction)
            }
        }
        .padding(.horizontal, 22).padding(.vertical, 20)
        .frame(width: 480)
        .sheet(isPresented: $adding) { SlackWatchAddSheet(slack: slack, teams: teams, close: { adding = false }) }
        .surfaceKeys(keys, source, enabled: !adding)
        .onAppear { if picked == nil { picked = watches.first?.id } }
        .onChange(of: watches.map(\.id)) { _, ids in if picked.map({ !ids.contains($0) }) ?? true { picked = ids.first } }
    }

    private var one: MachineSlackWatch? { watches.first { $0.id == picked } }

    private var source: KeySource {
        KeySource([.surface(WatchKeys.self, facts: { WatchKeys.Facts(picked: one != nil, builtin: one?.builtin ?? false, hasRows: !watches.isEmpty, hasWorkspace: !teams.isEmpty) },
                            run: { action, _ in run(action) },
                            prompt: { action in action == .remove ? one.map(removal) : nil })])
    }

    private func run(_ action: WatchKeys.Action) {
        switch action {
        case .add: adding = true
        case .up: step(-1)
        case .down: step(1)
        case .toggle: if let w = one { act(w.id) { try await $0.changeWatch(w.id, enabled: !w.enabled, floor: nil) } }
        case .floor: if let w = one { act(w.id) { try await $0.changeWatch(w.id, enabled: nil, floor: .some(WatchKeys.nextFloor(w.priority))) } }
        case .remove: break
        }
    }

    private func step(_ by: Int) {
        guard !watches.isEmpty else { return }
        let at = watches.firstIndex { $0.id == picked } ?? (by > 0 ? -1 : watches.count)
        picked = watches[min(max(at + by, 0), watches.count - 1)].id
    }

    /// y alone: the machine no longer reads it for you.
    private func removal(_ w: MachineSlackWatch) -> KeyPrompt {
        KeyPrompt.destroy(WatchTarget(id: w.id, name: w.label), question: "Stop watching \(w.label)?",
                          facts: [.init(label: "What it read", value: "Stays")], verb: "Remove", as: nil,
                          stillValid: { t in slack.machineWatches.contains { $0.id == t.id } }) { t in act(t.id) { try await $0.removeWatch(t.id) } }
    }

    private var teams: [(id: String, name: String)] { slack.machineWorkspaces.compactMap { w in w.team.map { ($0, w.name ?? $0) } } }

    private func row(_ w: MachineSlackWatch) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Image(systemName: Self.symbol(w.kind)).font(.system(size: 12)).foregroundStyle(.secondary).frame(width: 16).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(w.label).font(.system(size: 12.5)).lineLimit(1)
                        if teams.count > 1, let tag = teams.first(where: { $0.id == w.workspace })?.name { GitHubTag(text: tag) }
                    }
                    Text(Self.detail(w)).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                ChatValueMenu(label: "\(w.label) at least", value: w.priority.map { "≥ \($0.rawValue)" } ?? "no floor",
                              choices: [("No floor", MachineSlackPriority?.none)] + MachineSlackPriority.allCases.map { ("At least \($0.rawValue)", Optional($0)) }) { floor in
                    act(w.id) { try await $0.changeWatch(w.id, enabled: nil, floor: .some(floor)) }
                }
                .font(.system(size: 11.5))
                Toggle(isOn: Binding(get: { w.enabled }, set: { on in act(w.id) { try await $0.changeWatch(w.id, enabled: on, floor: nil) } })) { EmptyView() }
                    .toggleStyle(AccentSwitchStyle()).fixedSize().accessibilityLabel(w.label)
                Button { picked = w.id; keys.ask(removal(w)) } label: { Image(systemName: "trash").font(.system(size: 11)) }
                    .buttonStyle(.plain).foregroundStyle(.secondary).disabled(w.builtin).opacity(w.builtin ? 0.35 : 1)
                    .help(w.builtin ? "Off: a broadcast can only be switched off" : "Remove it (d)").accessibilityLabel("Remove \(w.label)")
            }
            if let problem, problem.id == w.id { failure(problem.text) }
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(picked == w.id ? SettingsTheme.accent.opacity(0.12) : .clear)
        .contentShape(.rect)
        .onTapGesture { picked = w.id }
    }

    private func act(_ id: String, _ what: @escaping (any SlackMachineActions) async throws -> Void) {
        problem = nil
        Task { if let why = await slack.watches(what) { problem = (id, why) } }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 12)).foregroundStyle(.secondary).padding(.horizontal, 14).padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading)
    }
    private func failure(_ text: String) -> some View {
        Text(text).font(.system(size: 11.5)).foregroundStyle(InspectorInk.removed).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
    }

    nonisolated static func symbol(_ kind: MachineSlackWatch.Kind) -> String {
        switch kind {
        case .usergroup: "person.3"
        case .broadcast: "megaphone"
        case .keyword: "text.magnifyingglass"
        case .channel: "number"
        case .unknown: "eye"
        }
    }

    /// "User group", "Word, in 2 channels", "Broadcast, built in".
    nonisolated static func detail(_ w: MachineSlackWatch) -> String {
        let kind = switch w.kind {
        case .usergroup: "User group"
        case .broadcast: "Broadcast"
        case .keyword: w.channels.isEmpty ? "Word" : "Word, in \(w.channels.count) channel\(w.channels.count == 1 ? "" : "s")"
        case .channel: "Channel"
        case .unknown: "Watch"
        }
        return w.builtin ? kind + ", built in" : kind
    }
}

/// A new watch: whose workspace, what it listens for, and its floor.
struct SlackWatchAddSheet: View {
    let slack: SlackInbox
    let teams: [(id: String, name: String)]
    let close: () -> Void
    @State private var team = ""
    @State private var kind = MachineSlackWatch.Kind.keyword
    @State private var word = ""
    @State private var floor: MachineSlackPriority?
    @State private var choices: [(id: String, label: String)] = []
    @State private var reading = false
    @State private var sending = false
    @State private var problem: String?
    /// The same press again after no answer is the same watch.
    @State private var key = UUID().uuidString

    var body: some View {
        GitSheetFrame(title: "Add a watch") {
            if teams.count > 1 {
                line("Workspace") { ChatValueMenu(label: "Workspace", value: teams.first { $0.id == team }?.name ?? "", choices: teams.map { ($0.name, $0.id) }) { team = $0 } }
            }
            line("Listens for") {
                ChatValueMenu(label: "Listens for", value: Self.title(kind), choices: Self.kinds.map { (Self.title($0), $0) }) { kind = $0 }
            }
            line("At least") {
                ChatValueMenu(label: "At least", value: floor?.rawValue ?? "No floor", choices: [("No floor", MachineSlackPriority?.none)] + MachineSlackPriority.allCases.map { ($0.rawValue, Optional($0)) }) { floor = $0 }
            }
            if kind == .keyword {
                TextField("A word or a phrase", text: $word).textFieldStyle(.roundedBorder).onSubmit { add(word.trimmingCharacters(in: .whitespaces), word) }
            } else if reading {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Asking Slack…").foregroundStyle(.secondary) }
            } else {
                HStack {
                    Text(choices.isEmpty ? "None found" : "\(choices.count) to pick from").foregroundStyle(.secondary)
                    Spacer()
                    ChatPickButton(title: "Pick", choices: choices, empty: "None found") { id, label in add(id, label) }
                }
            }
            GitSheetFailure(text: problem)
            HStack(spacing: 6) {
                Spacer()
                Button("Cancel", action: close).buttonStyle(InspectorButtonStyle(tone: .grey)).keyboardShortcut(.cancelAction)
                if kind == .keyword {
                    Button(sending ? "Adding…" : "Add") { add(word.trimmingCharacters(in: .whitespaces), word.trimmingCharacters(in: .whitespaces)) }
                        .buttonStyle(InspectorButtonStyle(tone: .primary)).disabled(sending || word.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .padding(.top, 4)
        }
        .onAppear { if team.isEmpty { team = teams.first?.id ?? "" } }
        .task(id: team + kind.rawValue) { await read() }
        .onChange(of: [team, kind.rawValue, word, floor?.rawValue ?? ""]) { _, _ in key = UUID().uuidString }
    }

    nonisolated static let kinds: [MachineSlackWatch.Kind] = [.keyword, .usergroup, .channel]
    nonisolated static func title(_ kind: MachineSlackWatch.Kind) -> String {
        switch kind {
        case .usergroup: "A user group"
        case .channel: "A channel"
        case .keyword: "A word"
        case .broadcast, .unknown: "A broadcast"
        }
    }

    private func line(_ label: String, @ViewBuilder _ value: () -> some View) -> some View {
        HStack { Text(label).foregroundStyle(.secondary); Spacer(); value() }
    }

    private func read() async {
        choices = []
        problem = nil
        guard kind != .keyword, !team.isEmpty else { return }
        reading = true
        var found: [(id: String, label: String)] = []
        let team = team, kind = kind
        let why = await slack.watches { machine in
            found = kind == .usergroup ? try await machine.usergroups(team).map { ($0.id, "@" + $0.handle) }
                                       : try await machine.channels(team).map { ($0.id, "#" + $0.name) }
        }
        guard !Task.isCancelled else { return }
        reading = false
        problem = why
        choices = found.sorted { $0.label < $1.label }
    }

    private func add(_ value: String, _ label: String) {
        guard !sending, !value.isEmpty, !team.isEmpty else { return }
        sending = true
        problem = nil
        let team = team, kind = kind, floor = floor, key = key
        Task {
            problem = await slack.watches { try await $0.addWatch(workspace: team, kind: kind, value: value, label: label, floor: floor, key: key) }
            sending = false
            if problem == nil { close() }
        }
    }
}
