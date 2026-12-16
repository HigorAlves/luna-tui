# Features/Sessions

Agent sessions Luna runs (Claude Code, Codex, OpenCode, Apple Intelligence), terminal and outside sessions, session tools, search, the Sessions island tab and the window's thread, composer and inspector.

## Files

### Engines/Apple/
- `AppleAgentTransport.swift` — Apple Intelligence's own runner, no process: a model session per turn
- `AppleFileTools.swift` — AppleWorkspace: paths scoped to the folder, the refusals; the tools' one decision path; AppleAsk, AppleEditPolicy
- `AppleRunModel.swift` — the model seam; FoundationRunModel, the five FoundationModels tools

### Engines/Claude/
- `ClaudeCodeTransport.swift` — a ClaudeRun per turn: claude -p stream-json + its control protocol, ClaudeProtocol + ClaudeFrames + TextStream, PandaCode's way
- `ClaudeCommandCatalog.swift`
- `ClaudeFrames.swift`
- `ClaudeProtocol.swift`
- `ClaudeRun.swift`
- `ClaudeStream.swift`
- `ClaudeSubagents.swift`
- `ClaudeTitles.swift` — a session's names in Claude Code's transcript: read, and the user's appended as `/rename` writes it
- `ClaudeWarmPool.swift`

### Engines/Codex/
- `CodexAppServerTransport.swift` — codex app-server JSON-RPC
- `CodexFrames.swift`
- `CodexProtocol.swift`
- `CodexRun.swift`
- `CodexStream.swift`

### Engines/OpenCode/
- `OpenCodeStream.swift` — OpenCode 2's server: a session, its events, its permissions on the one queue
- `OpenCodeTransport.swift`

### Island/
- `SessionComposer.swift` — the docked composer and its chips' lists
- `SessionDetailView.swift` — .session: the header with ‹ ›, the stage line, the meta line, the feed's tail, the queued line; the Inbox's card docked while it waits
- `SessionDoneView.swift` — .sessionDone
- `SessionMentionList.swift` — its `@` list
- `SessionsTabView.swift` — .claude: the list, the limits card

### Live/
- `NotchSessionsLive.swift` — NotchSessions.live and NotchSessionsLive, the list kept per change
- `ModelFavouritesLive.swift` — the stars the pickers read, behind the Session tools flag
- `AgentCatalog.swift`
- `AgentEvent.swift`
- `AgentKind.swift`
- `AgentSessionStore.swift`
- `AgentSync.swift` — one home for skills: links planned, made and removed as shown
- `AgentTransport.swift`
- `ComposerGit.swift`
- `ConversationReader.swift`
- `Diff.swift`
- `DiffReview.swift`
- `FileMentions.swift` — `@`'s files and `#N`
- `HeldAsk.swift` — a call held for a click
- `JSONRPC.swift`
- `LunaMCPHost.swift`
- `McpForm.swift`
- `MCPServerDesk.swift` — Settings → MCP servers at work: the CLIs' configs read when shown, the CLI's own command run from the click, sign-in
- `MCPServersOff.swift` — servers switched off for Luna's sessions only, per Mac in defaults, read at each run's start
- `MentionSources.swift` — `@`'s tickets, pull requests, Jira issues and threads from the stores, written out on send; `MentionStores` hands in what it reads (defaults are Luna's own)
- `ModelNames.swift`
- `OutsideSessions.swift` — sessions started outside Luna, read only: Claude Code's transcripts, Codex's `thread/list`; + OutsideSessionsReader, on demand
- `PeerProcess.swift`
- `ReplyLinksLive.swift` — + ReplyLinkCache: a reply's links found once, opened from the click
- `RunNotch.swift` — a Luna-run session told to the notch
- `ScheduledRuns.swift` — your schedules at work, per Mac in defaults: each next firing a `PlanClock` boundary
- `SessionArchive.swift`
- `SessionAskDesk.swift` — what agents ask of you, at work: `needs_you`'s steps held for Done or Not now, `secret_request`'s keys for Give or Refuse
- `SessionCheckpoints.swift` — a session's files as a git tree before each prompt: Rewind
- `SessionGitContext.swift`
- `SessionGroups.swift`
- `SessionImages.swift` — a message's images, each engine its own way
- `SessionPullRequest.swift`
- `SessionSearch.swift` — every session's prompts and replies, open, Previous and outside, indexed off the main actor per change of the list
- `SessionSecrets.swift` — a session's keys, each its own Keychain item
- `SessionTasks.swift`
- `SessionsSettings.swift`
- `TerminalLauncher.swift` — Run in terminal: a shell fence's command typed into your terminal, never run
- `TerminalOpener.swift`
- `TextStream.swift`
- `TokenSaver.swift`

### Live/SessionTools/
- `OutsideTools.swift` — the mod's: a capability a session
- `ProposalDesk.swift` — cards held, accept the one way out
- `ProposalPort.swift` — every write there is
- `SessionSources.swift`
- `SessionToolDesk.swift` — reads, its own ticket, its plan, what it proposes
- `SessionToolList.swift` — the one list
- `SessionToolText.swift` — the untrusted's marks
- `StartWork.swift` — your words that bind

### Live/Store/
- `ArmedSends.swift`
- `KeyedTasks.swift`
- `SessionStreamer.swift`
- `StallTimers.swift`

### Logic/
- `ArmedSend.swift` — one message your click armed for later: at a time or another session's turn end, fire or skip, the send button's menu, its words; + SessionSchedule: a run you scheduled, its next firing, due or skipped
- `AutoClose.swift` — close when it finishes, close empty sessions: both to Previous
- `AwaySummary.swift`
- `Boosts.swift` — + Boost, BoostStore: one click adds an ask to the next message; four built in and yours, per Mac
- `ColdCache.swift` — compact first when the cache went cold
- `CompareRun.swift` — + CompareRunner
- `DocBlocks.swift` — a doc as blocks: a comment's anchor, what moved between versions, a comment's state
- `DraftStash.swift` — ⌘S, in memory
- `LimitForecast.swift` — the 5-hour forecast: a straight line from an hour ago, worked out as turns end
- `LongPrompt.swift` — a long prompt's fold
- `MentionCardModel.swift` — a mention's card under the message, pure: kicker, pills, title, excerpt, progress, facts
- `MCPServers.swift` — Settings → MCP servers, pure: the configs and the last session's report read, Add's and Remove's commands, a server off for Luna's sessions
- `MessageNumbers.swift` — each prompt's #M number
- `ModelFavourites.swift` — starred models, `agents.modelFavourites`
- `MoreAgents.swift` — + AgentInstalls: OpenCode once installed, the other CLIs listed
- `NotchSessions.swift` — the Sessions tab's one list of terminal and Luna-run sessions, pure: merge, order, a row's words and chip, done, ‹ ›
- `PlanLimits.swift` — the plan limits last read, kept across launches in defaults; a Luna-run session's rate-limit event moves a reset or fills a window
- `PreviousSessions.swift` — Close keeps a session with Restore: how long, what is purged at launch, its words
- `PromptRail.swift` — the rail's dashes, find's hits, "N new below", ⌥↑ ⌥↓
- `PromptRecall.swift` — + SentPrompt: ↑ recall, the rewound prompts kept
- `QuestionPick.swift` — a question's card: the agent's pick, details, previews, ↩, For later, the open-question pill
- `QueueEdit.swift`
- `QuoteDraft.swift` — words from a reply as a quote in the composer, Reply's #M
- `ReplyLinks.swift` — a reply's `path:line`, `#24`, board and Jira keys as links; the editor's URL
- `ReplyText.swift` — Copy: a reply's Markdown or plain words, the last reply and code block, a fence's language and file:line
- `RunFailure.swift` — + RunRetry: a failed turn's kind, card, offers and quiet retries
- `RunFolder.swift` — + RunWorktree: a ticket's run in its own worktree, when and where
- `SecretLike.swift` — a key in the message: shapes, mask, Take it out
- `SentMessages.swift` — the composer's Sent messages: scope, words, Jump, Put back
- `SessionAsks.swift` — what an agent asks of you on Luna's MCP: a step only you can do, a key by name, the names refused, the replies
- `SessionBranch.swift` — fork, rewind, edit
- `SessionDetails.swift` — + ContextBreakdown: the Session tab's init facts and context rows
- `SessionDocs.swift` — the session window's Docs, pure: the docs Claude wrote, each write a version; DocWords
- `SessionDrafts.swift` — what was typed, per session, in memory
- `SessionEdits.swift`
- `SessionFeed.swift` — a session's feed lines with subagents under their call, a finished turn's numbers
- `SessionMentions.swift` — `@` in a session's composer, pure: tokens, the picks still in the words, the list's order, what each ticket, pull request, Jira issue or thread says to the agent
- `SessionName.swift` — a session's name, pure: the user's, else Claude Code's `ai-title`, else the first prompt; clean, the transcript's title lines, old names for Search
- `SessionPictures.swift` — the session's pictures for Luna's viewer, a drop on the composer
- `SessionPlan.swift` — + PlanStep
- `SessionProcess.swift`
- `SessionShelves.swift` — pin, snooze, park: the sidebar's shelves, ↑↓, P and S, the folds' words
- `SessionTicket.swift` — the ticket pinned in its session
- `SideQuestion.swift` — `/btw`: the fork's turn, read-only mode, Bring back
- `Snippets.swift` — + SnippetStore
- `StallWatch.swift` — a working session gone quiet: 8 minutes with no event, the card's words, the nudge
- `TerminalScreen.swift` — the terminal view's grid: ANSI read, scrollback, the alternate screen
- `TerminalSession.swift` — when it opens, what runs, its keys, the tail read back
- `ThreadDetail.swift` — Summary · Normal · Detailed, ⌃⌘1–⌃⌘3; a marker's divider
- `ThreadFind.swift` — ⌘F: matches, steps, the folded turn to open
- `ThreadMarker.swift` — where a session changed course: a stop, a model or mode, a compaction, a refused prompt
- `TranscriptMarkdown.swift` — Save and Copy as Markdown: turns, tool lines, ```diff, thinking, the file's name

### Settings/
- `AgentsPane.swift` — Settings → AI Tools → Agents: Claude Code, Codex and Apple Intelligence, each with its sign-in and, for Claude and Codex, its API key and what it may spend a month; the keys are the Assistant's too
- `MCPServersPane.swift` — Settings → AI Tools → MCP servers (Labs `sessionTools`): + MCPAddSheet, MCPServerSheet
- `SchedulesSection.swift` — + ScheduleSheet: Settings → Sessions → Schedules
- `SessionsSettingsPane.swift` — Settings → AI Tools → Sessions: chat text, what a new session starts with, warm spares, rows kept, how long Previous keeps a closed session, Close empty sessions, Clear history, renames written to Claude Code, the terminal; its values are `SessionsSettings`, one `agents.…` key each, read where they apply, every read safe
- `SnippetsSection.swift`

### Window/
- `AgentCards.swift`
- `AgentComposer.swift`
- `AgentInspector.swift`
- `AgentThreadView.swift`
- `AgentTypography.swift`
- `Attachments.swift`
- `AwaySummaryCard.swift`
- `BindChip.swift`
- `BranchMenu.swift`
- `CommandPalette.swift`
- `CompareColumns.swift`
- `ContextMeter.swift`
- `ExportSheet.swift` — Save as Markdown
- `FailureCard.swift`
- `HeroGreeting.swift`
- `ImageThumbnails.swift`
- `ImageViewer.swift` — Luna's picture viewer
- `InspectorDiff.swift`
- `InspectorDocs.swift` — the inspector's Docs: DocsTab, DocReader, ReviewFoot, PlanAnswer
- `InspectorParts.swift`
- `InspectorStyle.swift`
- `MarkerRow.swift`
- `McpFormCard.swift`
- `MentionCards.swift` — a message's `@` mentions as cards under its bubble, and PromptBubble
- `ModelPicker.swift`
- `OutsideSessionsView.swift` — From Claude Code and Codex: ticked, Show in Luna
- `PlanStrip.swift`
- `PreviousSessionsView.swift`
- `ProcessesTab.swift`
- `ProjectPicker.swift` — the App Store build's project chip; the direct build's opens the sessions' NewProjectSheet
- `PromptEditorSheet.swift` — ⌘⇧E; + SessionNoteChip
- `PromptRailView.swift` — + NewBelowPill
- `ProposalCards.swift` — what a session proposes, whole, with its one click; a thread's in its coordinator's chat; BindChip
- `PullRequestTab.swift`
- `QueueChips.swift`
- `ReplyFooter.swift` — + Pasteboard, ReadingBar
- `SaverPopover.swift`
- `SecretRequestCard.swift` — a key asked for: the secure field
- `SelectionBar.swift` — + SelectionWatch
- `SentMessagesPopover.swift`
- `SessionAskCards.swift` — + StepCard: what the agent asks of you, in its thread; LimitCard: a limit, Continue at, Switch, the armed line
- `SessionDetailsCards.swift` — the fuller Session tab
- `SessionSearchView.swift` — + SessionSearchModel: the results of the sidebar's Everything
- `SessionTicketCard.swift`
- `SessionWindow.swift` — SessionWindows: a session in its own NSWindow, in the Dock while open
- `SideQuestionPanel.swift` — a side question's fork beside the thread
- `StallCard.swift` — gone quiet: Ask where it is, Stop the turn, Keep waiting
- `SubagentLane.swift`
- `SubagentStrip.swift` — the session's subagents summed over the composer
- `SubagentThread.swift` — one subagent's own conversation, ‹ back
- `TerminalInspector.swift`
- `TerminalThreadView.swift`
- `TerminalView.swift` — + TerminalViewModel, TerminalViews: the terminal view inside Luna
- `ThoughtRow.swift`
- `ThreadFindBar.swift` — + FindHighlight
- `TurnActions.swift`

## Notes carried from the old map

Each block is the old Map entry that described this area; a name in it may now sit in a neighbouring folder of the same feature.

```
    Views/Island/Sessions/      the Sessions tab: SessionsTabView (.claude: the list, the limits card), SessionDetailView (.session: the
                                header with ‹ ›, the stage line, the meta line, the feed's tail, the queued line; the Inbox's card docked while
                                it waits), SessionComposer (the docked composer and its chips' lists) + SessionMentionList (its `@` list),
                                SessionDoneView (.sessionDone)
```

```
    Services/Agents/            AgentTransport + ClaudeCodeTransport (a ClaudeRun per turn: claude -p stream-json + its control protocol,
                                ClaudeProtocol + ClaudeFrames + TextStream, PandaCode's way), RunNotch (a Luna-run session told to the notch),
                                CodexAppServerTransport (codex app-server JSON-RPC), AgentSessionStore, SessionGroups, Diff, LineProcess —
                                sessions Luna runs on the CLIs' own sign-in (docs/notch/AGENTS.md); ClaudeTitles (a session's names in Claude Code's
                                transcript: read, and the user's appended as `/rename` writes it); FileMentions (`@`'s files and `#N`) +
                                MentionSources (`@`'s tickets, pull requests, Jira issues and threads from the stores, written out on send);
                                PTYProcess (openpty + posix_spawn: the terminal view's CLI), OpenCodeTransport + OpenCodeStream (OpenCode 2's
                                server: a session, its events, its permissions on the one queue), AgentSync (one home for skills: links planned,
                                made and removed as shown),
                                SessionCheckpoints (a session's files as a git tree before each prompt: Rewind), SessionSearch (every
                                session's prompts and replies, open, Previous and outside, indexed off the main actor per change of the list),
                                ReplyLinksLive (+ ReplyLinkCache: a reply's links found once, opened from the click), TerminalLauncher (Run in
                                terminal: a shell fence's command typed into your terminal, never run),
                                ScheduledRuns (your schedules at work, per Mac in defaults: each next firing a `PlanClock` boundary),
                                HeldAsk (a call held for a click), SessionTools/ (a session and the machine's tickets: SessionToolList (the one list), SessionToolDesk (reads,
                                its own ticket, its plan, what it proposes) over SessionSources + SessionToolText (the untrusted's marks), ProposalDesk (cards held, accept the
                                one way out) over ProposalPort (every write there is), StartWork (your words that bind), OutsideTools (the mod's: a capability a session)),
                                SessionAskDesk (what agents ask of you, at work: `needs_you`'s steps held for Done or Not now,
                                `secret_request`'s keys for Give or Refuse) + SessionSecrets (a session's keys, each its own Keychain item),
                                CoordinatorTools (a coordinator's and a thread's tools on Luna's MCP, pure: the lists, a proposal read and
                                refused, a thread's branch and worktree; ThreadWorktrees, CoordinatorDesk: proposals held for Start N threads,
                                the threads started from that click, thread_send to its own, thread_read, the Work list, thread_report),
                                LivePages (an agent's `page_show`, pure: options read and refused, where pages are kept, the content rules,
                                the document's policy, the one navigation, a pick from the button only; LivePageStore: written, read back,
                                picked, removed with their session),
                                OutsideSessions (sessions started outside Luna, read only: Claude Code's transcripts, Codex's
                                `thread/list`; + OutsideSessionsReader, on demand),  SessionImages (a message's
                                images, each engine its own way), ComposerVoice (Services/Speech: the composer's dictation); AppleAgentTransport (Apple Intelligence's own
                                runner, no process: a model session per turn) + AppleRunModel (the model seam; FoundationRunModel, the five
                                FoundationModels tools) + AppleFileTools (AppleWorkspace: paths scoped to the folder, the refusals; the tools'
                                one decision path; AppleAsk, AppleEditPolicy) — docs/notch/AGENTS.md §1b
```

```
    Views/Agents/               Luna's window (⌘⇧B; its modes Sessions · Board · Inbox · Git · Jira · Machine as Xcode's navigator bar draws them, glyphs only, ⌘1–⌘6, the Inbox with its count of what needs you: WindowModeSwitch, the user's request over the study's text segments): AgentsView, AgentSidebar, AgentThreadView, AgentCards, AgentInspector,
                                InspectorDocs (the inspector's Docs: DocsTab, DocReader, ReviewFoot, PlanAnswer), PlanCard (AgentCards: a plan waiting, in the thread),
                                MentionCards (a message's `@` mentions as cards under its bubble, and PromptBubble), the session tools'
                                views (SessionTicketCard, AwaySummaryCard, PlanStrip, ContextMeter, QueueChips, TurnActions: the turn's
                                menu, PromptEditor, RewindSheet; SubagentLane, ProcessesTab, ImageThumbnails, CompareColumns;
                                ThreadFindBar (+ FindHighlight), ReplyFooter (+ Pasteboard, ReadingBar) and MarkdownView's CodeBlockCard,
                                ThoughtRow, PromptRailView (+ NewBelowPill), FailureCard, SelectionBar (+ SelectionWatch), MarkerRow;
                                SentMessagesPopover, ImageViewer (Luna's picture viewer), PromptEditorSheet (⌘⇧E; + SessionNoteChip),
                                AgentComposer's ComposerNoticeCard (the cold cache and key questions); PreviousSessionsView, SessionSearchView (+ SessionSearchModel: the results of the sidebar's Everything), OutsideSessionsView (From
                                Claude Code and Codex: ticked, Show in Luna), ExportSheet (Save as Markdown), SessionWindow
                                (SessionWindows: a session in its own NSWindow, in the Dock while open), SessionDetailsCards (the fuller Session
                                tab), TerminalView (+ TerminalViewModel, TerminalViews: the terminal view inside Luna), SideQuestionPanel
                                (a side question's fork beside the thread), OpenQuestionPill (PromptRailView: a question out of view),
                                SubagentStrip (the session's subagents summed over the composer), SubagentThread (one subagent's own
                                conversation, ‹ back), SessionAskCards (+ StepCard: what the agent asks of you, in its thread; LimitCard: a limit, Continue at, Switch, the armed line), SecretRequestCard (a key asked for: the secure field), StallCard (gone quiet: Ask where it is, Stop the turn,
                                Keep waiting), AutopilotSheet (the composer's Autopilot chip: the switch, its three rules, the log); the composer's
                                Boosts chip, Send later menu and the hero's Coordinator are AgentComposer's; CoordinatorPlanCard (+ CoordinatorCards,
                                RelayedCard, ProposalCards (what a session proposes, whole, with its one click; a thread's in its coordinator's chat; BindChip), ThreadReportCard: a coordinator's plan with Start N threads, its threads' held cards relayed, their
                                reports), WorkPanel (a coordinator's Work list in the inspector's place), LivePageWindow (+ LivePageWindows,
                                LiveWebView: a Live page's options, each in its sandboxed WKWebView, and Luna's Pick), LivePageCard (+ LivePageCards)),
                                AgentComposer + CommandPalette + ProjectPicker (the App Store build's project chip; the
                                direct build's opens the sessions' NewProjectSheet), TerminalThreadView
```


## Rules that belong here

Moved from the root CLAUDE.md, which keeps a pointer.

### Agents Luna runs
- Every run goes through the CLI, Claude Code or Codex, in the project's folder, or Apple Intelligence's own runner (below): never a vendor API of Luna's own. OpenCode (Labs `sessionTools`, `OpenCodeTransport`) is a session's engine in the window once installed, never a board engine choice: its own `opencode serve` on 127.0.0.1 with a password of its own, on OpenCode's own sign-in and providers (no key of Luna's, the key variables taken out), its permissions on `HookServer`'s one queue (`agent: "opencode"`), answered once or reject, never OpenCode's persistent always; never in the test host. Its engine is one of five choices (`HarnessChoice`, Settings → Sessions → Start on this Mac): Claude Code and Codex ride the CLI's own sign-in (Claude Code's Keychain item, Codex's `~/.codex/auth.json`); Claude Code · API and Codex · API only change who pays. A · API choice's key stays in the Keychain (Luna's service, this Mac only; the same item as the Assistant's key for that provider, `anthropic-api-key` / `openai-api-key`, one per provider, added, edited and removed in Settings → Agents; the Assistant's pane shows whether it is set and points there) and is handed to its own CLI, only for runs where the user picked it (on the ticket, the project, the recipe or the composer, or as the default or fallback); nothing else ever sends it but the Assistant's own chat on its key and the Add key sheet's Test (one `GET /v1/models`, from the click only). Defaults keep only its last four (`HarnessKeyFacts`), never the key; readiness reads that flag, never the secret. How it is handed (`HarnessCredentials`, `AgentTransport.setBilling`): read from the Keychain at each turn's spawn (`HarnessSetup.keyForRun`, refused while it rests) and put only in that child's environment, `ANTHROPIC_API_KEY` for Claude Code (with `ANTHROPIC_AUTH_TOKEN` and the Bedrock/Vertex/Foundry switches taken away, as they outrank it) and `OPENAI_API_KEY` for Codex under a provider of Luna's (`-c model_provider="luna_openai"` with `env_key = "OPENAI_API_KEY"`, the argv naming the variable only; `codex login` and `~/.codex/auth.json` never touched); never argv, a file, a log line or a spare's match key. Every subscription run has `ANTHROPIC_API_KEY`, `ANTHROPIC_AUTH_TOKEN`, `OPENAI_API_KEY` and `CODEX_API_KEY` taken out of the environment it inherits, so a key exported in a shell never bills the user. A warm spare is matched on its billing and a digest of the key (`HarnessCredentials.fingerprint`, sorted JSON): a subscription spare never serves an API run, nor a spare on a replaced key. A · API run's rate limits never touch the plan's (`PlanLimits`).
- Spend: each · API turn's cost goes on its key's month at the turn's end (`AgentSessionStore.onKeySpend` → `HarnessSetup.recordTurn`): Claude Code's `total_cost_usd`, Codex's tokens (`thread/tokenUsage/updated`, the turn's share of the thread's totals) at Luna's estimated rates (`UsageTracker.rates`, `HarnessSpendMeter`). 80, 90 and 100 % are said once each a month through `PlanSay`. At its monthly limit the key rests until the month turns: nothing new starts on it, a run's next turn or reply isn't sent on it (the line says why), a turn already going finishes — never killed mid-turn.
- Start's engine is one decision (`HarnessStart.decide`, read at each Start, never watched): the ticket's choice when it can run (a sign-in not yet asked is tried), else `HarnessSettings.fallback` when that can, with the ticket's status comment and the run's `BoardRun.engine` ("Switched to Codex: Claude Code reached its usage limit until 14:00"), else Start waits and says why, offering a ready subscription for the user's click. Triggers: signed out, a subscription's usage limit (Claude's refused `rate_limit_event` and measured windows, Codex's `usageLimitExceeded`: `HarnessSetup.limits`, in memory), a resting key, no key. Luna never moves a ticket to a · API choice the user didn't pick or set as default or fallback. A switched run drops the other CLI's model, mode and effort; a · API run uses its key's model unless the ticket or project picked one. Apple Intelligence is a choice like the others (a pick, the default, the fallback) and starts on the same path: `launch` opens an `AgentKind.apple` session through `AgentSessionStore`, with no key, no `setBilling` and no spend. One question at Start, one path: `RunController.gate` (`HarnessStartGate.apple` over `AppleStartGate`), asked once the choice is known, before the queue; held in `gateQuestion` (`AppleStartSheet` shows it), answered only by the click as a new `start(_:on:confirmed:)` (`answerGateQuestion`); its offer ("Run on Claude Code") is a switch the user made, recorded in `BoardRun.engine` and the Start comment, the ticket's own engine left as it was. The engine menu (`HarnessEngineMenu` over `HarnessChoices.menu()`) is the one picker everywhere: the inspector's chips, the task page's rail, the composer's hero (Apple greyed there), Settings; a card's chip shows a ticket's own pick, the run strip and Runs tab what each run ran on. Apple Intelligence runs on this Mac, tagged "Lighter model" wherever it is offered. Which choice a ticket runs on is `HarnessChoices` (pure: readiness, the menus' rows, the default, the fallback, spend; a ticket's `engine` over its project's over its recipe's); old `agent` values read onto the choices leniently. `docs/notch/AGENTS.md` has the wire shapes and the dates they were verified.
- Direct build only (`#if !APPSTORE`): the sandbox cannot start other programs. The App Store window says so.
- Apple Intelligence's own runner (`AppleAgentTransport`, `AgentKind.apple`; `docs/notch/AGENTS.md` §1b) runs on this Mac only, on Apple's on-device model, never in the test host (no model call there: tests drive `AppleRunModel` with a script), and nothing of it leaves the Mac. No shell, ever: no tool runs a command, a test, a build or git, and no process is started. Its five tools (`AppleFileTools`: listFiles, readFile, searchFiles, editFile, writeFile) stay inside the project's folder (`AppleWorkspace`): an absolute path elsewhere, `~`, `..`, a symlink resolving out, `.git`, secrets (`.env*`, keys, credentials, `.ssh` and the like), files over 256 KB and non-text are refused, the refusal being the model's answer; a new refusal goes there and nowhere else. Every write joins `HookServer`'s one queue (`AppleAsk`, `agent: "apple"`, no session pill) and is answered by `HookServer.decide`, the notch's card and the window's, unless the session's mode allows edits (`AppleEditPolicy`: Accept edits; Read only refuses); a denial is told to the model; Stop and interrupt deny what waits. Its transcript is the session's own messages, held like every session's (`SessionArchive`), carried into each turn as text within the model's context (`AgentTransport.carry` on a wake); its turns cost $0, and it is never asked who pays. The question at Start on a ticket that looks big (`AppleTicketSize`, `AppleStartGate`, through the gate above) is answered only by the user's click and changes that Start only; Start anyway, clicked or the setting's, notes it on the ticket. Start on Apple stays direct-build only until `ProjectFolders` keeps security-scoped bookmarks.
- A Claude session Luna runs depends on no hook, as PandaCode's don't: the `luna` mod is kept out of its process (`--settings {"enabledPlugins":{"luna@luna":false}}`), its permission requests come on its stdout as `can_use_tool` (`--permission-prompt-tool stdio`) and join `HookServer`'s one queue with a stream reply (`HookServer.Reply.stream`); the click is written back to its stdin. The window's approval and question cards call `HookServer.decide` / `answerQuestion`, the same path as the notch's card; never a second decision path. A stream request never expires and is never left unanswered (no decision is a denial; Stop denies what is waiting). Terminal sessions keep the mod unchanged. Codex's approvals, permissions and questions join the same queue (`CodexAsk`, no session pill) and are answered on its JSON-RPC stream in its own words.
- A session and the Luna machine's tickets (Labs `sessionTools`, direct build; docs/notch/HARNESS.md §2a): every Claude Code
  and Codex session Luna runs lists the same tools (`SessionToolList`), the ticket it holds resolved at each call by the machine's word
  (`RunController.held`), never at spawn. They read freely, report on that ticket, write the session's plan, and propose. The CLIs pass
  Luna's tools unasked, so consent is Luna's executor: a proposal only shows a card (`ProposalDesk`), and only `accept`, the card's click,
  sends, once, exactly the snapshot drawn, whole text and destination shown (no scalar nobody sees, `OutgoingText`; a hand-off's ticket as it
  goes, what the session changed marked, refused if its seq moved), under keys the card keeps (Retry is the same request; one that may have
  gone is never sent again; one accepted is never replaced until the user puts it away). A proposal can never be a decision, a merge, a close, an archive, a delete, an
  abort, a move or a review; `ProposalPort` holds every write there is and `SessionToolsScanTests` pins both. No key accepts one; the
  notch's entry only opens the card; a card dies with its session and with the flags. A ticket is bound with no card only by the user's
  own words starting exactly it, for the turn that answers them (`AgentSessionStore.send(naming:)`, `StartWork`; "Binds LUNA-14", removable); one session a
  ticket; a session never sends `force`. Every field someone wrote is marked untrusted in a tool's answer (`SessionToolText.isPersons`: the user's own text alone isn't), and a tool never
  carries the machine's token; a Claude Code run launched with the tools on is denied `~/.config/hardness`, one launched without has none of
  them. A run's MCP token is in no argv (a 0600 file, gone once read) and its server answers only the process it was started for (`PeerProcess`). Off, the tools are exactly as before.
- What an agent asks of you on Luna's MCP (Labs `sessionTools`, `LunaMCPHost.askTools`, listed only while on, for Claude and
  Codex sessions Luna runs): `needs_you {title, why}` puts a step only you can do in Needs you and the notch's Inbox (`SessionAskDesk`,
  three a session at most, gone when the session closes); its call waits for Done or Not now up to 5 minutes and replies which, and a
  click after that tells the agent as a message (your click); the notch never opens unasked for it. `secret_request {name, why}` puts a
  card with a secure field in the session's thread: Give to this session or Refuse, the call replying given or refused. `needs_you` and
  `secret_request` never approve, answer or start anything. A secret's value is never in a tool reply, log line, argv, file or the
  test host; it goes in the Keychain item `session-secret.<session>.<name>` (`SessionSecrets`, Luna's service, this Mac only), into that
  session's child env only at each spawn (`AgentTransport.setSecrets`; a warm spare matches a digest of it), and is removed when the
  session closes; the session keeps only the names. Reserved names (ANTHROPIC_API_KEY, ANTHROPIC_AUTH_TOKEN, OPENAI_API_KEY,
  CODEX_API_KEY, GH_TOKEN, GH_ENTERPRISE_TOKEN, GH_HOST, PATH, HOME and similar: `SessionAsks.reservedNames`, `reservedPrefixes`) are
  refused, as is anything not `^[A-Z][A-Z0-9_]{1,63}$`.
- A coordinator and its threads (Labs `sessionTools`, `ThreadReports`, `CoordinatorTools`, `CoordinatorDesk`): a session started as a
  coordinator lists `thread_propose`, `thread_send`, `thread_read` and `work_update` on Luna's MCP, a thread only `thread_report`
  (`LunaMCPHost.Role`, from the run's `LUNA_ROLE`; listed only while on). The coordinator starts the threads of an approved plan only:
  it may propose threads (`thread_propose`, held in memory), and they start only from the user's click, "Start N threads" on the plan
  card (`CoordinatorDesk.start`). After that the coordinator may `thread_send` to its own threads only, and read their output
  (`thread_read`; a thread's final reply at each turn's end, or its `thread_report`, goes to its coordinator as a message, "Thread
  report · <name>", held while the coordinator works and sent as its next message). At most 6 threads a coordinator; each is a Claude
  Code or Codex session in its own worktree under the Session tools rule's terms (`git worktree add -b` beside the repository,
  `<repo>-worktrees/<name>`, branch always `luna/…`, `-2` on a clash; never in the test host, direct build only). No coordinator or
  thread tool approves, answers, merges, closes or deletes anything, or starts anything without that click. A thread's held approval
  or question relayed to the coordinator's chat is answered only by the user's click, through `HookServer.decide` / `answerQuestion`.
- Live pages (Labs `sessionTools`, `LivePages`, `LivePageStore`, `LivePageWindow`) are the one exception to Luna drawing no web
  content, only as built: an agent's `page_show {title, options:[{name, html, recommended?}]}` HTML is stored under Application
  Support/Luna/pages/<session>/, never in the project. It is shown in a `WKWebView` with a non-persistent data store and content rules
  blocking every network load (`LivePages.contentRules`: everything blocked, only about:, data: and blob: let through, so http, https,
  ws, wss, file and anything else remote never load; the document carries a `default-src 'none'` policy too). No file URLs: loaded
  with `loadHTMLString` and a nil base, never `loadFileURL`. JavaScript is on, but its only bridge is a `pick` message handler. No
  navigation away: the navigation policy refuses everything but the initial load (`LivePages.allowsNavigation`); no new windows, no
  downloads. Pick sends "I picked <name>" to the session only from the user's click on Luna's own Pick button; a `pick` the page's
  script posts on its own sends nothing and at most highlights that option (`LivePages.pick`). Pages are removed when their session
  is deleted for good (`AgentSessionStore.onDeleted`: Delete for good, a close with Previous off, a purge at launch). Never in the test host.
- A session Luna runs that works with no event for 8 minutes (Labs `sessionTools`, `StallWatch`) is quiet: one one-shot wait per
  working session from its last event (`AgentSessionStore.quiet`, never a poll, never a timer per streamed piece); it shows in its
  thread (`StallCard`), Needs you, the notch's Inbox and so the rung, never opening the notch unasked. Ask where it is steers
  `StallWatch.nudge` into the turn, Stop the turn interrupts, Keep waiting waits again: each only from the click.
- Armed sends and Schedules (Labs `sessionTools`, `ArmedSend`, `AgentSessionStore.arm`, `ScheduledRuns`): Luna sends a message or
  starts a session by itself only because the user armed or scheduled it: Continue after a limit (Continue at <reset> arms one send of "Continue where you stopped" at the reset plus a minute),
  Send at… and Send when "<session>" finishes (the send button's menu: the draft, its words only, at a time or at that session's turn
  end; dropped and said if that session closes first; one per session, a new one replacing it), and Schedules (Settings → Sessions →
  Schedules: a prompt, a folder, Claude Code or Codex, days and a time, a new or the same session; each next firing is one of
  `PlanClock`'s boundaries, no timer of its own, its run an ordinary session through `AgentSessionStore.open` and `send`). One-shot
  timers or PlanClock boundaries only, kept with the session and armed again at launch; never during sleep (fired on wake if missed by < 1 h, else
  skipped and said, in the thread or on the schedule's row); an armed send is cancelled by any message of the user's or Cancel, a
  schedule by its switch or Delete; never in the test host. Switch to Codex (or
  Claude Code) is a fork with the conversation's handoff, from the click.
- Lines both ways (`LineProcess`); nothing scrapes a terminal. The terminal view (Labs `sessionTools`, direct build: `PTYProcess`, `TerminalView`) is the CLI's own TUI on a PTY for the user to type in (`claude --resume` / `codex resume` in the session's folder, only for a resting session on its subscription, never in the test host); Luna reads none of its screen for itself: the session's composer refuses while it is open ("Close the terminal view first") and closing it reads the transcript's tail into the thread. Claude: one process per turn (`ClaudeRun`), resumed by session id, none left between turns but a warm spare for the next (`ClaudeWarmPool`: two app-wide, ten minutes unless Settings → Sessions says fewer or shorter, adopted only on an exact match); a model, mode or effort change is the next run's flag, or a control request to a live run (`ClaudeProtocol`, PandaCode's way). Codex: one process per turn too (`CodexRun`): `initialize` → `thread/start` or `thread/resume {excludeTurns}` → `turn/start` with the mode's whole policy → `turn/completed`, then ended.
- MCP servers (Labs `sessionTools`, direct build, `MCPServers`, `MCPServerDesk`): Luna reads the CLIs' own lists (Claude Code's `~/.claude.json`, names, types, hosts and commands only; `codex mcp list --json`) when the pane shows, never polled, never in the test host, and writes them only through the CLI's own command (`claude mcp add|remove`, `codex mcp add|remove|login`), shown first and run only from the click; Remove only what is yours (a plugin's goes with its plugin, Luna's own with Session tools). A server switched off is off for Luna's sessions only (Claude: `--disallowedTools mcp__<name>`; Codex: `mcp_servers.<name>.enabled = false` for the thread), per Mac in defaults, names only. Sign-in is the CLI's: Codex's `codex mcp login`, Claude Code's /mcp in Terminal; Luna holds no MCP token.
- Every glyph in the window is an SF Symbol; no custom glyphs, no emoji, no text used as an icon. State colours are the island's; the buddy's theme colours selection and the primary button only.
- Pure helpers on views (`static func` on a `View`) must be `nonisolated`: a SwiftUI view's statics inherit `@MainActor`, and the tests call them off it.
- Menu bar items carry SF Symbols with `preferredImageVisibility = .visible`: macOS 27 hides item images otherwise (only the gear it infers from a "Settings…" title would show).
- The window's chrome is the buddy's theme, as Settings does it: `.tint(SettingsTheme.accent)` at the root, `SettingsTheme.page` behind the detail and inspector, the sidebar on `SidebarGround`, the mode switch as glyphs in Xcode's navigator bar (`WindowModeSwitch`: the picked one in the accent, the rest secondary; the user's request over the study's segments), the inspector's tabs underlined with their counts as the board's inspector draws them, sidebar rows as `ThemedSidebarRow` (`AgentsChrome.swift`), the composer's selectors as one `ComposerChip` and `PopoverList` (`ComposerSelectors.swift`). Never a stock `List(selection:)`, `Menu` for a selector or segmented `Picker` there: both go grey the moment the window is not key.
- Session tools (Labs `sessionTools`, docs/notch/SESSION-ROADMAP.md) touch git in four ways, never in the test host, direct build only: a coordinator's thread worktrees, a ticket run's worktree, the checkpoints, and Compare with (two worktrees, the winner applied with `git apply`, the other worktree removed). A coordinator's threads each get a worktree at Start N threads, the user's click (`CoordinatorTools.worktree`, Agents Luna runs above). A ticket's run gets a worktree of its own at Start, the user's click, when its project says so (`RunFolder`: always, when another run of the project is working (the default), never): `git worktree add -b` beside the repository (`<repo>-worktrees/<key>-<slug>`, branch `luna/<key>-<slug>` or the linked Jira issue's, `-2` on a clash), named on Start's line before it is pressed. Before each prompt that starts a turn, `SessionCheckpoints` writes the folder as a tree under a temporary index (`git add -A`, `git write-tree`): objects in `.git` and nothing else, no ref, branch or commit, the user's index and working tree untouched, ignored files never read. Rewind restores a tree only from the user's confirm, after showing what goes back (files made since deleted, the rest written back). Compare with makes two worktrees beside the project (`luna/compare-<n>-<engine>` from HEAD) from the hero's Send, and Keep this one, after a confirmation, applies the winner's changes to the project's working tree with plain `git apply` (index untouched, all or nothing) and removes the other worktree (its branch stays). Going back (rewind, edit and resend, fork from a turn) restarts the agent's conversation from the kept messages as text, the same on every engine. Pasted images are kept under Application Support/Luna/attachments, never in the project; Apple's runner gets what Vision reads in them on the Mac. A failed turn is sent again by itself (`RunFailure`, `AgentSessionStore.retryNow`) only when the API was overloaded or the connection dropped, only for a turn that had produced nothing (no reply begun, no tool run), exactly as it went the first time, five times at most (4, 8, 16, 30, 60 s, each a one-shot sleep that Stop trying, a new message or closing cancels), never in the test host. The thread's selection bar reads the selection only from its own click, through the responder's Copy, and puts the pasteboard back as it was. Close keeps a session in Previous sessions (`SavedSession.closedAt`; 30 days unless Settings → Sessions says 7, 90 or forever, purged at launch), with Restore; Delete for good asks first; with the flag off Close deletes as it always did, nothing closes by itself and what Previous holds stays, unseen and unpurged. Close when it finishes (armed by the user's click) and Close empty sessions (Settings → Sessions, off by default) only ever close to Previous, never a session working, waiting on you, failed or with a message queued (`AutoClose`). A session's own window is an `NSWindow` in the Dock while open; Save as Markdown writes only where the save panel says.
- The board never writes to the repository: it lives in `LunaStore` (`BoardStore`); a branch and PR are read from git and gh, never created by the board (a run's own worktree and its branch, made by Start's click under Session tools, is the Session tools rule's). Two places write, each only from the user's click, never in the test host, direct build only: the composer's branch menu (`BranchMenu` over `ComposerGit`, PandaCode's: switch a branch, add a worktree, push and open a PR, never while the agent works), and Git (`GitActions`): Merge and Close, only after the study's confirmation (`gh pr merge` with the repository's method, `gh pr close`, the branch stays), Post review after its confirmation shows the text (one review, event COMMENT forced), a clone before an agent, and an agent's worktree of a pull request's head. No harness can reach any of it; what keeps an agent from it is in the Git rule below. The inspector's PR tab (`PullRequestTab` over `SessionPullRequest`, read with one `gh api graphql` when the inspector opens or on refresh, never polled) writes one thing the same way: Ready for review, after a confirmation; its Fix the check and Answer threads only put the job in the composer. Comments on a diff's lines or a doc's blocks (`DiffReview`, gathered in `ReviewTray`, in memory only, never written into the doc) reach the agent only as a message through the session's own send, or, on a plan waiting, as the words of the one `HookServer.decide` that answers it: now (steered), next turn, a subagent the session starts itself (Claude only), or a fork; nothing goes to GitHub. A card's run is an ordinary session. The only thing that moves on a card is the border band (`LoopLayer.orbit`, Core Animation) and only while its agent works; a move never starts anything, and a drag names what it will do before the drop.
