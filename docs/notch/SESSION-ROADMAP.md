# The session, top tier: roadmap

Luna's session (`Shells/Window/` and the `Features/*/Window/` folders, the ⌘⇧B window's Sessions mode, and the notch's `.session`) is where a harness run is watched and
steered. This is the plan for the sixteen additions picked on 2026-11-24, all shipped in one pull request behind one Labs flag,
`sessionTools` (`FeatureFlag`, default off). Rule for every item: **parity before shipping** — each works on Claude Code, Codex and
Apple Intelligence's runner, through what that engine offers, else through Luna's own fallback; where an engine has nothing to show
(Apple starts no subagents or shells), the feature shows nothing rather than a control that can't work.

Order: Harness & ticket → Visibility → Control → Composer. Each item lists what it reads, the engines' wire, and where it draws.

**Status (2026-11-24): all sixteen built in PR #107, behind `sessionTools`.** Where the build chose differently from the
plan below: file rewind uses Luna's own git checkpoint for every engine (not Claude's `rewind_files`), so all three rewind
the same way; going back restarts the agent's conversation from the kept messages as text rather than truncating each
engine's transcript; Apple's plan is a checklist in its reply (its runner keeps five tools, TN3193), not a sixth tool;
Codex's app-server (v2) exposes no background terminals, so Processes is Claude's alone; pasted images live under
Application Support, not the project; Keep this one uses plain `git apply` so the user's index stays untouched.

## Wire facts (verified 2026-11-24)

| | Claude Code 2.1.330 | Codex CLI 0.171.0 (app-server, v2 schema from `codex app-server generate-json-schema`) | Apple runner (Luna's own) |
|---|---|---|---|
| Rewind files | `rewind_files` control request `{user_message_id, dry_run?}` → `{canRewind, filesChanged, insertions, deletions, error?}`; needs `CLAUDE_CODE_ENABLE_SDK_FILE_CHECKPOINTING=1` in the run's env | none (`thread/revert` says it "does not revert local file changes"): Luna's checkpoint, a `git stash create` tree per turn, restored with `git restore --source` | Luna's checkpoint: `AppleFileTools` keeps the prior bytes of each file it writes, per turn |
| Rewind conversation | `--resume-session-at <message id>` (+ `--resume-drops-turn`) on the next turn's run | `thread/revert {threadId, beforeTurnId}` | drop the session's own messages after the turn |
| Fork | `--fork-session` with `--resume` (and `--resume-session-at` to fork from a turn) | `thread/fork {threadId, …}` | copy the messages up to the turn into a new session |
| Compact | `/compact` as the prompt | `thread/compact/start {threadId}` | summarize the carried transcript with the on-device model |
| Context used | `get_context_usage` control request (`detail: summary`), and each turn's usage | `thread/tokenUsage/updated` | `AgentTransport.carry`'s count against the model's context |
| Plan / todos | `TodoWrite` tool calls (already read: `AgentEvent`) | `turn/plan/updated`, `item/plan/delta` | Luna's runner asks its model for a plan line per step (new tool `updatePlan`) |
| Subagents | `Agent` tool calls with their own events (already read: `ToolRecord.subagent`) | collab agents' items (`collabAgentToolCall`) | none: no lane |
| Background processes | `background_task` events; `Stop` with `background_tasks` | `thread/backgroundTerminals`, `command/exec*` | none: no shell |
| Images in | user content blocks `{type: image, source: {type: base64, …}}` | `UserInput` `{type: image, url}` / `localImage` | Vision on the Mac turns an image into its text and a description, sent as words (FoundationModels takes no image on macOS 26) |

Claude's user frames gain a `uuid` (Luna's message id) so `rewind_files` and `--resume-session-at` can name a turn; Codex's turn ids
come back on `turn/started` and are kept on the message (`AgentMessage.turnRef`). Every new field is saved in `SavedSession`
(decoded with a default).

## 1. Harness & ticket

1. **Pinned ticket + phases.** A session started from a ticket (`BoardRun.id == session.id`, or `LUNA_TASK`) shows the ticket as a
   rich card pinned under the header (`MentionCardModel.ticket`, folded to one line on scroll), and the recipe's phases as a stepper
   from the harness's reports (`BoardRun.phase`, `phaseIndex`, `totalPhases`), the stage line the notch's `.session` already draws.
   Click opens the ticket. Notch: the existing stage line.
2. **Done-when, live.** The ticket's acceptance criteria and subtasks as a checklist in the pinned card, ticking as the harness's
   `task_check` reports arrive (`BoardStore` already holds them); all ticked on a ticket in Evidence shows **Looks right**
   (the machine's gate, the user's click on the ticket's page). Nothing ticks by itself but the harness's report.
3. **Budget & clocks.** This run's spend against the ticket's budget (`BoardBudget`), the stage clock and the waiting clock
   (`BoardClocks`), amber from 80 %, red past, computed when drawn (never ticked); "Raise budget" is `RunController.raiseBudget`.
4. **Away summary.** Opening a session whose turns ended while it wasn't shown (the sidebar's unread): one card at the first unseen
   turn — turns, files changed (+/−), tests the agent ran and their verdict (`ToolRecord` exit codes for test commands), decisions
   (plans approved, questions answered), what waits on you — from what the session already holds; no model call.

## 2. Visibility

5. **Live plan strip.** Above the composer: the current step, "3 of 7", a thin bar, the list on click. Claude's `TodoWrite`, Codex's
   `turn/plan/updated`, Apple's `updatePlan`. Hidden with no plan.
6. **Subagent lanes.** A subagent's rows become a lane under its call: its prompt line, live feed, tools, time and cost, folded once
   done. Claude's `Agent` events, Codex's collab agents; Apple has none.
7. **Background processes.** An inspector tab, Processes: each background shell or dev server the agent started, its command, port
   (read from its output), live log tail and Stop (Claude: `KillShell`'s control path; Codex: `command/exec/terminate`). Apple: none.
8. **Context meter + compact.** The header's meter (context used of the window, from each engine's report), amber at 80 %, and
   **Compact now** (Claude `/compact`, Codex `thread/compact/start`, Apple's summary), with what was summarized shown as a folded turn.

## 3. Control

9. **Rewind to a turn.** On a turn's menu: **Rewind to here** — a dry run first (Claude `rewind_files dry_run`, Codex/Apple the
   checkpoint's diff) listing the files and lines that go back, then the user's confirm restores files and conversation together.
   Never while a turn runs; a rewound session's later turns are kept as a folded branch.
10. **Edit & resend.** A past prompt's Edit: the text in place, ↩ runs it from that point (rewind of the conversation, not the files
    unless asked), the old answer kept as a branch with ‹ 1 of 2 › to switch.
11. **Manage the queue.** Queued follow-ups as chips above the composer: drag to reorder, click to edit, merge, delete
    (`AgentSessionStore.queue`, already ordered; edit/merge/delete are new store calls). Steer now stays.
12. **Fork from any turn.** A turn's menu: **Fork from here** into a new session with the conversation up to there, picking another
    model or engine (the engine menu); Claude `--fork-session --resume-session-at`, Codex `thread/fork`, Apple a copy.

## 4. Composer

13. **Paste images.** Paste or drop images: thumbnails in the composer and the bubble; Claude image blocks, Codex image input, Apple
    the Vision text (the chip says so). Kept as files in the session's folder under `.luna/attachments/` only while the session lives.
14. **Voice dictation.** Hold ⌃⌥V (Talk to Chat's key, while the window's composer has focus) to dictate into the field
    (`SpeechSession`, on the Mac), the wave in the field, never sent until ↩.
15. **Prompt snippets.** Saved prompts per Mac and per project, under `/` as their own section, placeholders filled from the session
    (`{ticket}`, `{branch}`, `{pr}`, `{selection}`), edited in Settings → Sessions.
16. **Compare engines.** From the composer's menu: send one prompt to two engines at once, each in its own worktree
    (`<repo>-worktrees/compare-<n>`), side by side in the thread; **Keep this one** keeps that worktree's diff (applied to the
    session's folder only on the click) and closes the other.

## Rules kept

- Nothing new acts by itself: rewind, fork, compact, keep, stop, looks right are the user's clicks, each after its confirm where it
  changes files.
- Views read the island's `Motion` tokens and Reduce Motion; no display-rate timelines; the plan strip and lanes update on the
  stream beat (`streamBeat`), never per piece.
- Every new pure decision gets its tested type under `Features/*/Logic/` (`SessionPlan`, `AwaySummary`, `Checkpoints`, `QueueEdit`,
  `Snippets`, `CompareRun`); views stay thin.
- `docs/notch/AGENTS.md` gets each wire shape as it is built, with the version and date it was verified.

## Session, next (from Ghostex)

The rest of the session work mapped from Ghostex (`docs/notch/GHOSTEX-SESSION-GAPS.md`), behind the same `sessionTools` flag. Stack A,
the data the rest reads, has shipped:

- **Times and numbers.** Each message keeps when it was sent (`AgentMessage.sentAt`, saved with the session); the user's prompts are
  numbered #M1, #M2… in thread order, queued and steering ones not yet (`MessageNumbers`).
- **A draft per session.** Switching sessions swaps the composer's text: each session, terminal ones too, and the new-session hero
  keep their own, in memory only (`SessionDrafts`); a row with a draft reads "Draft: …" in italics. Off, one draft for all, as before.
- **Thinking.** Claude Code's `thinking` blocks and Codex's `reasoning` item reach the session as `.thinking`, kept as a `.thought`
  message before the reply (`docs/notch/AGENTS.md` has the shapes).
- **Markers.** A stop, a model or mode change, a compaction and a prompt a hook refused leave a `.marker` message (`ThreadMarker`).
  A compaction's marker says what it came to only once the next count arrives.

Stack B, reading the thread (`docs/notch/AGENTS.md` §3 has the whole of it), has shipped:

- **Find** (pin 1): ⌘F, `ThreadFind` + `ThreadFindBar`. Matches in the rendered words are lit by counting occurrences, so a word
  that only appears in a link's address or Markdown markup is found in the source but not lit.
- **Copy** (pin 3): `ReplyText`, `ReplyFooter`, `CodeBlockCard`; ⌘⇧C and ⌘⇧;. The fence's `file:line` is read from its info string
  (` ```swift HookServer.swift:413 `).
- **Thinking** (pin 5): `ThoughtRow`. A turn's thoughts sit together before its work, where the canvas has one; the seconds count
  from the message before the thought to the thought, since a thinking block arrives whole once it ends.
- **The prompt rail and "N new below"** (pin 6): `PromptRail`, `PromptRailView`. The prompt in view is the first on screen
  (`onScrollVisibilityChange`); ⌥↑ ⌥↓ work while the thread has the keys (a click in it), so the composer keeps its own ⌥↑.
- **Failure cards and quiet retry** (pin 7): `RunFailure`, `FailureCard`, `AgentSessionStore.retryNow` / `stopTrying`. A turn sent
  with images isn't retried by itself (Try now isn't offered for it either); the countdown shows the system's relative time
  ("in 8 sec").
- **The selection bar** (pin 8): `QuoteDraft`, `SelectionBar`. SwiftUI's selectable text has no selection API, so the bar shows where a
  drag or double click let go inside the thread (a local mouse monitor while the thread shows) and reads the words on its click
  through the responder's Copy, the pasteboard restored. A plain drag over empty space offers it too; its buttons then do nothing.
  The quote lands in the composer as `> …` lines, not the canvas's chip.
- **Times, numbers, long prompts** (pin 10): under each prompt its time and #M; `LongPrompt` folds over 12 lines or 900 characters.
- **Markers and how much to show** (pins 26, 38): `MarkerRow`, `ThreadDetail`; Summary · Normal · Detailed sits at the thread's top
  right. In Summary the work's line still opens on a click.

Stack C, the composer (`docs/notch/AGENTS.md` §3 has the whole of it), has shipped:

- **↑ recall and Sent messages** (pin 4): `PromptRecall`, `SentMessages`, `SentMessagesPopover`. A rewind now keeps the prompts it drops
  beside the session (`AgentSession.rewound`, saved), so both offer them. The list opens from a chip in the composer's chip row (a clock)
  rather than above the box; Jump is off for a rewound prompt, which has no place left in the thread.
- **Drops and Luna's viewer** (pin 9): `SessionPictures`, `ImageViewer`. The stream carries a Read's path, not its picture: a picture
  the agent read is drawn from the file on disk, under its Read row, and says so if the file is gone. Pictures go in thread order.
  A dropped file other than a picture is a pill with its name, made unique as the paperclip's are, rather than a number.
- **Compact first** (pin 27): `ColdCache`. The facts are the context meter's (`contextUsed` / `contextWindow`) and when the last turn
  ended (`AgentSession.turnEndedAt`, in memory; after a relaunch the session's last activity). Claude's cache is taken to live 5 min and a
  compaction to keep a tenth of the context, both named in the type.
- **A key in the message** (pin 28): `SecretLike`. Asked on ↩, ⌘↩ and the editor's Send, in a session, the hero and a terminal row.
- **Stash and snippets** (pin 29): `DraftStash`; the prompt's ⋯ gains Copy and Save as snippet… (`SnippetSheet`, now shared with
  Settings).
- **Model favourites** (pin 30): `ModelFavourites`. Stars are set in the window's model list; the order also leads a terminal row's
  list, the notch's lists and a ticket's Runs on. The Settings pickers and the board's New task and project sheets keep their order.
- **The bigger editor and the note** (pins 31, 33): `PromptEditorSheet`, `SessionNoteChip`, `AgentSessionStore.setNote`. The sheet
  names what the message runs on in its header instead of repeating the chips; change them in the box. Line numbers count lines,
  so a long line that wraps takes one number.
- **`+` a session, `#M` a message** (pin 32): `MentionRef.session`, `SessionMentions.sessionCandidates` and `context(session:)`,
  `messageReferences` / `context(references:)`. The window's composer only; the notch's keeps `@`. Copy reference sits in the
  prompt's ⋯.
- **Dictate an answer** (pin 35): `QuestionCard`'s mic, held. The window's question card; the notch's card keeps its keys.

Stack D, across sessions (`docs/notch/AGENTS.md` §3 has the whole of it), has shipped:

- **Previous sessions** (pin 12): `PreviousSessions`, `PreviousSessionsView`, `AgentSessionStore.previous` / `restore` / `deleteForGood`.
  Previous is a page in the detail pane, opened from the sidebar's foot, rather than the canvas's card beside it. With the flag off
  nothing is purged, so what was kept stays for when it comes back on.
- **Search every session** (pin 11): `SessionSearch`, `SessionSearchView`. "Everything" at the field's end is a switch: off, the field
  narrows the list by titles as before. A Previous hit offers Restore (which lands on the message); the canvas's Fork from here is left
  out. Codex threads are searched by their preview only: `thread/list` carries no turns.
- **From Claude Code and Codex** (pin 13): `OutsideSessions`, `OutsideSessionsView`, `AgentSessionStore.adopt`. A Claude transcript
  shown in Luna brings its prompts and replies into the thread (400 at most, 4,000 characters each); a Codex thread comes with none.
- **Needs you** (pin 15): taken out at review. What waits on you is in the notch's Inbox, "N need you" and the card in its session's
  thread, so the sidebar doesn't repeat it.
- **Shelves** (pin 16): `SessionShelves`, `AgentSessionStore.pin` / `snooze` / `park`. ↑ ↓ move a ring and ↩ opens it, so with the flag
  on ↩ no longer renames (double-click and Rename… still do). The folds open on a click rather than staying one line.
- **Markdown and its own window** (pins 17, 37): `TranscriptMarkdown`, `ExportSheet`, `SessionWindows`. The sheet opens from the
  header's ⋯ and has no "From here" there (it is offered only when asked from a message, and nothing asks from one yet).
- **Close when it finishes; empty ones** (pin 48): `AutoClose`, `AgentSessionStore.closeWhenDone`, Settings → Sessions' Close empty
  sessions. A failed turn never closes by itself.

Stack E, runs and engines (`docs/notch/AGENTS.md` §1c, §1d and §3 have the whole of it), has shipped:

- **A ticket's run in its own worktree** (pin 14): `RunFolder`, `RunWorktrees`, `RunController.wantsWorktree`. Per project in
  the project's settings (Own worktree: Always · When another run is working, the default · Never), kept on `BoardProject.runWorktree`; the
  run remembers its folder (`BoardRun.worktree`) so a reply resumes there. The folder is named for the ticket
  (`<repo>-worktrees/luna-42-<slug>`) even when a Jira link names the branch. Start's line says "in luna-notch-worktrees/…" on the
  inspector, the page and the card; the hover too.
- **Codex in a terminal** (pin 18): Codex 0.171's own hooks (`~/.codex/hooks.json`) rather than `config.toml`, which Luna doesn't
  write at all: Codex runs a hook only once the user trusts it in its own review ("Hooks need review"), and Luna never writes that
  trust (`CodexHooks`, `CodexHookInstaller`, Settings → Mod's Codex in a terminal, `tools/plugins/luna/codex/luna-codex-hook.js`). Status
  and approvals: Codex's `PermissionRequest` hook can hold an approval, so the notch's card answers it; questions stay in the terminal.
- **The Session tab, fuller** (pin 25): `SessionDetails`, `ContextBreakdown`, `SessionDetailsCards`. The six rows are Claude Code's
  thirteen categories folded (agents and skills into Tools, MCP instructions into MCP tools, the compaction reserve into Free).
- **A terminal view inside Luna** (pin 36): `PTYProcess`, `TerminalScreen`, `TerminalSession`, `TerminalView`. From the header's ⋯
  (Open in terminal view); a session on an API key isn't offered it (no key reaches a terminal). Colours as Terminal draws them,
  no background colours, no mouse reporting.
- **OpenCode** (pin 50): `AgentKind.opencode`, `OpenCodeTransport`, `OpenCodeStream`, `MoreAgents`. A session's engine in the
  window's harness switch once installed; not a board engine choice (the five stay five). Built from Ghostex's OpenCode 2 driver,
  not checked live (OpenCode wasn't installed). Cursor, Gemini and Copilot CLIs are listed, not run.
- **One home for skills** (pin 51): `AgentSync`, Settings → Agents' One home for skills. The backup is of Luna's record of its links
  (nothing else is overwritten: a place taken is reported and left).

Stack F, cards and rich replies (`docs/notch/AGENTS.md` §3 has the whole of it), has shipped:

- **Questions** (pin 19): `QuestionPick`, `HookServer.markForLater`. The pick's ↩ is the window card's default button, as Allow's
  already was, and gives way while Something else has words. The canvas's "1–3 pick" keys and Next question are not built: a digit
  in the window would land in the composer, and Claude Code answers a call's questions together. The pill says "below": the card
  always ends the thread. Codex's default option is read from `default`, `isDefault` or `recommended` on an option (not seen live).
- **The diff in an approval** (pin 20): `ApprovalPreview`. Line numbers aren't drawn (the request carries the strings, not where
  they sit, and nothing is read from disk for it); "⋯ N more lines" opens the rest in the card rather than Changes, which only
  knows what was written. Allow keeps ↩, not the canvas's ⌘↩; Always allow keeps its name.
- **Side question** (pin 21): `SideQuestion`, `AgentSessionStore.askAside` / `aside(of:)` / `discardAside`, `SideQuestionPanel`.
  A panel over the composer rather than a frosted sheet beside the thread; Bring back also discards the fork.
- **Links and tables** (pin 22): `ReplyLinks`, `ReplyLinksLive`, `ReplyLinkCache`, `TableGrid`. Links are worked out when a reply
  is first drawn finished and kept: a pull request opened after that isn't linked in older replies.
- **Mermaid** (pin 22): `MermaidFlow`, `MermaidView`. Nodes are a fixed 140 × 34; subgraphs are drawn flat; `&` is not read.
- **Run in terminal** (pin 23): `TerminalLauncher`. Terminal's `do script` always presses return, so the words reach the prompt
  through zsh's own `print -z`; Ghostty, kitty, WezTerm and Alacritty open on the folder with the command copied.
- **Subagents** (pin 24): `SubagentStrip`, `SubagentThread`, `SubagentSnapshot.lines`. Wire shapes are the ones Stack E's lanes
  verified (Claude Code 2.1.308, Codex 0.164.0); a Codex child's items reaching the parent's connection was not seen live.
- **Read aloud** (pin 34): `Speakable`, `ReadAloud`, `ReadingBar`. Stop has no esc (the composer's esc stops the agent).
  CLAUDE.md's "Replies are text only" now speaks of Luna Actions; a session's reply is read only as above.

Stack G, when the agent waits, stops or asks (`docs/notch/AGENTS.md` §3 has the whole of it), has shipped:

- **A step only you can do** (pin 45): `SessionAsks`, `SessionAskDesk`, `InboxQueue.Kind.step`, `StepCard`. The call holds for 5
  minutes at most (Codex's tool timeout is 360 s; Claude Code's own MCP tool timeout was not checked live), then says the step is
  still open; a later Done reaches the agent as a message, which is your click. Apple's runner and OpenCode have no Luna MCP server,
  so they have neither tool.
- **The agent asks for a key** (pin 46): `SessionSecrets`, `SecretRequestCard`, `AgentTransport.setSecrets`. The key reaches the
  next turn's process, not the one asking (each turn is its own process): the reply says so. Asked in the thread only, never the
  notch, which has no secure field.
- **Gone quiet** (pin 41): `StallWatch`, `StallCard`, `InboxQueue.Kind.quiet`. The rung shows it as it shows what needs you (the
  Inbox's count) rather than a rung of its own, so the count and the cards agree; the card's minutes are read when it draws.
- **Continue after a limit** (pin 42): `ArmedSend`, `LimitCard`. Only for a session whose limit event named its reset; the canvas's
  "Its queue is held" isn't said, as a limit doesn't hold the queue.
- **Send at, send when, schedules** (pin 43): the composer's clock chip offers set times (30 minutes, an hour, tomorrow at 09:00)
  rather than a free time field, and the sessions at work; armed sends carry the words only, not `@` mentions or attachments.
  Schedules (`SessionSchedule`, `ScheduledRuns`, `SchedulesSection`) ride `PlanClock`, which now runs for them with the board off;
  a skipped firing is said on its row, not by the buddy.
- **Autopilot** (pin 44): `Autopilot`, `AutopilotSheet`, `HookServer.autopilot`. Claude Code and Codex sessions; a compound
  command (`;`, `&&`, `|`, a redirect) always asks; links are followed when judging inside or outside (a link in the folder leading out is outside); a Glob pattern, a Grep glob and the folder a Codex command runs in are judged too.
- **Boosts** (pin 49): `Boosts`, `BoostStore`. "Show me options" asks for three options in the reply: Live pages are Stack H's.
  Second opinion doesn't send: the fork waits with its question in the composer.

Stack H, the coordinator and Live pages (`docs/notch/AGENTS.md` §3 has the whole of it), has shipped:

- **A coordinator and its threads** (pin 39): `ThreadReports`, `WorkItems`, `CoordinatorPlanCard`, `WorkPanel`. Coordinator is a
  chip on the hero (Claude Code and Codex: the agents Luna's MCP reaches); the session is told its role after its first words. A
  thread's last reply at each turn's end goes to its coordinator as one message, "Thread report · <name> · 10:41", drawn as a card;
  reports wait while the coordinator works and go together as its next message, after any message of yours queued before them. A
  thread's held approval or question shows in the coordinator's thread as the thread's own card (Open thread beside it). The Work
  panel takes the inspector's place for a coordinator; its rows open their thread. Threads nest under their coordinator in the
  sidebar even from their worktree folders. A plan not yet started is held in memory only (a relaunch drops it; the coordinator
  can propose again), and Change the plan puts the card away rather than editing it: tell the coordinator what to change.
- **Coordinator tools** (pin 40): `CoordinatorTools`, `CoordinatorDesk`, `LunaMCPHost.Role` (from the run's `LUNA_ROLE`, set by
  `AgentSessionStore.open` and on each wake). `thread_propose`, `thread_send`, `thread_read`, `work_update` for a coordinator;
  `thread_report` for a thread. Start N threads makes each worktree beside the repository (branch always `luna/…`, `-2` on a clash),
  starts the thread with its prompt and tells the coordinator which started; six threads at most. A thread's engine is Claude Code or
  Codex (Apple's runner and OpenCode have no Luna MCP). Luna starts every thread of the plan at the click, each with its prompt, and
  none later by itself: a thread drawn as "after 1 and 2 report" starts too, and the coordinator tells it when with `thread_send`.
- **Live pages** (pin 47): `LivePages`, `LivePageStore`, `LivePageWindow`, `LivePageCard`. `page_show` for every Luna-run Claude Code
  and Codex session; the card sits with the other asks at the thread's end rather than at the turn that made it. The window shows
  one option at a time as tabs (the canvas draws them side by side), each a fresh `WKWebView`. A page's own `pick` only points at its
  option (a hand on the tab); Pick A, Luna's button, sends "I picked A · Fade". Ask for another sends "None of these: show me other
  options." from its click. The rule list is compiled once and nothing loads until it is in.

### The canvas's pins, each to what shipped

Every pin of the "From Ghostex" section (1–51) shipped behind `sessionTools`; none was skipped whole. Where a slice chose differently
from the canvas it says so above, stack by stack.

| Pin | What | Slices | | Pin | What | Slices |
|---|---|---|---|---|---|---|
| 1 | Find in chat | B1 | | 27 | Compact first on a cold cache | C4 |
| 2 | A draft per session | A2 | | 28 | A key in the message | C5 |
| 3 | Copy a reply, code blocks | B2 | | 29 | Snippet, stash | C6 |
| 4 | ↑ recall, Sent messages | C1, C2 | | 30 | Model search, favourites | C7 |
| 5 | Thinking shown | A3, B3 | | 31 | A bigger editor | C8 |
| 6 | Prompt rail, N new below | B4 | | 32 | `+` a session, `#M` a message | A1, C9 |
| 7 | Errors that say what to do | B5 | | 33 | A note on the session | C8 |
| 8 | Quote a selection | B6 | | 34 | Read aloud | F8 |
| 9 | Drops, Luna's viewer | C3 | | 35 | Dictate an answer | C10 |
| 10 | Times, numbers, long prompts | A1, B7 | | 36 | Terminal view | E5 |
| 11 | Search every session | D2, D3 | | 37 | A session in its own window | D7 |
| 12 | Previous sessions | D1 | | 38 | Summary · Normal · Detailed | B8 |
| 13 | From Claude Code and Codex | D4 | | 39 | A coordinator and its threads | H1, H3 |
| 14 | A worktree per run, removed on merge | E1, E2 | | 40 | Tools to drive threads | H2 |
| 15 | Needs you in the window | removed at review | | 41 | It has gone quiet | G3 |
| 16 | Pin, snooze, park | D6 | | 42 | Continue after a limit | G4 |
| 17 | Save and copy as Markdown | D7 | | 43 | Send later, schedules | G5 |
| 18 | Codex in a terminal | E3 | | 44 | Autopilot | G6 |
| 19 | Questions: pick, previews, For later | F1 | | 45 | A step only you can do | G1 |
| 20 | The diff in an approval | F2 | | 46 | The agent asks for a key | G2 |
| 21 | Side question | F3 | | 47 | Live pages | H4 |
| 22 | Links, tables, diagrams | F4, F5 | | 48 | Close when it finishes; empty ones | D8 |
| 23 | Run in terminal | F6 | | 49 | Boosts | G7 |
| 24 | Subagents | F7 | | 50 | More agents | E6 |
| 25 | The Session tab, fuller | E4 | | 51 | One home for skills | E7 |
| 26 | Markers in the thread | A4, B8 | | | | |

Not drawn and not built, as the canvas says: other computers, a phone app, links that open a session, sharing a live chat, team
sync, cloud sessions.
