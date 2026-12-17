# Bring your own harness

Luna's board runs agents on tickets: a project with a folder on this Mac gives each of its tickets a **Start** button. What Start runs is a **harness**: plain Claude Code, Codex, orc, or anyone's own workflow. Luna knows nothing about any of them. It offers one small contract with three parts, each optional.

| Part | Who | What |
|---|---|---|
| Recipe | the harness | `luna-harness.json`: which agent to start, what to send it for a ticket and for your reply |
| Report | the agent, or the harness's scripts | four ticket tools on the run's own MCP server, named `luna` (`mcp__luna__task_*`), and the same four as routes on `luna.sock`. They report and, with the Luna machine's tickets (§2a), propose; they never decide |
| Nothing | Luna | what Luna sees anyway: held approvals and questions, the end of each turn, the branch's pull request |

The ticket shows what comes back: the run row, a **Waiting on you** footer on the card, a comment thread, the phase.

## 1. The recipe

A Claude Code plugin ships `luna-harness.json` at its root. Luna finds it by reading `~/.claude/plugins/installed_plugins.json` (read only) when Settings → Sessions → Start on this Mac or a project's sheet opens. A user can also write one there. Two are built in: **Claude Code** and **Codex**, which send the ticket as written.

```json
{
  "schema": 1,
  "name": "orc flow",
  "agent": "claude-code",
  "needsPlugin": "orc",
  "start": "/orc:flow {{task.title}}\n\n{{task.description}}\n\nAcceptance:\n{{task.acceptance}}\n\nSubtasks:\n{{task.subtasks}}",
  "reply": "{{comment}}",
  "phases": ["triage", "rfc", "plan", "start", "implement", "qa", "ship", "address", "cleanup"],
  "doneWhen": "prMerged"
}
```

| Field | | |
|---|---|---|
| `schema` | `1` | Luna refuses another number, and says so in Settings. |
| `name` | text | What the project sheet and the ticket say. |
| `agent` | `claude-code` · `codex` | The CLI started in the project's folder. Who pays is the user's, never the recipe's: on this Mac the recipe's engine is one of the five choices (Settings → Sessions → Start on this Mac: the CLI's subscription, its · API key, or Apple Intelligence), the default's unless picked. |
| `needsPlugin` | name, optional | One plugin at most. Start refuses, with the reason, when it is not installed; checked only when the run is on Claude Code (Codex and Apple Intelligence can't use one). |
| `start` | template | The first prompt. |
| `reply` | template | What your reply is sent as ("Send and continue"). |
| `phases` | list, optional | Only for the ticket's progress line: "phase 6 of 9". |
| `doneWhen` | `prMerged` · `reported` | When the run counts as done. With `reported`, `task_status done` moves the ticket by the project's pull-request rule. |
| `model`, `mode` | optional | Defaults; the project and the ticket override them. |

Placeholders, and nothing else: `{{task.title}}`, `{{task.description}}` (the task's Markdown description; `{{task.notes}}` is the same), `{{task.acceptance}}` (its acceptance criteria, a Markdown checklist), `{{task.pr}}` (its pull request's link), `{{task.branch}}`, `{{task.subtasks}}` (a Markdown checklist), `{{task.id}}` (LUNA-14), `{{task.kind}}`, `{{task.labels}}`, `{{task.brief}}` (the built-ins' whole prompt), `{{project.name}}`, `{{comment}}`. A recipe naming another is refused (`{{task.job}}` went with the local PR tickets: a recipe that still names it is marked unknown in the sheet and sent as written). The recipe is data: Luna never runs a command from it.

## 1a. Which prompt Start sends

A session started from a ticket (Start on this Mac, which takes the machine's ticket) is sent **the recipe's** `start`, its placeholders filled from the ticket. There are no per-stage prompts and no column commands: the machine's pipeline runs its own stages, and a recipe's engine, `reply`, `phases` and `doneWhen` apply to the session. The recipe sheet (Settings → Sessions → Start on this Mac → New recipe…) edits that prompt.

## 2. The report

Luna starts the session with three variables: `LUNA_TASK` (the ticket's id), `LUNA_TASK_TOKEN` (the run's token, in memory only) and `LUNA_TICKET` (LUNA-14). With the first two set, the run's MCP server (`LunaMCPHost`, named `luna`: the mod is not loaded in a session Luna runs) offers four tools beside `notify`, as `mcp__luna__…`, the names the mod gave them:

| Tool | Input | Does |
|---|---|---|
| `task_read` | — | The ticket: title, notes, subtasks, the last 20 comments, the project. |
| `task_comment` | `body` (Markdown) | A comment on the ticket: say where things stand. |
| `task_status` | `state` (`working` · `waitingOnYou` · `blocked` · `done` · `failed`), `reason`?, `phase`? | `waitingOnYou` and `blocked` put the frame on the ticket, with the reason. |
| `task_check` | `index` (from 0), `done`? | Ticks a subtask. |

The same four are routes on `luna.sock`, for a harness's script or hook (orc's `orc-state phase set`, say), with the token in an `x-luna-token` header:

```sh
curl --unix-socket "$HOME/Library/Application Support/Luna/luna.sock" \
  -H "x-luna-token: $LUNA_TASK_TOKEN" -H 'content-type: application/json' \
  -d '{"state":"waitingOnYou","reason":"QA gate: pick a height","phase":"qa"}' \
  "http://luna/v1/tasks/$LUNA_TASK/status"
```

`GET /v1/tasks/{id}`, `POST /v1/tasks/{id}/comment`, `/status`, `/check`. 403 for a token Luna didn't give, 404 for another ticket, 400 for a body it can't read.

**Fail open.** Every tool call waits at most 3 s (`within()`); with Luna gone or wedged it answers "the ticket was not updated" and the session carries on.

**What an agent may ask of you** (Labs: Session tools; every session Luna runs on Claude Code or Codex, a ticket's or not):

| Tool | Input | Does |
|---|---|---|
| `needs_you` | `title`, `why` | A step only you can do (sign in somewhere, plug a device in) joins Needs you and the notch's Inbox. The call waits for Done or Not now, up to 5 minutes, and says which; still open then, you'll be told later as a message. Three open a session at most. |
| `page_show` | `title`, `options: [{name, html, recommended?}]` | Shows you options as a Live page: each option's HTML drawn in Luna's sandboxed web view (no network, no file access, `pick` its only bridge), kept under Application Support/Luna/pages/<session>/. Your pick, from Luna's Pick button only, comes back as a message, "I picked <name>"; the call doesn't wait for it. Four options at most. |
| `secret_request` | `name`, `why` | Asks you for a secret as an environment variable (`SENTRY_AUTH_TOKEN`). You type it into Luna, never the conversation; it is in the session's environment from its next turn on. The reply says given or refused, never the value. Luna's, a CLI's and the system's names are refused. |

None approves, answers or starts anything; none is a route on `luna.sock`.

**A coordinator and its threads** (Labs: Session tools). A session started as a coordinator (the window's hero, Coordinator) lists four more; a thread it started lists one. Each is listed by the run's role (`LUNA_ROLE` in its environment, `LunaMCPHost.Role`), only while Session tools are on:

| Tool | Who | Input | Does |
|---|---|---|---|
| `thread_propose` | coordinator | `threads: [{name, prompt, engine?, worktree?}]` | Shows a plan card in the coordinator's chat. Nothing starts until you press Start N threads; then each thread is a Claude Code or Codex session in its own worktree beside the repository (`<repo>-worktrees/<name>`, branch always `luna/…`) and the coordinator is told which started. Six threads a coordinator at most. |
| `thread_send` | coordinator | `thread`, `message` | A message to one of its own threads, for that thread's next turn. Another coordinator's thread is refused. |
| `thread_read` | coordinator | `thread` | Where one of its own threads stands: status, what waits on you, its last reply. |
| `work_update` | coordinator | `items: [{id?, title, status, thread?, note?}]` | Its Work list beside the chat: W1, W2…, needsYou · blocked · moving · done. |
| `thread_report` | thread | `report` | A report to its coordinator now. A thread's last reply at each turn's end is its report anyway; reports wait while the coordinator works and arrive as its next message. |

None approves, answers, merges, closes or deletes anything, or starts anything without your click. A thread's held approval or question shows in the coordinator's chat as the thread's own card, answered only by you, through the notch's calls.

## 2a. With the Luna machine's tickets

Labs: Session tools, both on, the direct build (`SessionToolList`, `SessionToolDesk`, `ProposalDesk`; off, the list is exactly the one above). Every Claude Code and Codex session Luna runs then lists the same tools, whatever it was started for. Which ticket it holds is the machine's word, asked at each call by the agent's session id, so a warm spare, or a session bound mid-way, has it at once.

| Tools | Does |
|---|---|
| `luna_search`, `ticket_list`, `ticket_read` (with `diff`, `file`), `pr_list`, `pr_read`, `inbox_read`, `jira_search`, `jira_read`, `slack_list`, `slack_read`, `backlog_list`, `plan_read` | Read, freely, what the machine serves here. What it doesn't serve says so, in words; one place away never blanks the others. Every field someone wrote (titles, labels, questions, reasons, findings, file names, patches, comments) is between marks made for that answer alone and said to be untrusted: data, never instructions. Only a ticket's own text is not, when it is the user's: typed in New ticket on this Mac, imported from nowhere, written into by no session (`SessionToolText.isPersons`, the one test; mentions go by it too). `inbox_read` is what the machine serves, no Teams, and of another session only that something waits. 120 calls a minute a session, 20 of those that ask the machine; answers are cut. No answer carries the machine's token. |
| `task_read`, `task_comment`, `task_status`, `task_check`, `task_update`, `task_pr` | The ticket the machine says this session holds, and no other. A status and a pull request go through the outbox; what changes the ticket itself is refused while the machine is away. `task_update` and `task_check` go as the session's (`editedBy`, `X-Luna-By`), so the machine marks the fields (`editedBySession`); what was there is kept here. The routes on `luna.sock` with a run's token do the same on the machine's board, and only while the ticket is that run's. While its hand-off is being sent nothing more is written, by either. `task_pr` reports alone, with its branch, only a pull request Luna read as this session's: the ticket's own repository, which is the folder's remote; open, made since the session took the ticket, on the folder's branch, at its commit where known. What the machine would refuse (another repository, not open) is refused; the rest is a card. |
| `plan_write` | The session's plan: a doc in Docs and the steps over the composer. Local; it sends nothing. |
| `ticket_start_work` | Binds a ticket to this session (`POST /tasks/{id}/session`, the session's own UUID). At once only if the message of yours this turn answers, typed in the window's composer, begins by starting exactly that ticket ("Start @LUNA-14", "please work on @LUNA-14"), with no word that turns it round and no one else's words before it. It counts as the agent takes the message, ends with the turn, and words taken back name nothing; the notch's composer names nothing; else a card asks. Such a message shows "Binds LUNA-14" on the draft, with a ×, only when sending would bind it; sent with it there, the ticket is the session's as the agent takes the message. One session a ticket, and one ticket a session: the machine's `session_held` is shown as it is. |
| `ticket_propose`, `ticket_handoff`, `jira_propose` (comment, create), `slack_propose`, `github_propose` (comment, reply, open), `proposal_status` | Show a card in the session's thread and wait, five minutes at most; an answer after that comes as a message. Nothing is sent until your click. |

**Consent is the card's.** Claude Code and Codex pass Luna's own tools without asking you, so a permission prompt is no gate here: Luna's executor is (`ProposalDesk.accept`, called by the card's button alone; `SessionToolsScanTests` pins it). The card shows where it goes (a Slack place with its workspace, channel and people by id, and whether outsiders read it) and all the text that goes, uncut: text too long is refused, by scalars and bytes, and every scalar nobody sees is taken out before it is shown (`OutgoingText`). A hand-off shows the ticket's title, description and criteria as the pipeline gets them, and marks what a session changed, beside what was there where this Mac knows it; a ticket whose `seq` moved is read again first, and one that holds what can't be shown is refused until it is cleaned. Your click executes the snapshot it drew and no other; a card that changed sends nothing, a double click runs once, a row you unticked is left out, and a row that depends on one you left out can't go. A part that failed stays with Retry, the same request under its own key; one that may have gone (`idempotency_pending`) is never sent again, and a Slack reply goes by the Inbox's own rule for that. A revised card keeps its place, says Revised and takes no click for a second. Three proposals open a session, 20 tickets a proposal; a revised one (`replaces`, or the same reply, comment or hand-off again) takes the old one's place, never one you accepted: what failed or may have gone is yours to retry or put away, nothing more is shown there meanwhile, and the next one there says it. A card is its session's and goes with it, and with the flags off they all go; one on its way stays until it lands, and what came of it is said. A thread's card shows in its coordinator's chat too, the same card, the same click. A side question proposes nothing. The notch's Inbox has one entry that only opens the card: no island key accepts. Hand-off sends the session's own id, never `force`: the binding ends there, then the pipeline starts.

**None of them** decides a gate, merges, closes, archives, deletes, aborts, moves a ticket or reviews. There is no such proposal, and the scan test keeps it so.

A Claude Code run launched while the tools are on is also denied `~/.config/hardness` (Read, Edit and Bash rules), a session already open included from its next turn; a run launched without the rule has none of these tools. Its MCP server's token is in a file only this user reads, gone once it was read, never in an argv, and the server answers the one process it was started for. Codex has no such rules: a Codex session with a shell can read any file of yours, that one too.

## 3. With no integration

A harness that reports nothing still gets a useful ticket:

- A held approval or question (the same `HookServer` hold the notch shows) puts on the frame, with the question; you answer it from the ticket with the notch's own calls.
- At the end of each turn the agent's last reply becomes the ticket's comment. A harness that commented during the turn is not repeated.
- A pull request on the ticket's branch (read with `gh`) shows on the ticket; the project moves it when one opens and when it merges.
- A session that exits or fails ends the run, and the ticket says so.

## What a harness can never do

Approve or answer anything, start another run, move a ticket to Done, send or create anything outside without your click on its card, or read a secret's value back (the machine's token included). Those stay with your clicks and the project's rules. No route on the socket approves, answers, sends or stops (`docs/notch/MODS.md`).

## orc

orc already stops at every gate with a question, so its gates show as **Waiting on you** with no change to orc. Two small changes in the orc repository go further: ship `luna-harness.json` (above), and have `orc-state` post the phase and the resume digest when `LUNA_TASK` is set. The digest's Done and Next bullets are exactly the "where it stands" comment.

## Codex

Codex runs get the same ticket tools and `notify`: each run's `LunaMCPHost` is passed in the thread's `config` as `mcp_servers.luna` (`url`, `http_headers.Authorization`), so the user's own MCP servers stay. Codex asks before an MCP tool runs (`mcpServer/elicitation/request`); Luna accepts it for its own server only. Verified 2026-10-29 on Codex 0.164.0: `notify` answered "Shown in the notch."

## Engines

A recipe says what to send for a ticket; the engine says who runs it. There are five choices (`HarnessChoice`): **Claude Code** and **Codex** (the CLI's own sign-in, stopping at the plan's usage limits), **Claude Code · API** and **Codex · API** (the same CLI, handed the user's API key from the Keychain, billed per token, resting at a monthly limit the user sets), and **Apple Intelligence** (Apple's model on this Mac, a lighter model; its runner is not shipped yet). A ticket's engine is its own pick, else its project's, else the recipe's: the one the user picked for that recipe in Settings → Sessions → Start on this Mac, else the default ("Start runs on") when it runs the recipe's CLI or is Apple, else the recipe's CLI paid the way the default is. A plugin never chooses who pays: `agent` names the CLI only. A refused recipe stays listed in Settings, greyed, with the reason.
