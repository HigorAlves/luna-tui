# Ghostex's session and chat features Luna lacks

Mapped on 2026-11-27 from Ghostex's source (`../Ghostex`, main) against Luna on `feat/github-accounts`. Three passes: Ghostex's chat brain
(`packages/gx-chat-core`), its desktop chat screen (`apps/desktop/src/app/native_chat`, `native_sidebar`), and its session server and
orchestration (`server/src`, `packages/gx-core`, `find`, `agent-sync`, `team-sync`). Each Luna verdict comes from a grep or a read in
`apple/Luna`; the ones the priorities rest on were checked again by hand (one window-wide draft, close deletes, no thinking/reasoning
shown, ticket runs in the project folder, no speech out).

Paths: **G/** = `Ghostex/`, **L/** = `luna-notch/apple/Luna/`. Status: **Missing** (nothing in Luna), **Partial** (some of it, said
what). Luna's sixteen session tools (`docs/notch/SESSION-ROADMAP.md`) sit behind the `sessionTools` Labs flag, off by default; "Has" below
counts them.

Ghostex's sources were read from module headers and the main files; behaviours are as their code documents them, not run.

---

## Priorities

Ranked by value to Luna's session and how well it fits Luna's rules. **Fits** = can be built within CLAUDE.md as written.
**Decision** = conflicts with a rule (nothing acts by itself, click-only Start, local only) and needs your call first.

### Tier 1: everyday gaps in the session window (all Fit)

| # | Gap | Why | Ghostex | Luna today |
|---|---|---|---|---|
| 1 | **Find in chat (⌘F)** | Long threads can't be searched; the only way back to an error or decision is scrolling | G/apps/desktop/src/app/native_chat/search.rs, G/packages/gx-chat-core/src/extras/transcript_search.rs | Only the sidebar's title search (L/Shells/Window/AgentSidebar.swift) |
| 2 | **Per-session drafts** | One `@State draft` for the whole window: switching sessions mixes or loses half-typed prompts | gx-chat-core/composer/storage.rs | L/Shells/Window/AgentsView.swift:12 |
| 3 | **Copy actions** (reply as Markdown, code block Copy/Wrap, copy last reply ⌘⇧C) | The most frequent thing after a turn; the thread offers only text selection | native_chat/message_actions.rs, code_block.rs, chat_hotkeys.rs | `.textSelection` only; `codeBlock` has no buttons (apple/Packages/LunaDesign/Sources/LunaDesign/Content/MarkdownView.swift:350) |
| 4 | **Prompt recall: ↑ in an empty box, sent-history panel** | Re-sending or tweaking an earlier prompt is constant | gx-chat-core/composer/history.rs, sent_history.rs; native_chat/keyboard.rs:578 | ↑ only moves the palette highlight (AgentComposer.swift:226) |
| 5 | **Thinking / reasoning rows** | Shows why the agent took a path, not just that it is "thinking" | gx-chat-core/transcript/thinking_card.rs; native_chat/thinking_card.rs | Claude's thinking blocks unread; Codex `reasoning` items skipped (L/Features/Sessions/Engines/Codex/CodexStream.swift:332) |
| 6 | **Scroll-to-bottom button, jump between prompts** (minimap or ⌥↑/↓) | Scrolling up stops auto-follow with no way back | native_chat/scroll_bottom.rs, minimap.rs | Auto-follow only (`pinned`, AgentThreadView.swift) |
| 7 | **Error cards with an action** (Retry, Sign in again, Copy details) and auto-retry of transient API errors | A failure is a red label; the user has to work out what to do | native_chat/api_error_card.rs, delivery_card.rs; gx-chat-core/composer/delivery.rs, transcript/api_errors.rs | `Label(why)` (AgentThreadView.swift:347); held queue waits for a click |
| 8 | **Quote a selection into the composer** (selection bar: Copy · Add to chat · Reply) | Pointing the agent at part of its own reply is a core steering move | native_chat/selection_bar.rs, reply_popover.rs; gx-chat-core/composer/transcript_menu.rs | Nothing; TurnMenu is on prompts only |
| 9 | **Drop files onto the composer; in-app image viewer; thumbnails of images the agent read** | Screenshot-driven work; window drops do nothing today | native_chat/composer_attach.rs, image_viewer/, read_pictures.rs | Paste works (AgentComposer.swift:227); no drop target in Shells/Window and Features/*/Window; images open in Preview |
| 10 | **Message timestamps, long-prompt fold** | Small, constant readability wins | gx-chat-core/transcript/message_time.rs, long_prompt.rs | Neither (PromptBubble, MentionCards.swift:190) |

### Tier 2: across sessions (Fit)

| # | Gap | Why | Ghostex | Luna today |
|---|---|---|---|---|
| 11 | **Full-text search over every session's prompts and replies** | Past work can only be found by title | G/packages/find/src/, G/server/src/chat_search/, server/src/agent_prompt_search.rs | Title and old names only (AgentSidebar.swift:22) |
| 12 | **Previous sessions: closing keeps, restore later** | One click on Close loses the whole history | server/src/previous_session_restore.rs | `close` calls `archive?.delete(id)` (L/Features/Sessions/Live/AgentSessionStore.swift:578) |
| 13 | **Import sessions started outside Luna** (`~/.claude/projects`, Codex `thread/list`) and continue them | Fills the history search needs; already on Luna's own "Later" list (docs/notch/AGENTS.md §4) | server/src/external_sessions.rs, agent_transcripts.rs | Transcripts read for usage and titles only |
| 14 | **Ticket runs in their own worktree; offer to remove it once the PR merges** | Two runs in one project share one checkout today | server/src/work_mode/ (start_work.rs, cleanup.rs) | RunController starts in the project folder (L/Features/Board/Live/RunController.swift, no "worktree") |
| 15 | **Window Inbox for every session** (what needs you across sessions, under or beside the thread) | The window shows only the open session's waiting card | native_chat/work_cards.rs (`work_dock_*`), work_actions.rs | The notch has it (L/Features/Inbox/Live/InboxDeck.swift); the window doesn't |
| 16 | **Sidebar triage: pin, snooze/park, hover actions, ↑/↓ between rows, PR chip on rows** | A long list has no way to put sessions aside or move by keyboard | native_sidebar/unified/ (shelves.rs, filter_bar.rs), hover_actions.rs, keyboard.rs, link_chips.rs | Search and context menu only (AgentSidebar.swift) |
| 17 | **Export / save transcript to Markdown** | Sharing or archiving a session | gx-chat-core/extras/save_markdown.rs; native_chat/save_markdown/ | Fork carries text (AgentSessionStore.swift:529); no export |
| 18 | **Codex (and other) terminal sessions in the notch** | Terminal visibility comes only from the Claude Code mod | server/src/agent_hooks/install/, hookless_activity/ | tools/plugins/luna only |

### Tier 3: richer cards and composer (Fit)

| Gap | Ghostex | Luna today |
|---|---|---|
| Recommended answer marked on a question; one-click inline answers; option previews | native_chat/inline_answers.rs, question.rs | QuestionCard: bare options (AgentCards.swift:142) |
| Answer a question while the agent works; snooze a question; jump to open questions | gx-chat-core/questions/async_controller.rs, later.rs, open_questions.rs | Missing |
| Diff beside a waiting approval | gx-chat-core/transcript/approval_wait.rs | One line of the command or file (ApprovalCard) |
| Side chat (`/btw`): a hidden fork answers beside the main chat, Bring back | server/src/side_chats/; native_chat/side_question.rs, side_chats.rs | Fork makes a full separate session |
| Richer Markdown: `path:line` opens the editor, `#123` links, nested lists, rendered tables, Mermaid | gx-chat-core/transcript/file_paths.rs, issue_links.rs; native_chat/table_preview/, mermaid.rs | MarkdownView is shallow by design |
| Run a command from a reply in a terminal | native_chat/run_command.rs | Missing |
| Subagent drill-in (its own transcript) and a strip summing running subagents | gx-chat-core/extras/subagent.rs, agent_fleet.rs | SubagentLane shows last words (behind Labs) |
| Session details: MCP servers, skills, memory files, context by category | gx-chat-core/extras/session_details/document.rs | Inspector: name, folder, branch, cost, limits |
| Markers in the thread: interrupted, model/effort changed, compacted, `/clear`, hook refused the prompt | gx-chat-core/session/markers.rs, transcript/hook_blocked.rs; native_chat/status_rows.rs | "ended" and failed labels only |
| Compact before sending when the prompt cache has gone cold | gx-chat-core/composer/compact_prompt.rs | Separate Compact now (ContextMeter.swift) |
| Secret-looking text guard before Send | gx-chat-core/composer/secret_like.rs | Missing |
| Save a sent message as a snippet; stash the draft | gx-chat-core/transcript/actions.rs `SavePrompt`, host_actions.rs | Snippets made in Settings only |
| Model search and favourites | gx-chat-core/menus/picker/favorites.rs | ModelPicker has neither |
| Maximised prompt editor | native_chat/maximized.rs | Inline field only |
| `+` mention another session; message ids (`#M12`) to point back at | gx-chat-core/transcript/session_mentions.rs, message_numbers.rs | `@` covers tickets, PRs, Jira, Slack, Teams |
| Session note | gx-chat-core/composer/note.rs | Missing |
| Read aloud (a reply, auto-read, a spoken line when it waits on you) | gx-chat-core/read_aloud/ | No speech out anywhere (no AVSpeechSynthesizer); CLAUDE.md says Luna Actions replies are text only, so this needs a scope call for sessions |
| Dictation in question answer boxes | gx-chat-core/questions/dictation.rs | Composer only |
| Embedded terminal view of the same session | native_chat/terminal_ready.rs, terminal_view.rs | Opens an external terminal (TerminalInspector.swift:227) |
| Pop a session out into its own window | G/apps/desktop/src/app/session_popup/ | Missing |
| View levels (Summary · Normal · Detailed, Quiet View) | gx-chat-core/transcript/view_level.rs, quiet_view.rs | Missing |

### Tier 4: needs a product decision first

These conflict with a written rule in CLAUDE.md or change what Luna is.

| Gap | What it is | Ghostex | Rule it touches |
|---|---|---|---|
| **Coordinator + threads that report back** | One session plans, starts threads in worktrees, gets their final reports, relays their questions | server/src/coordinators/ (brief.rs, relay.rs, work.rs, stall.rs) | Start is the user's click (`RunController.start`); a harness never starts anything (docs/notch/HARNESS.md) |
| Agent-to-agent tools (start / send / read / wait) | MCP or CLI verbs so an agent can drive other sessions | server/src/ghostex_cli/agents/, agents/lead_links/ | Same; `LunaMCPHost` offers only `notify` and `task_*` |
| Stall detection and nudge | 8 min with no output: nudge, then tell you | coordinators/stall.rs, server/src/session_stall_runtime.rs | Telling you is fine; the auto-nudge is an unasked send |
| Carry on after a usage limit (wait for reset or switch account, then continue) | | server/src/accounts/ (limit_wait.rs, continuation.rs) | Unasked send; Luna has no accounts to switch for the CLIs |
| Delayed send, automations (cron prompts) | | server/src/delayed_sends.rs, automations/ | Nothing starts by itself; Luna disallows `CronCreate`/`ScheduleWakeup` in its runs |
| Autopilot (answers for stuck sessions within scope) | | server/src/autopilot/ | Approvals only from your click |
| Needs-you to-dos any agent can add | An agent adds a step only you can do; joins the Inbox | server/src/session_needs_you/ | Fits as a report (like `task_status waitingOnYou`); needs a new MCP tool and a place in `InboxQueue` |
| Secret request card | Agent asks for a key privately; never in the transcript | server/src/secret_requests/ | Keychain rules; doable with care |
| Live pages | Agent-published HTML pages with options; answers go back | server/src/visual_pages/; native_chat/page_card.rs | A web view in Luna and a new trust surface |
| Close after done, empty-session cleanup | | server/src/close_after_done.rs, empty_session_cleanup.rs | Small; closing deletes in Luna, so only after #12 |
| Other computers, phone app, deep links, collab, team sync, cloud sessions | | connected_computers/, remote_access/, push/, collab_shim/, team-sync/, claude_cloud/ | Local, single-user, macOS-first; no URL scheme |
| More agent CLIs (OpenCode, Cursor, Copilot, …) | | gx-chat-core/composer/slash_catalogs.rs, find/src/scan/ | Five harness choices today (`HarnessChoice`) |
| Boosts | One-click add-ons to the next message (make a page, a chart, get a second opinion) | gx-chat-core/extras/boosts.rs | Mostly lean on Live pages |
| Agent Sync (`~/.agents` symlinked into every CLI) | | packages/agent-sync/ | Writes into the user's CLI configs |

---

## Already in Luna (no work)

Fork from a turn (onto any engine) and its branches, rewind (Luna also restores files), edit and resend, the prompt queue with
reorder, edit, merge and steer, compact, context meter, plan / todos, background processes (Claude), approvals and AskUserQuestion,
plan approval (with Docs comments), model, mode and effort pickers, worktree before the first message, push and open a PR,
dictation in the composer, paste images, `/` palette and `@` files, landing on the first unseen turn, unread dots, status colours,
rename and auto-name, resume, the away summary (no model call), snippets.

Luna has things Ghostex lacks: the pinned ticket with phases, budget and clocks; Compare with; line comments on diffs and docs; the PR
tab; MCP elicitation forms; `@` mentions of tickets, Jira issues, Slack and Teams threads.

## Not applicable to Luna

Session auto-sleep, keep-awake leases and idle release (Luna leaves no process between turns), history paging, terminal dialogs
(trust card, `/resume` picker: Luna runs no TUI), answers waiting for the server (local transport), harness noise filtering,
"Switch to Native" for terminal chats.
