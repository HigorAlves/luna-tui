# Features/Board

The one board (Luna Plan): tasks, the eight stages, Today, rituals, clocks and budgets, filters, plan clock, the board on the Luna machine, and the board's window views and Settings pane.

## Files

### Live/
- `AcceptanceWriter.swift`
- `BoardHotkey.swift` — ⌘⇧B: Luna's window from any app
- `BoardMachineFacts.swift`
- `BoardNavigator.swift` — + the band: Board · Today; takes Jira, Git, the board, the calendar and PlanSay in init, so a view asks it (`events(on:)`, `say`) and never reaches a `.shared`
- `BoardPlanUndo.swift`
- `BoardStore.swift` — one board in LunaStore, a record per task; the old per-project JSON imported once
- `CreateAndTriage.swift` — New task's Create and triage and Jira's Import and triage: the machine's Start
- `PlanClock.swift` — the one timer; PlanClock and PlanSay take the store, the island, schedules, flags and the engine in init
- `ProjectFolders.swift` — a project's folder, per Mac
- `RepoDiscovery.swift` — the repositories under one root on this Mac, for New project: names, remotes, branches, last change; never watched
- `RunController.swift` — Start, the queue, a run's state and comments, replies, a harness's reports

### Live/Machine/
- `CardThumbs.swift`
- `LegacyBoardExport.swift` — the retired board, written out once
- `MachineBacking.swift` — the mirror, edits and conflicts; keeps the board for the next launch a while after it changes, off the main thread
- `MachineBoard.swift` — wires the store, the reports and the sessions to the machine
- `MachineBoardChanges.swift` — a change as its requests
- `MachineBoardClient.swift`
- `MachineBoardLocal.swift` — this Mac's part: a session's run choices
- `MachineBoardMap.swift` — a ticket as a card; `Made` keeps those whose parts didn't change
- `MachineReports.swift` — a session's, in the outbox
- `MachineTicketsSource.swift` — where it reads
- `TicketArtifacts.swift` — its evidence files, gone as it closes
- `TicketVerbs.swift` — what each verb asks first
- `TicketWorkspace.swift` — a ticket's page at work

### Logic/
- `BoardClocks.swift`
- `BoardFilters.swift` — the Filter menu's categories: options, values, live counts
- `BoardLogic.swift` — the pure decisions: date columns, rollover, recurrence, capacity, run state
- `ReviewWords.swift` — a review gate's words and where a comment sits: the patch hunk round a line, the verdict, counts, the confirm's facts, the gate's own button
- `BoardModels.swift` — Board, BoardTask, BoardProject, BoardRun, BoardComment, recurrences
- `BoardSettingsRules.swift` — what a setting may be: planning before noon, the day's end after its start, the workday's grid
- `BoardStage.swift` — the eight fixed stages: group, purpose, Start prompt; a saved column's stage
- `CaptureParser.swift` — #label @project =45m tomorrow
- `DayPlanner.swift`
- `Rituals.swift` — the rituals' decisions, pure: steps, the buddy's lines, the hour's ritual and prompt, the week's load
- `TimeInsights.swift` — Usage's Time card
- `TicketParts.swift` — a split ticket's parts, pure: in part order, each with its repository, state, PR and the parts it waits for
- `TodayPlan.swift` — Today's decisions, pure: the week, Not planned by stage, now · later · earlier · no time, the band's lines

### Settings/
- `BoardClocksSection.swift` — its Clocks: the machine's SLA gate and cycle
- `BoardLabelsSection.swift` — colour, rename, delete
- `BoardSettingsPane.swift` — Settings → Harness → Tickets & Planner: the rituals, your day with its time zone, rollover, the timebox, features, bound to the machine

### Window/
- `BoardCardView.swift` — one line about now, chips, the phase bar, Start as a play icon, the footer band: the ask in words with a go-arrow, or Allow/Deny as icons; PriorityGlyph
- `BoardColumnView.swift` — a stage at 150 pt: its count, quick add in Intake, Done's rail
- `BoardDisplayMenu.swift`
- `BoardFilterMenu.swift` — the study's Filters: the filter bar's tokens, the Filter menu, Save as view
- `BoardKeys.swift` — + the Inbox's chip keys
- `BoardMachineKeys.swift`
- `BoardSidebar.swift`
- `BoardTaskInspector.swift` — beside the board
- `BoardTaskPage.swift` — the full page, in place of the board, ⌘↩
- `BoardView.swift` — Board: the eight stages under Plan · Make · Ship; Today: TodayView; the band, the bulk bar, Plan my day
- `ClockViews.swift` — BudgetRow
- `DescriptionEditor.swift`
- `LiveBand.swift`
- `NewProjectSheet.swift` — Sessions' Open project: the repositories found, the machine's projects marked
- `NewTaskSheet.swift` — the study's New task: lands in Intake, Quick Capture's tokens in the title, the task's chips, criteria and subtasks, the agent's row; Create, or Create and triage
- `RitualView.swift` — the study's Rituals: Plan the day and Shut down as a mode of Today, the band's steps, the buddy's question, the step beside Not planned and the timeline
- `TaskParts.swift` — TaskWords, the chips and pickers, GreenCheckboxStyle, CommentRow
- `TaskSheetParts.swift` — the sheet's pieces, Jira's Import sheet's too
- `TimeboxRail.swift` — the day over the calendars, drawn as Calendar draws them; tasks white; Plan my day dashed
- `TodayView.swift` — the study's Today: Not planned by stage, the week strip, the day's capacity and rows, Now with Focus

### Window/Ticket/
- `TaskBodySections.swift` — description, criteria "3 of 4" with passed-in, subtasks
- `TaskJourneyView.swift` — the eight stages and their time
- `TaskRailViews.swift` — the chips, the live-run card and strip, the Properties · Agent · Links · Clocks rail
- `TaskTabViews.swift` — activity, comments and their box; tests, the live pull request, engines
- `TaskTimelineViews.swift` — Stages only | Everything, the time rail, the inspector's summary
- `TaskWideViews.swift`
- `TicketPage.swift` — the shell: band, title, keys, the tabs (Detail first: the ticket's own text); `compact` is the inspector
- `TicketPageParts.swift` — the decision bar, conflicts, references, prompts
- `TicketReviewViews.swift` — the review a gate would post: the verdict chip, the body (three lines, Read all), each line comment as a card under its hunk, the replies; Edit, Remove, Restore
- `TicketSectionViews.swift` — the machine's other sections as tabs: Result, Question, Stopped, Design, Evidence, Runs, Changes
- `TicketPlanViews.swift` — the plan, one layout for Review and Plan (brief and guardrails, criteria, steps, history; code map, risk and approvals, triage record; at the gate also what to look at first, each criterion's scenarios and the checks), the Tests tab's cases by criterion; `TicketPlanWords`
- `TicketSuggestionCard.swift` — triage's suggested hours and labels while some wait to be taken: Accept, a check per value, Dismiss; never applied by itself; TicketHints: its words, the card's chip, "N comments since this plan"

## Notes carried from the old map

Each block is the old Map entry that described this area; a name in it may now sit in a neighbouring folder of the same feature.

```
    Views/Board/                the one board (Luna Plan), as the Luna UI Study's Board page draws it: BoardView (Board: the eight stages
                                under Plan · Make · Ship; Today: TodayView; the band, the bulk bar, Plan my day) + BoardFilterMenu (the
                                study's Filters: the filter bar's tokens, the Filter menu, Save as view) + BoardDisplayMenu,
                                BoardColumnView (a stage at 150 pt: its count, quick add in Intake, Done's rail),
                                BoardCardView (one line about now, chips, the phase bar, Start as a play icon, the footer band: the ask in words with a go-arrow, or Allow/Deny as icons;
                                PriorityGlyph) + LiveBand, TodayView (the study's Today: Not planned by stage, the week strip, the
                                day's capacity and rows, Now with Focus) + TimeboxRail (the day over the calendars, drawn as Calendar
                                draws them; tasks white; Plan my day dashed), the task as the study draws it:
                                BoardTaskInspector (beside the board) and BoardTaskPage (the full page, in place of the board, ⌘↩): both hosts of one
                                TicketHost (Ticket/), over TaskParts (TaskWords, the chips and pickers, GreenCheckboxStyle, CommentRow),
                                + EngineMenus (RunEngineLabel, the composer's engine rows)
                                + DescriptionEditor, ClockViews (BudgetRow), MachineConnectCard (Views/Machine: the one "Connect a Harness" state, for the board, Today, the Inbox, Git, Jira, Slack, Harness mode and the Machine group's panes),
                                AppleStartSheet (the gate's question at Start on a big ticket for Apple),
                                NewTaskSheet (the study's New task: lands in Intake, Quick Capture's tokens in the title, the task's chips,
                                criteria and subtasks, the agent's row; Create, or Create and triage) on TaskSheetParts (the sheet's pieces,
                                Jira's Import sheet's too), NewProjectSheet (Sessions' Open project: the repositories found, the machine's projects marked), RitualView (the study's Rituals: Plan the day and Shut down as a mode of
                                Today, the band's steps, the buddy's question, the step beside Not planned and the timeline),
                                BoardSidebar, BoardKeys (+ the Inbox's chip keys), InboxExtraTab (another source's tab and its keys),
                                InboxPane (the Inbox's pane as five layers: the decision with its verbs once, what each verb does, the facts, the evidence of its kind (a plan, what a run said, a pull request's checks, review, merge, threads and files), and a context rail with properties and a quiet Activity; the column is 780 to 880 pt, the rail beside it from 1100 pt; `InboxMachine.layers` words it, derived in the app),
                                InboxMachineView (the Inbox while the machine works it out: the digest's strip, the source chips, the stream's lanes and the picked row's pane, the registry's keys,
                                InboxResultsCard) + InboxDigestView (DigestView's groups),
                                InboxSlackView (the Inbox study's Slack screen: the list, the thread, the reply box, the foot; SlackOfflineCard),
                                SlackMachineSheets (the machine's Slack: a ticket from a thread, its watches and a new one),
                                InboxTeamsView (the study's "Inbox → Teams": the list with Teams' flags, the post with its replies under a rule or
                                the chat, the same-ask band, the reply box, the foot; InboxTeamsKindChip, InboxTeamsSegment), both built from
                                InboxChatParts (ChatAvatar, ChatPriorityBadge, ChatClockPill, ChatGroupHeader, ChatListRow, ChatMessageRow,
                                ChatThreadHeader, ChatReplyBox, ChatFoot, ChatOfflineCard, ChatListNote, ChatUndoToast)
```

```
    Services/Board/             BoardModels (Board, BoardTask, BoardProject, BoardRun, BoardComment, recurrences),
                                BoardStage (the eight fixed stages: group, purpose, Start prompt; a saved column's stage),
                                BoardFilters (the Filter menu's categories: options, values, live counts), TodayPlan (Today's
                                decisions, pure: the week, Not planned by stage, now · later · earlier · no time, the band's lines), Rituals (the
                                rituals' decisions, pure: steps, the buddy's lines, the hour's ritual and prompt, the week's load),
                                BoardClocks + BoardBudget (the study's clocks and budgets, pure: computed when shown, never stored),
                                BoardSettingsRules (what a setting may be: planning before noon, the day's end after its start, the workday's grid),
                                BoardLogic (the pure decisions: date columns, rollover, recurrence, capacity, run state), BoardStore (one board
                                in LunaStore, a record per task; the old per-project JSON imported once), ProjectFolders (a project's folder,
                                per Mac), RunController (Start, the queue, a run's state and comments, replies, a harness's reports),
                                CreateAndTriage (New task's Create and triage and Jira's Import and triage: the machine's Start), RepoDiscovery (the repositories
                                under one root on this Mac, for New project: names, remotes, branches, last change; never watched),
                                CaptureParser (#label @project =45m tomorrow), DayPlanner + PlanSuggestions, TimeInsights (Usage's Time card),
                                PlanClock (the one timer) + PlanSay (the buddy's nudges, held) + PlanHotkeys (⌃⌥Q), BoardNavigator
                                (+ the band: Board · Today), Inbox (pure: what this Mac holds for you on the machine's board, the counts, the old view; its
                                live facts from RunController and HookServer's queuemachine'spull requests), InboxNeeds (what needs you, cached once per change: the badge's, the header's, Up next's), InboxDeck (the notch's Inbox at work:
                                the queue cached per change of its sources (`entries()`, with the asks only the terminal can answer), the visit,
                                its keys while it shows or a waiting session docks its card (InboxCardKeys), every button's one path, Inbox zero's beat), InboxSlack (Slack's tab, pure: its
                                InboxMachine (what the Luna machine lists, in both builds; who reads what, the splits, where each
                                item opens, the digest's line, marks, approve all) + InboxMachineVerbs (what is asked first) + InboxSay (its notices, the
                                buddy's line, each once),
                                count and red, the groups and rows' words, the thread's, the reply box, the foot's offers, snooze rows, the
                                sidebar's line, the machine's ticket; InboxSlackPane, the tab's state in memory),
                                InboxTeams (Teams' tab, pure: the same, plus the segment's counts, the post's layout, same ask in two tools and
                                its links, the other tool as a ChatAskSource; InboxTeamsPane), InboxChat (what the two share, pure: badge, clock, tile colour, groups, the next row,
                                times, Make a ticket or Open ticket, snooze rows, the sidebar's foot, the keys), InboxSlackAsks (the machine's Slack items and inbox as Teams' other tool: `InboxChat.sameAskSource`)
```

```
    Services/Board/Machine/     the board on the Luna machine, its only backing: MachineBacking (the mirror, edits and conflicts), MachineBoardMap (a ticket as a card),
                                MachineBoardChanges (a change as its requests), MachineBoardLocal (this Mac's part: a session's run choices), LegacyBoardExport (the retired board, written out once), MachineTicketsSource (where it reads), MachineReports (a session's, in the outbox),
                                MachineBoard (wires the store, the reports and the sessions to the machine), TicketVerbs (what each verb asks first), ReviewEditor (what you changed in the review a gate would post, in memory), TicketWorkspace (a ticket's page at work), TicketArtifacts (its evidence files, gone as it closes)
```

```
    Services/Board/BoardMachineFacts what the machine says of a ticket, on its card
```

```
    Views/Board/Ticket/         a ticket as the Luna UI Study's TaskDetail + TaskTimeline (the page) and TaskInspector + TaskInspectorTimeline (beside the board):
                                TicketPage (the shell: band, title, keys, the tabs; `compact` is the inspector), TaskJourneyView (the eight stages and their time),
                                TaskRailViews (the chips, the live-run card and strip, the Properties · Agent · Links · Clocks rail), TaskBodySections (description,
                                criteria "3 of 4" with passed-in, subtasks), TaskTimelineViews (Stages only | Everything, the time rail, the inspector's summary),
                                TicketSuggestionCard (triage's suggested hours and labels while some wait to be taken: Accept, a check per value, Dismiss; never applied by itself; TicketHints: its words, the card's chip, "N comments since this plan"),
                                TaskTabViews (activity, comments and their box; tests, the live pull request, engines), TicketPageParts (the decision bar, conflicts,
                                references, prompts), TicketPlanViews (Review and Plan), TicketSectionViews (the machine's other sections as tabs: Result, Question, Stopped, Design, Evidence, Runs, Changes)
```

```
    Views/Board/BoardMachineKeys the machine board's keys (BoardKeyed), its questions and refusals (BoardAnswers), the Inbox's own read failing (BoardOfflineCard), a ticket as page or inspector (TicketHost)
```

```
    Services/Board/BoardPlanUndo what a kept day plan changed, for its one Undo
```


## Rules that belong here

Moved from the root CLAUDE.md, which keeps a pointer.

### The board and the plan
- Priority leads (the study's Priority page): `PriorityGlyph` opens every card, row and the task; each stage orders by priority, then your order inside a level (`BoardViewOptions.Order.priorityFirst`, the default; Manual stays in Display); 1–4 and 0 set it on the focused card or the selection; Start's queue takes the most pressing ticket first.
- Filters follow the study's Filters page: several values in a category widen, categories narrow (`BoardLogic.Filter`, sets; `BoardFilterCategory`); every active one is a token under the band, its value opening its category; counts are what is left with the rest applied, computed when the menu shows. A sidebar view is a named filter (`Filter.view`): one token; touching a token leaves the view. "Waiting on you" is no sidebar view any more: a filter or saved view naming it opens the Inbox (`Inbox.opensInbox`), and the name stays reserved. Save as view keeps the tokens, never the search, in `Board.savedViews` (state JSON, no CloudKit change). The menus, switches and chips are ours in the accent, never a stock `Picker`, `Menu` or switch.
- Today follows the study's Today page: one day at a time (the week strip picks it, today by default), Not planned by stage on the left (Plan first), the day's cards as Now, Later, Earlier and No time (`TodayPlan.rows`: now from the clock when something redraws, never a timer of its own), the timeline on the right. A drop on a day of the strip plans the card there, on Not planned takes it off its day; neither moves its stage. A card left open on an earlier day is carried onto today with no time (its old time is stale); one block length for the list, the timeline and a drop (`BoardLogic.blockMinutes`). A drag that can reach the timeline says what it carries (`BoardNavigator.dragging`: a card or a template), so its preview has its title and length. The filter bar narrows all three panes and the band's line; the calendar's events are never filtered, and a day outside the calendar's two weeks is read once when shown (`CalendarService.events(on:)`), never watched. Plan my day is the band's, and plans today; its right-click estimates today's tasks.
- The rituals follow the study's Rituals: Plan the day (Review yesterday, Choose today, Fit the week, Timebox) and Shut down (What you did, What's left, Tomorrow) are a mode of the window (`BoardNavigator.ritual`, `RitualView`), never a sheet: the band becomes the steps, the center the step, Not planned and the timeline stay live beside it; every change is made to your real tasks as you go, and leaving keeps them and the step for that day (⌘⇧P, anywhere in the window, comes back to planning). A ritual's day is stamped as it opens (`BoardNavigator.open`, `ritualDay`): one finished after midnight marks the evening's day, and its steps read that day. Its ⌘↩ and esc are taken by the ritual itself while it has the keys, never as window-wide shortcuts (the inspector's editor keeps its own ⌘↩). Review yesterday counts what rollover carried off yesterday (`BoardTask.lastRoll`). Nothing moves a card but your click. The band shows one ritual button, the one the hour asks for (`Rituals.offered`: planning until noon, a `PlanClock` boundary, shutdown from its hour), and a quiet one reaching both when the hour offers none; Today prompts once at the ritual's hour (`Rituals.prompt`), and done or Not today puts it away for the day (`BoardSettings.plannedOn` / `shutDownOn`, state JSON). Start the day offers the first block's Focus in the notch through `PlanSay`; once shut down, the plan's lines stay quiet until the next day (agents still ask).
- One board (`Board`): the Luna machine's tickets and planner and nothing else. Its columns are the machine's eight stages (`BoardStage`: Intake, Triage, Plan · Build, Verify, Evidence · Ship, Done, under the headers Planning, Make, Ship), never added, renamed, reordered or removed; "Plan" is the third stage everywhere, there is no "Approved". With no machine set up (`Board.hasMachine` false), the machine down, or the board's own read failed (`BoardMachineState.failure`, never while it is reading), the board, Today and the Inbox are one full page (`HarnessGate`, `HarnessUnavailable`, docs/notch/MACHINE.md): "Connect a Harness" with the way to Settings → Integrations → Harness and, once, "Export my old board" (`LegacyBoardExport`: the SwiftData records of the board this Mac kept before, `BoardTaskRecord` and `BoardStateRecord`, are only read, written out as saved, never changed or deleted); focus, the calendar and sessions work without it. Luna keeps no copy of its own rules: rollover, recurrences, numbers, auto-approval, clocks, budgets and GitHub's and Jira's tickets are the machine's; Luna draws them. What is Luna's alone is stored on the machine as data it never reads: a project's run choices, the board's view and folded stages (the planner's and a project's `client`), focus blocks (`focus_block`) and the manual order of each stage's cards (`board_order`, one row per stage for all projects, the same id on every Mac; `BoardLogic.arranged`).
- A project switched off on the Harness (its `active` false, Settings → Harness → Projects) is `BoardProject.paused`: its tickets leave the board and Today until it is picked in the Filter, where it reads "(paused)", and New task, quick add and the sidebar don't offer it; nothing of it is moved or deleted, and the Harness lists nothing of it in the Inbox.
- The board's flow is the machine's, as the TUI draws it: its `moves` and `actions` (read on each ticket) decide everything. A card is dropped only where a move says allowed: today a draft in Intake to Triage (the machine's start) and to Done (cancel, after `y`, shown on the Done card as Cancelled); every other drop is refused with the machine's reason (`BoardLogic.moveRefusal`, `MachineBacking.place`), and a drag inside a stage is only your order (`board_order`). The route takes `{ to, confirm? }` only. `a` and the card's Start do the same as the Triage drop. A gate's decision (Approve, send back with a note the action's `needsReason` asks for, reject), a session's release, hand-off and finish are the ticket's actions and keys, never a drag (`BoardStore.approve` opens the ticket). New cards (capture, quick add, templates, duplicates, repeats, calendar events) are made on the machine and land in Intake.
- Start is only ever the user's click (`RunController.start`) — one exception, and nothing wider: a session started by a schedule the user set (Settings → Sessions → Schedules, Labs `sessionTools`: Agents Luna runs, armed sends and Schedules), an ordinary session, never a ticket's run. Start asks the machine (the ticket's `start` action, as a drop on Triage); "Start on this Mac" (`RunController.startHere`) is a session of this Mac that takes the machine's ticket (`take_session`), in the ticket's project folder on this Mac (`ProjectFolders`, never synced), direct build only. A run is an ordinary session started with `LUNA_TASK`, `LUNA_TASK_TOKEN`, `LUNA_TICKET`, and the first prompt is the recipe's (`HarnessPrompt.start`): there are no per-stage Start prompts.
- A ticket waiting on you tells its agent the job (`BoardLogic.job`: review, failing checks, review comments, conflicts; never merge).
- A harness reports, it never decides: the four ticket tools and `/v1/tasks` routes (`docs/notch/HARNESS.md`) only comment, set a run's state and phase, tick a subtask, read the ticket, and only for the token's own ticket. Nothing there approves, answers, starts, stops or moves a ticket to Done; done moves a ticket only by its recipe (`doneWhen`) and the project's rules. A recipe is data: unknown placeholders are refused, nothing in it runs. The recipe sheet marks an unknown one in place with its nearest fix and Save waits; a plugin's or a built-in recipe is read only (Edit a copy makes a `user.` one beside it); Needs a plugin is picked from Claude Code's installed plugins (Luna's own mod never), one at most, checked at Start only on Claude Code.
- The Inbox from the Luna machine (`InboxMachine`, `MachineInboxDomain`, `InboxSay`): a connected machine serves it, as nothing of Luna's writes here. What the machine reads is listed by the machine alone and only then: tickets, budgets and Jira stops once it keeps the board, pull requests once it reads GitHub, Slack once it reads Slack (`InboxMachine.Reads`); its drafts, base images and logins always. What this Mac still reads it still derives itself, never both. Held requests of this Mac's sessions and Teams stay local, HookServer's first, under Review. Down, what was read stays, said, nothing can be changed and nothing local comes back. The splits are Approve, Review, Failed, Stale, All, then Slack's and Teams' tabs; the digits follow the screen. A gate is answered in the window's Inbox by the ticket's one path (`TicketVerbs`), from the notch and Home only by opening its ticket. `A` lists every gate one yes answers (`gate.together`), says what a release merges, and takes y alone; each row's answer is shown. An action that is off carries the machine's reason. Snooze and done are `PATCH`es on the item's `rev`; a 409's item is adopted and said. A notice is said once, from its item as it is now, through `ChatSay`'s rules (`ChatSay.saysOwn`: GitHub's and Slack's own lines rest for what the machine reads, unless the machine says it makes no notices); the first start at a machine is silent, the last heard is kept per Mac and machine (`Preference.machineNotices`, ids only), and a line is dropped once its item is gone. The log has an item's key, never its words; no item is kept on disk. The digest shows in the notch only once it was marked seen before, and goes only when marked seen. Notices are turned on and muted on the machine from Settings → Harness alone.
- Inbox → Slack follows the Inbox study's Slack screen (`InboxSlack`, pure; `InboxSlackPane`; `InboxSlackView`; `docs/notch/AGENTS.md` §3b): drawn from the Luna machine's Slack alone, a tab with its open count (red with a P0 or something past its reply time) joining All (the badge, the header and Up next take only what asks you); with no machine set up the tab is the one "Connect a Harness" state (`MachineConnectCard`) and nothing else of Slack is drawn; "Inbox · Slack" and the headline with Refresh (the machine reads now) while it shows; the sidebar's "Slack live · host". Its keys are the registry's (`SlackKeys`), never a monitor of its own. It decides nothing and has no path of its own: Reply and Send nudge are `SlackInbox.reply` (asked of the machine), only from the button or ⌘↩ typed in the reply box itself (`InboxChat.sendsOnKey`; never a window-wide shortcut), never a draft sent by itself (the machine's draft only fills the box, as a suggestion you can clear); Done, Undo, Snooze, a priority, a kind and what it is about are asked of the machine; Make a ticket opens the machine's ticket sheet (`SlackTicketSheet`) and only Create makes it, in the machine's backlog (`TaskSource.slack`, which never auto-approves). The thread is read from the machine when its row is picked (`SlackInbox.readThread`) and held only while shown (another pick or leaving the tab drops it); what you write is held per item in memory, until the item is done, the machine goes or the window closes; nothing of a message is written by the tab. Failing, the tab says why in Git's and Jira's voice with Open Settings → Chat → Slack.
- The Inbox follows the Inbox study (`InboxMachineView`; `Inbox`, pure, for what this Mac holds; `docs/notch/AGENTS.md` §3b): its own mode of the window (third in the switch, `tray`, its count on the glyph; I and ⌘3), one stream (the Inbox Redesign Study's Option A) with source chips (`InboxMachine.Source`: All, Tickets, PRs, Setup, then Slack's and Teams' own views), the groups Needs you and Waiting, late and pressing first, and the picked row's pane; this Mac's held asks are tickets in it (`Inbox.asks`). It decides nothing and has no path of its own: the machine's actions (`InboxMachineVerbs`) and the notch's cards (`HookServer.answerQuestion` / `decide`). What needs you is one rule (`Inbox.needsYouCount`), read from one cache (`InboxNeeds`) by the band's badge, the header and Home's Up next, which opens the oldest item's tab. There is no local Approve/Failed/Stale derivation, Approve all sheet or Inbox clock: those are the machine's.
- Inbox → Teams follows the study's "Inbox → Teams" (`InboxTeams`, pure; `InboxTeamsPane`; `InboxTeamsView`; `docs/notch/AGENTS.md` §3b), as Slack's tab does and on the same shared pieces (`InboxChat`, `InboxChatParts`: a change to one is a change to both): a tab only once you're signed in (or while Microsoft refused the sign-in it had, to say why), its open count red with a P0 or something past its reply time, joining All, and what asks you the band's badge, the header and Home's Up next (`Inbox.needsYou`, `Inbox.upNextTab`); "Inbox · Teams", the engine's headline and Read now; the All · Chats · Channels · Meetings segment on the tab row (`InboxExtraTab.accessory`); the sidebar's "Teams read 40 s ago · Acme". Keys through `InboxExtraTab.onKey` only. It decides nothing and has no path of its own: Reply is `TeamsInbox.reply`, only from the button or ⌘↩ in its box, in the chat or under the post, never a new post; Done, Undo, Snooze and Open in Teams are the engine's; Make a ticket is the New task sheet and only Create makes it, through `BoardStore.addTask` (`TaskSource.teams`, never auto-approved; `externalRef` `teams:<item>`), then `TeamsInbox.linked`, refused while that ticket exists (here, or by its `externalRef` from another Mac). Same ask, two tools (`InboxTeams.sameAsk`) is decided from memory only and conservatively (a shared link, a shared ticket key, or two words no other open item uses, within 6 h; a tie is no match): it never guesses, and links the other tool's thread to a ticket only from your click (Create with its link still in the description, or the band's Link). The thread is read when picked (and on a newer message) and held only while shown; drafts go on Done, sign-out and the window closing; nothing of a message is written by the tab but what you put in a ticket you create.
- The frame ("Waiting on you") is only for you: a held approval or question, or a harness's `waitingOnYou`/`blocked` (`BoardLogic.runState`); a new turn starting clears it. A ticket's `attention` (its pull request needs work: checks failing, changes asked, conflicts, ready to merge, review asked) is a chip on the card (`BoardCardView.attentionChip`), never the frame; it keeps a ticket out of the Inbox's Stale (something said why).
- GitHub on the board is the machine's: a pull request is a ticket of the machine's board (`MachineBoard`), and Luna syncs and closes none by itself. The board sends nothing to GitHub. Answers from the ticket go through `HookServer.decide` / `answerQuestion`, the notch's calls.
- Git (the window's third mode, `docs/notch/AGENTS.md` §3c) follows the Git study and luna-tui's rules (`GitInbox`, pure; GitHub's merge state is the authority; its blockers are the machine's words). It draws the machine's snapshot (`MachineGitHubDomain` → `GitHubActivity`): no timer of its own, Refresh asks the machine to poll. `GitStore` works the list out once per change of the snapshot, what was merged or closed from here or the filters, never per read. Everything Git sends goes to the machine, each only from the user's click and direct build only: Merge and Close after a confirmation answered by y alone, a clone by the repository's name, an agent's task (Fix CI, Review it, Answer threads: tasks of the machine, in its sandbox, none a session of Luna's), and the review task's gate: Post review on its card (`GitMachineCard`) asks first, naming the verdict GitHub will record, and only then answers the gate, which posts exactly what it shows (body, line comments and thread replies, the resolves named in the confirmation), approve or request changes included, as the repository's account. Luna starts no agent, worktree or `gh` of its own for a pull request. Review requested reaches the notch through Home's Up next under its usual rules; a card's pull request opens in Git and Git's ticket card opens the board.
- Jira on the board is the machine's (docs/notch/MACHINE.md, "Jira"): Luna has no observer of the board and no sync, intake or watch; the machine moves and comments on issues as its tickets go, and imports new ones by each project's intake. Luna draws a ticket's `JiraLink` (key, link, type, status, priority, due) from the machine's card. A linked issue's due day (23:59:59 UTC, `JiraLink.dueEnd`) is the due clock when the ticket has no due date of its own, and its Jira priority sets the waiting gate (Highest and High halve it, Lowest doubles it). The composer's worktree and pull request sheets name a linked ticket's work after its issue (`JiraBranch.name(for:pattern:)`: the project's `jira.branch` from the machine's project settings, Luna's `{type}/{key}` only when the machine has none, `-{id}` when the name is taken; "KEY: title", the body ending "Jira: url").
- Clocks (SLA) only say (`BoardClocks`): a ticket's clocks (waiting on you, the stage running, created → done, the Jira due date) are the machine's (`BoardMachineFacts.clocks`, its SLA settings per project, gate and cycle in Settings → Integrations → Harness), computed when shown from their `since` and target, never stored or ticked: amber from 80 %, red past it. The Inbox's waiting clock is the ticket's gate (`Inbox.gateLimit`). A budget acts on the machine's tickets only through the machine (Settings → Harness → Budgets, the ticket's hold); on this Mac a project's month budget holds a Start of a session here (`BoardBudget.refusal`), costs being what each CLI reports at a turn's end (`BoardRun.spend`).
- The plan's one timer is `PlanClock`'s: one-shot, at the next boundary (a timebox, a due time, a ritual's hour, noon, the next clock to turn today, a schedule's next firing (`ScheduledRuns`, Labs `sessionTools`, the board shown or not); wall-clock times, so a day the clocks change keeps its timeline), set again after each board write; a clock turning bumps `BoardStore.clockTick`, which the views showing clocks read. The day turning is heard (`NSCalendarDayChanged`). The rung and the rail's now line move when something redraws, never on a clock of their own.
- Focus on the day (island-redesign.html#focus): Plan my day also proposes focus blocks (`FocusBlocks.suggest`, on the most pressing approved ticket) in the gaps left between meetings, timed cards and its own blocks, enough to meet the daily goal (`PomodoroConfig.dailyGoalMinutes`, less the focus done and the blocks kept), dashed until Keep, which puts them in `Board.focusBlocks` (state JSON, no CloudKit change; a kept block is removed from its menu on the timeline). The window's timeline draws focus done, running and kept in focus red, hatched (`FocusHatch`), so it reads as neither a meeting nor a task; the notch's Today strip gets the same items (`FocusBlocks.items` → `strip`, `NotchMiniTimeline`'s `.focus` and `.suggestion`). A kept block beginning is one of `PlanClock`'s boundaries (`.focusStarts`): `PlanSay.offerFocus` opens the Focus tab with its ticket picked, held like a line while focusing, over an approval or a question or with the island busy, and dropped once the block is over; Start focus is still the user's click, and nothing pairs on its own.
- The buddy's lines about the plan go through `PlanSay`: never during focus (a timebox starting excepted), over an approval or a question, or while the island shows another view; held and said later, only if it still matters then (`PlanSay.matters`: its day, its time, planned or shut down since, its card done). One line is held, the one that matters most. Budget lines are said even after Shut down.
- Suggestions (Plan my day, estimates, acceptance criteria) are shown first and kept only on Keep; Settings → Harness → Tickets & Planner → Suggestions from Apple Intelligence off hides every one of them (`BoardSettings.aiSuggestions`). Estimates, labels and criteria use Apple's on-device model only; never in the test host. Writing criteria may ask Claude Code about the project (`AskProjectTool`: `claude -p` in plan mode, in the project's folder) only when the user ticks it for that generation, direct build only. Jira's Import sheet's context from the comments is the one suggestion that may run on Claude or Codex, and only when chosen (Privacy above); it is hidden with the rest when Suggestions are off.
- The board's old records (`BoardTaskRecord`, `BoardStateRecord`) are retired: kept in the store and your iCloud as they were, never read except by "Export my old board", never written, never deleted. Changing an existing `@Model` class breaks every older schema version's hash: add models, never fields.
- The window and the board move on the island's tokens (`Motion`), every site reading Reduce Motion; `AgentsMotionTests` scans both folders for a curve of its own, a site that moves without reading the setting, a SwiftUI loop or a display-rate timeline. Cards keep their geometry across columns (`matchedGeometryEffect`) so a move flies on `Motion.select`; the segment fill and the inspector's underline slide; modes, sessions and tabs cross-fade. Transitions answer the user: nothing on a card moves by itself but the band.
- A buddy drawn outside the island (`BuddyPreviewView`: the session window's header, Settings → Buddy; the board's band has none, as the study draws it) draws on the engine's clock like the island's canvas (`BuddyFrameSchedule` over a `BuddyFrames(following:)`), and glances every few seconds (`ActionGroup.glance`) instead of wandering its gaze per frame. Never a display-rate `TimelineView` on a surface that stays open.
- A streamed reply reaches `AgentSessionStore.sessions` once a beat (`streamBeat`, 30 Hz), never per piece: every change of `sessions` re-reads the whole window, the board and the sidebar. A bubble still streaming is parsed and not cached (`MarkdownView(streaming:)`), so a reply does not push the thread's finished bubbles out of `MarkdownCache`. A board's debounced save diffs and encodes off the main thread (`BoardStore.changes`), then puts only the changed records in the main context; `flush()` is the synchronous path for quitting and tests. A merge from iCloud that arrives while a save is pending runs once it is written.
- A board holds hundreds of tickets, and its updates come in bunches (`BoardPerformanceTests` pins all of this): a card holds no
  `Board`, only what it reads from one (`BoardCardView.Context`); `MachineTicketsDomain` draws a bunch together; a ticket is made
  again only when one of its `MachineBoardMap.Parts` changed, so anything a ticket's task reads goes in `Parts`.

## More from the old map

- `MachineBoardClient` — Luna's own board data on the machine: settings/planner's client and a planner project's client (pure)
