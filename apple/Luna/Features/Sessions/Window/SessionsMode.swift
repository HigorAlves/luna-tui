import SwiftUI
import LunaDesign
import AppKit
import BuddyEngine

/// The window's Sessions mode: its sidebar, the thread or the hero, the composer's send and the session's inspector.
extension AgentsView {
    @ViewBuilder var sessionsSidebar: some View {
            #if APPSTORE
            ContentUnavailableView("Sessions need the direct build", systemImage: "terminal",
                                   description: Text("The App Store build cannot start other programs."))
            #else
            AgentSidebar(groups: groups, selected: $selected, query: $query,
                         onNew: { selected = nil }, onClose: { store.close($0) },
                         renaming: $renamingRow,
                         onRename: { source, name in rename(source, to: name) },
                         onFork: { if let id = store.fork($0) { selected = id.uuidString } },
                         draftPreview: { row in row == draftRow ? nil : drafts.preview(forRow: row) },
                         footer: sessionsFooter, page: page, onPage: { page = page == $0 ? nil : $0 }, onPickRow: { page = nil },
                         everything: flags.isOn(.sessionsPro) ? $everything : nil,
                         shelving: flags.isOn(.sessionsPro) ? SidebarShelving(
                            shelves: Dictionary(uniqueKeysWithValues: store.sessions.map {
                                ($0.id.uuidString, SessionShelves.Shelf(pinned: $0.pinned, snoozedUntil: $0.snoozedUntil, parked: $0.parked))
                            }),
                            pin: { store.pin($0, $1) }, snooze: { store.snooze($0, until: $1) }, park: { store.park($0, $1) }) : nil)
            #endif
    }

    @ViewBuilder var sessionsDetail: some View {
            #if APPSTORE
            WindowBand {
                Text("Sessions").font(.system(size: 13, weight: .semibold))
                Spacer()
            } trailing: {
                InspectorToggle(isOn: $inspector)
            }
            ContentUnavailableView("Agents need the direct build", systemImage: "terminal",
                                   description: Text("The App Store build cannot start other programs. Download Luna from the website to run Claude Code and Codex from here."))
            #else
            sessionDetail
            #endif
    }

    @ViewBuilder var sessionsInspector: some View {
        if let session, session.leads, flags.isOn(.sessionsPro) {
            // A coordinator's Work list in the inspector's place (Labs: Session tools).
            WorkPanel(session: session).id(session.id)
        } else if let session {
            #if !APPSTORE
            AgentInspector(session: session, onDraft: { draft = $0 }, onReview: { text, destination in
                await review(text, from: session.id, to: destination)
            }, onFork: { if let id = store.fork(session.id) { selected = id.uuidString } },
               onRename: { renaming = session.id }, onAutoName: { rename(.own(session.id), to: "") })
            // A fresh inspector per session: its tab, its pull request.
            .id(session.id)
            #endif
        } else if let terminalTask {
            #if !APPSTORE
            TerminalInspector(task: terminalTask).id(terminalTask.id)
            #endif
        } else {
            ContentUnavailableView("Nothing to inspect yet", systemImage: "sidebar.trailing",
                                   description: Text("Pick a session on the left, or start one: its changes, commands and facts show here."))
        }
    }

    var groups: [SessionGroups.Group] {
        let git = sessionContext
        let own = AgentSessionStore.listed(store.sessions), tasks = island.tasks
        return SessionGroups.make(own: own, terminal: tasks, names: island.sessionNames,
                                  nest: flags.isOn(.sessionsPro), branch: { folder in
            if let id = own.first(where: { $0.cwd.path == folder })?.agentSessionId, let c = git.contexts[id] { return c.branch }
            if let task = tasks.first(where: { $0.sessionCwd == folder }),
               let c = git.contexts[String(task.id.dropFirst("claude_".count))] { return c.branch }
            return nil
        }, pullRequest: { s in
            // The row's chip (Labs: Session tools): the poll's pull request for its branch, else the one linked.
            guard flags.isOn(.sessionsPro) else { return nil }
            if let id = s.agentSessionId, let pr = git.pullRequests[id] { return (pr.number, pr.checks) }
            return s.linkedPullRequest.flatMap { ComposerGit.pullRequestNumber(from: $0.absoluteString) }.map { ($0, nil) }
        })
    }

    var session: AgentSession? {
        guard let selected, let id = UUID(uuidString: selected) else { return nil }
        return store.sessions.first { $0.id == id }
    }

    /// The session whose thread is on screen: its turns are read as they end.
    var viewing: UUID? { mode == .sessions ? selected.flatMap(UUID.init(uuidString:)) : nil }

    var terminalTask: AgentTask? {
        guard let selected, selected.hasPrefix("claude_") else { return nil }
        return island.tasks.first { $0.id == selected }
    }

    /// A rename from the top bar, a sidebar row or the Session tab: a session
    /// Luna runs through the store (its name to the transcript), a terminal
    /// one through the mod as `/rename` (with no name, Claude Code names it).
    /// One name, everywhere it shows; a moment's toast offers Undo.
    func rename(_ source: SessionGroups.Row.Source, to name: String) {
        switch source {
        case .own(let id):
            guard let undo = store.rename(id, to: name), let now = store.sessions.first(where: { $0.id == id }) else { return }
            showToast(id: id, title: now.title, undo: undo)
        case .terminal(let taskId):
            let sessionId = String(taskId.dropFirst("claude_".count))
            let clean = SessionName.clean(name)
            HookServer.shared.send(.submit(clean.map { "/rename \($0)" } ?? "/rename"), to: sessionId)
            if let clean {
                island.sessionNames[sessionId, default: .init()].custom = clean
                showToast(id: UUID(), title: clean, undo: nil)
            }
        }
    }

    func showToast(id: UUID, title: String, undo: AgentSessionStore.RenameUndo?) {
        let toast = (id: UUID(), title: title, undo: undo)
        withAnimation(Motion.fade(reduceMotion)) { renameToast = toast }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(5))
            if renameToast?.id == toast.id { withAnimation(Motion.fade(reduceMotion)) { renameToast = nil } }
        }
    }

    /// Every session's words: typing shows the results in place of the session; an empty field goes back.
    func searchShows(_ q: String) {
        let typed = !q.trimmingCharacters(in: .whitespaces).isEmpty
        if everything, typed, flags.isOn(.sessionsPro) { page = .search }
        else if page == .search { page = nil }
    }

    /// The composer's text follows the pick (Labs: Session tools): the row left keeps what was
    /// typed in it, the row picked brings its own back. Off, one draft for every session, as before.
    func showDraft(for row: String?) {
        guard flags.isOn(.sessionsPro), row != draftRow else { return }
        draft = drafts.switching(from: draftRow, typed: draft, to: row)
        draftRow = row
    }

    /// The notch chat's Ask a session, once: Sessions on a new session in
    /// the project's folder, its words in the composer. Never sent from here.
    func takeCompose() {
        guard let ask = nav.takeCompose() else { return }
        mode = .sessions
        // What was typed in the session left stays its own; the words land in the hero's.
        if flags.isOn(.sessionsPro) { drafts.set(draft, forRow: draftRow); draftRow = nil }
        selected = nil
        newFolder = ask.folder
        draft = ask.text
        mentions = []
    }

    #if !APPSTORE
    /// A search hit's session, landed on its message (its turn's prompt).
    func openAt(_ hit: SessionSearch.Hit) {
        guard let id = UUID(uuidString: hit.entry), let s = store.sessions.first(where: { $0.id == id }) else { return }
        let at = hit.anchorIndex ?? hit.messageIndex
        if s.messages.indices.contains(at) { reveal = ThreadReveal(prompt: s.messages[at].id) }
        page = nil
        selected = id.uuidString
    }

    /// The sidebar's foot (Labs: Session tools).
    var sessionsFooter: [SessionsPageLink] {
        guard flags.isOn(.sessionsPro) else { return [] }
        return [SessionsPageLink(page: .previous, label: "Previous sessions", symbol: "clock.arrow.circlepath", count: store.previous.count),
                SessionsPageLink(page: .outside, label: "From Claude Code and Codex", symbol: "square.and.arrow.down",
                                 count: outside.hasRead ? outside.listed(skipping: lunasOwn).count : nil)]
    }

    /// The agents' ids of the sessions Luna has, open or in Previous: never listed as outside.
    var lunasOwn: Set<String> {
        Set(store.sessions.compactMap(\.agentSessionId) + store.previous.compactMap(\.agentSessionId))
    }

    /// Outside sessions shown in Luna; the last one picked opens.
    func showOutside(_ picked: [OutsideSession]) {
        let ids = picked.map { store.adopt($0) }
        if let last = ids.last { page = nil; selected = last.uuidString }
    }

    @ViewBuilder var sessionDetail: some View {
        if flags.isOn(.sessionsPro), page == .search, !query.trimmingCharacters(in: .whitespaces).isEmpty {
            SessionSearchView(query: query, model: searchModel, open: AgentSessionStore.listed(store.sessions), previous: store.previous,
                              outside: outside.listed(skipping: lunasOwn).map(\.entry),
                              onOpen: { openAt($0) },
                              onRestore: { hit in if let id = UUID(uuidString: hit.entry), store.restore(id) { openAt(hit) } },
                              onContinue: { hit in
                                  guard let o = outside.sessions.first(where: { $0.entry.id == hit.entry }) else { return }
                                  let id = store.adopt(o)
                                  openAt(SessionSearch.Hit(entry: id.uuidString, title: hit.title, folder: hit.folder, place: .open, source: hit.source,
                                                           role: hit.role, messageIndex: hit.messageIndex, anchorIndex: hit.anchorIndex,
                                                           number: hit.number, at: hit.at, score: hit.score, snippet: hit.snippet, marks: hit.marks))
                              },
                              onBack: { page = nil })
                .task { await outside.read(skipping: lunasOwn, ifOlderThan: 60) }
        } else if flags.isOn(.sessionsPro), page == .outside {
            OutsideSessionsView(reader: outside, skipping: lunasOwn, onShow: showOutside, onBack: { page = nil })
        } else if flags.isOn(.sessionsPro), page == .previous {
            PreviousSessionsView(previous: store.previous, keepDays: SessionsSettings.previousKeepDays(),
                                 onRestore: { id in if store.restore(id) { page = nil; selected = id.uuidString } },
                                 onDelete: { store.deleteForGood($0) },
                                 onBack: { page = nil })
        } else if let session {
            header(session)
            // The ticket this run is for, pinned: its phase, criteria and the machine's clocks (Labs: Session tools).
            if flags.isOn(.sessionsPro), let task = runs.task(forSession: session.id) {
                SessionTicketCard(pin: SessionTicket.make(task: task, board: boardStore.board, session: session.id, now: Date()),
                                  onOpen: { boardTask = task.id; mode = .board })
            }
            if flags.isOn(.sessionsPro), let terminal = TerminalViews.shared.open[session.id] {
                // The agent's own TUI on a PTY of its own; the composer waits until it closes.
                TerminalView(session: session, model: terminal, onClose: { TerminalViews.shared.close(session.id) }).id(session.id)
            } else if flags.isOn(.sessionsPro), case let runs = store.compared(with: session.id), runs.count > 1 {
                // One prompt on two engines: side by side; the composer talks to the column picked.
                CompareColumns(runs: runs, selected: session.id, onSelect: { selected = $0.uuidString })
            } else if flags.isOn(.sessionsPro), let open = subagentOpen, let entry = Subagents.find(open, in: session.messages) {
                SubagentThread(record: entry.record, agent: entry.agent, sessionTitle: session.title, onBack: { subagentOpen = nil })
                    .id(session.id.uuidString + open)
            } else {
                AgentThreadView(session: session, jumpTo: jumpTo, reveal: flags.isOn(.sessionsPro) ? reveal : nil,
                                awayFrom: flags.isOn(.sessionsPro) ? awayFrom : nil,
                                sessionTools: flags.isOn(.sessionsPro),
                                turnActions: flags.isOn(.sessionsPro)
                                    ? TurnActions(select: { selected = $0.uuidString }, draft: { draft = $0 },
                                                  quote: { words, reply in draft = QuoteDraft.adding(words, to: draft, reply: reply) }) : nil,
                                detail: Binding(get: { details[session.id] ?? .normal }, set: { details[session.id] = $0 })).id(session.id)
            }
            if flags.isOn(.sessionsPro), case let agents = Subagents.all(session.messages), !agents.isEmpty {
                SubagentStrip(agents: agents, onOpen: { subagentOpen = $0 })
                    .padding(.horizontal, 16).padding(.top, 6)
            }
            if flags.isOn(.sessionsPro), let side = store.aside(of: session.id) {
                SideQuestionPanel(side: side, onBringBack: { answer in
                    draft = SideQuestion.broughtBack(answer, into: draft)
                    store.discardAside(side.id)
                }, onDiscard: { store.discardAside(side.id) })
                .frame(maxWidth: 640)
                .padding(.horizontal, 16).padding(.top, 6)
                .transition(.opacity)
            }
            if flags.isOn(.sessionsPro), !session.plan.isEmpty {
                PlanStrip(steps: session.plan, working: session.isBusy).id(session.id)
                    .padding(.horizontal, 16).padding(.top, 6)
            }
            if flags.isOn(.sessionsPro), !session.queue.isEmpty {
                QueueChips(session: session).id(session.id)
                    .padding(.horizontal, 16).padding(.top, 6)
            }
            if !(flags.isOn(.sessionsPro) && TerminalViews.shared.open[session.id] != nil) {
            AgentComposer(draft: $draft, newKind: $newKind, newFolder: $newFolder, attachments: $attachments, session: session,
                          catalog: store.catalog,
                          onSend: send, onSteer: steer, onStop: { Task { await store.interrupt(session.id) } },
                          onModel: { m in Task { try? await store.setModel(m, for: session.id) } },
                          onMode: { m in Task { try? await store.setMode(m, for: session.id) } },
                          onEffort: { e in Task { try? await store.setEffort(e, for: session.id) } },
                          onNewSessionIn: { url in selected = nil; newFolder = url },
                          onNewSessionWith: { kind in selected = nil; newKind = kind; newFolder = session.cwd },
                          onLinked: { url in store.link(url, to: session.id) },
                          saver: Binding(get: { session.saver }, set: { store.setSaver($0, for: session.id) }), mentions: $mentions, unbound: $unbound,
                          sessionTools: flags.isOn(.sessionsPro),
                          onJump: { sid, prompt in reveal = ThreadReveal(prompt: prompt); selected = sid.uuidString },
                          onCompactThenSend: {
                              // `/compact` first; the message then waits for the turn after it.
                              Task { try? await store.send("/compact", to: session.id, steer: false); send() }
                          },
                          stash: $stash, stashRow: draftRow,
                          onNote: { store.setNote($0, for: session.id) },
                          onSendLater: { armed in store.arm(armed, for: session.id); draft = "" },
                          finishing: store.sessions.filter { $0.id != session.id && $0.isBusy }.map { ($0.id, $0.title) },
                          autopilot: [.claudeCode, .codex].contains(session.kind)
                              ? Binding(get: { session.autopilot }, set: { store.setAutopilot($0, for: session.id) }) : nil,
                          autopilotLog: session.autopilotLog,
                          boost: $boost,
                          onSecondOpinion: Boosts.secondOpinionEngine(for: session.kind).map { other in {
                              // A fork to the other CLI with the conversation; its question waits in the composer for your ↩.
                              guard let fork = store.fork(session.id, on: other) else { return }
                              // This session's draft kept as its own; the fork's box gets the question.
                              showDraft(for: fork.uuidString)
                              selected = fork.uuidString
                              draft = Boosts.secondOpinionPrompt
                          } })
            }
        } else if let terminalTask {
            WindowBand {
                VStack(alignment: .leading, spacing: 1) {
                    // The session's name (the user's, else Claude Code's), else its project's.
                    Text(island.sessionNames[String(terminalTask.id.dropFirst("claude_".count))].flatMap { $0.custom ?? $0.ai } ?? terminalTask.name)
                        .font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Label("In your terminal", systemImage: "terminal")
                        .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                        .help(terminalTask.sessionCwd ?? "")
                }
                Spacer(minLength: 8)
            } trailing: {
                InspectorToggle(isOn: $inspector)
            }
            TerminalThreadView(taskId: terminalTask.id).id(terminalTask.id)
            AgentComposer(draft: $draft, newKind: $newKind, newFolder: $newFolder, attachments: $attachments, session: nil,
                          catalog: store.catalog, terminalName: terminalTask.name,
                          onSend: send, onStop: {}, onModel: { _ in }, onMode: { _ in },
                          onTerminalCommand: { HookServer.shared.send(.submit($0), to: String(terminalTask.id.dropFirst("claude_".count))) },
                          mentions: $mentions, sessionTools: flags.isOn(.sessionsPro), stash: $stash, stashRow: draftRow)
        } else {
            WindowBand {
                Text("New session").font(.system(size: 13, weight: .semibold))
                Spacer()
            } trailing: {
                InspectorToggle(isOn: $inspector)
            }
            hero
        }
    }
    #endif

    #if !APPSTORE
    func header(_ session: AgentSession) -> some View {
        let task = runs.task(forSession: session.id)
        return SessionHeader(
            session: session,
            branch: session.agentSessionId.flatMap { sessionContext.contexts[$0]?.branch },
            ticket: task.map { (boardStore.board.displayId(of: $0) ?? $0.title, $0.title) },
            inspector: $inspector,
            renaming: Binding(get: { renaming == session.id }, set: { renaming = $0 ? session.id : nil }),
            onRename: { rename(.own(session.id), to: $0) },
            onTicket: { if let t = task { boardTask = t.id; mode = .board } },
            onFork: { if let id = store.fork(session.id) { selected = id.uuidString } },
            onSaveAsTask: {
                let t = runs.saveAsTask(session: session)
                boardTask = t.id; mode = .board
            },
            canSaveAsTask: boardStore.readOnly == nil,
            onCompact: flags.isOn(.sessionsPro) ? { Task { try? await store.send("/compact", to: session.id, steer: false) } } : nil,
            export: flags.isOn(.sessionsPro) ? SessionHeader.Export(
                save: { exporting = session.id },
                copy: { Pasteboard.copy(TranscriptMarkdown.markdown(session, options: .init())) },
                window: { SessionWindows.shared.open(session.id, title: session.title) }) : nil,
            closeWhenDone: flags.isOn(.sessionsPro)
                ? Binding(get: { session.closesWhenDone }, set: { store.closeWhenDone(session.id, $0) }) : nil,
            branches: flags.isOn(.sessionsPro) ? store.branches(of: session.id) : [],
            onBranch: { selected = $0.uuidString },
            onSideQuestion: flags.isOn(.sessionsPro) ? { draft = SideQuestion.command + " " } : nil,
            terminal: Self.terminalOffered ? SessionHeader.Terminal(refusal: TerminalSession.refusal(session),
                                                                  open: { _ = TerminalViews.shared.open(session) }) : nil)
    }

    /// The buddy waves, the greeting names the user and the hour, the composer asks.
    var hero: some View {
        let buddy = island.buddySettings.buddy
        return VStack(spacing: 14) {
            Spacer()
            BuddyPreviewView(buddy: buddy, state: .idle, command: wave)
                .frame(width: 96, height: 96)
                .onAppear { wave = PreviewCommand(kind: .wave) }
            VStack(spacing: 4) {
                Text(HeroGreeting.line(name: HeroGreeting.firstName(), hour: Calendar.current.component(.hour, from: Date())))
                    .font(.system(size: 22, weight: .semibold))
                Text(HeroGreeting.prompt(buddy: buddy.displayName, agent: newKind.displayName))
                    .font(.system(size: 13)).foregroundStyle(.secondary)
            }
            AgentComposer(draft: $draft, newKind: $newKind, newFolder: $newFolder, attachments: $attachments, session: nil,
                          catalog: store.catalog, hero: true,
                          onSend: send, onStop: {}, onModel: { _ in }, onMode: { _ in }, newModel: $newModel, newEffort: $newEffort, newMode: $newMode,
                          newEngine: $newEngine, saver: $newSaver, mentions: $mentions, compareWith: $compareWith,
                          coordinator: $newCoordinator, unbound: $unbound,
                          sessionTools: flags.isOn(.sessionsPro), stash: $stash, stashRow: draftRow)
            HStack(spacing: 8) {
                ForEach(HeroGreeting.suggestions(for: newFolder), id: \.self) { s in
                    Button(s) { draft = s }.buttonStyle(.bordered).controlSize(.small)
                }
            }
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    /// A review from the inspector, where the user sent it: into this session
    /// (now or next turn, or for a subagent it starts), or a fork of it.
    /// True once it was sent; the inspector keeps the review until then.
    func review(_ text: String, from id: UUID, to destination: ReviewDestination) async -> Bool {
        var target = id
        if destination == .fork, let forked = store.fork(id) {
            target = forked
            selected = forked.uuidString
        }
        do {
            try await store.send(text, to: target, steer: destination.steers)
            return true
        } catch {
            show(error, title: "Could not send")
            return false
        }
    }

    /// Why `/btw` can't be asked here, said as an error is.
    struct SideRefusal: LocalizedError {
        let why: String
        var errorDescription: String? { why }
    }

    func show(_ error: Error, title: String) {
        errorTitle = title
        self.error = error.localizedDescription
    }

    func steer() { send(steer: true) }

    func send() { send(steer: false) }

    func send(steer: Bool) {
        let typed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else { return }
        let attached = attachments
        let picked = mentions
        // An attached image goes as an image (Labs: Session tools); other files as their paths.
        let images = flags.isOn(.sessionsPro) ? attached.filter(SessionImages.isImage) : []
        let text = Attachments.compose(text: typed, attachments: attached.filter { !images.contains($0) })
        // The field empties as the message goes; a message that did not go
        // comes back to it with its files and mentions (unless something new was typed), and says why.
        func giveBack(_ error: Error, title: String) {
            if draft.isEmpty { draft = typed; attachments = attached; mentions = picked }
            show(error, title: title)
        }
        if let session, flags.isOn(.sessionsPro), let question = SideQuestion.parse(typed) {
            // `/btw`: a read-only fork answers beside the thread; the turn under way goes on.
            let kept = SideQuestion.kept(session.messages, busy: session.isBusy)
            if let why = SideQuestion.refusal(kind: session.kind, hasConversation: !kept.isEmpty) {
                show(SideRefusal(why: why), title: "Could not ask")
                return
            }
            draft = ""
            Task {
                do { try await store.askAside(question, from: session.id) }
                catch { giveBack(error, title: "Could not ask") }
            }
            return
        }
        if let session {
            guard Self.canSend(draft: draft, status: session.status) else { return }
            draft = ""; attachments = []; mentions = []
            // A boost adds its line to this message only.
            let text = flags.isOn(.sessionsPro) ? Boosts.apply(boost, to: text) : text
            boost = nil
            // The tickets your words name, and the one they bind (Labs: Session tools).
            let work = StartWork.plan(typed, picked: picked, unbound: unbound, kind: session.kind)
            unbound = []
            Task {
                // What each `@` names goes to the agent after the words; the thread shows the words.
                let named = await MentionSources.prepare(text, picked: picked, folder: session.cwd, kind: session.kind, session: session.id)
                do { try await store.send(text, to: session.id, steer: steer, context: named.context + StartWork.context(work.binds), mentions: named.mentions, images: images, naming: work.naming, binding: work.binds) }
                catch { giveBack(error, title: "Could not send") }
            }
        } else if let terminalTask {
            // Queued by the mod until the terminal session is idle, like the island's composer;
            // the prompt has no room apart from the words, so what the mentions name follows them.
            draft = ""; attachments = []; mentions = []
            let sid = String(terminalTask.id.dropFirst("claude_".count))
            let folder = terminalTask.sessionCwd.map { URL(fileURLWithPath: $0) }
            Task {
                let named = await MentionSources.prepare(text, picked: picked, folder: folder, kind: .claudeCode)
                HookServer.shared.send(.submit(text + named.context + SessionImages.footer(images)), to: sid)
            }
        } else if let folder = newFolder, flags.isOn(.sessionsPro),
                  let engines = CompareRun.engines(newKind, compareWith) {
            // One prompt, two engines, each in its own worktree: side by side.
            draft = ""; attachments = []; mentions = []; compareWith = nil
            Task {
                do {
                    let named = await MentionSources.prepare(text, picked: picked, folder: folder, kind: engines[0])
                    let ids = try await CompareRunner.start(text, folder: folder, engines: engines, context: named.context)
                    if let first = ids.first { selected = first.uuidString }
                } catch { giveBack(error, title: "Could not compare") }
            }
        } else if let folder = newFolder {
            draft = ""; attachments = []; mentions = []
            let kind = newKind
            let engine = newEngine.flatMap { $0.agentKind == kind ? $0 : nil }
            // A coordinator (Labs: Session tools): told its role after the words, its tools listed by it.
            let leads = flags.isOn(.sessionsPro) && newCoordinator && AgentComposer.offersCoordinator(kind)
            newCoordinator = false
            let work = StartWork.plan(typed, picked: picked, unbound: unbound, kind: kind)
            unbound = []
            Task {
                do {
                    // "No project": its own folder is made now, with the first message.
                    try ProjectPicker.prepare(folder)
                    let id = try await store.open(kind: kind, cwd: folder, model: newModel ?? SessionsSettings.defaultModel(kind),
                                                  mode: newMode ?? SessionsSettings.defaultMode(kind), harness: engine, leads: leads)
                    if let effort = newEffort ?? SessionsSettings.defaultEffort(kind) { try await store.setEffort(effort, for: id) }
                    store.setSaver(newSaver, for: id)
                    selected = id.uuidString
                    let named = await MentionSources.prepare(text, picked: picked, folder: folder, kind: kind)
                    try await store.send(text, to: id, context: named.context + StartWork.context(work.binds) + (leads ? CoordinatorTools.leadContext : ""),
                                         mentions: named.mentions, images: images, naming: work.naming, binding: work.binds)
                } catch {
                    giveBack(error, title: "Could not start")
                }
            }
        }
    }
    #endif
}
