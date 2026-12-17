# Luna and Claude Code mods

Mods (Claude Code v2.1.287+): plugins whose JavaScript runs *inside* Claude Code.
- Claude Code calls a mod's handlers on events: tool call, submitted prompt, turn end, settings-hook event. A handler observes, rewrites or answers the event.
- Mods API acts on the session: submit a prompt, put a draft in the prompt box, abort a turn, compact, read live usage.

This doc: hooks vs mods, what the spike against Claude Code 2.1.287 proved, the bridge, the roadmap.

Re-read before changing anything here:
- https://code.claude.com/docs/en/plugins/mods/overview, `…/mods/events`, `…/mods/api`, `…/mods/reference`
- Type declarations: https://github.com/anthropics/claude-code/blob/main/mods/types/claude-code.d.ts

---

## 1. Before: settings hooks and `luna-hook`

```
claude ─ settings "command" hook ─► luna-hook (Python, one process per event)
                                     └─ one JSON line ─► luna.sock ─► HookServer
                                     ◄─ decision line (PermissionRequest only)
```

Luna was a **listener with one reply channel**: every event fire-and-forget, 0.3 s timeout. Only thing back into a session: the answer to a held `PermissionRequest` — allow, always, deny, or an `AskUserQuestion` answer via `updatedInput`.

Gaps:
- **Chat from the notch** → Anthropic API (`ClaudeService`), not the session the user watches.
- **Dropped files** → Luna's inbox; never reach a session.
- **Tokens, context, rate limits** → scan of `~/.claude/projects/**/*.jsonl` every 120 s; rate limit = text "rate limit" matched in a `Notification`.
- **Liveness**: session killed without `SessionEnd` lingers until the 30-minute stale sweep.
- **Cost per event**: a Python interpreter per event.

## 2. Hooks vs mods, capability by capability

| Capability | Settings hooks + `luna-hook` (retired) | With the `luna` mod |
|---|---|---|
| Transport | One Python process per event, 0.3 s fire-and-forget | In-process `$.http.fetch` over `luna.sock` (`socketPath`), not awaited |
| Send a prompt from the notch | ✗ | `$.prompt.submit({ text, asUser: true })`, queued until the session is idle |
| Draft into the prompt box | ✗ | `$.prompt.fill` |
| Stop / compact from the notch | ✗ | `$.turn.abort`, `$.session.compact` |
| Approve / deny | Held `PermissionRequest` fd | `classic.PermissionRequest` handler returns `{ decision }`, same shape `luna-hook` printed |
| AskUserQuestion | First question only, via the held fd | Same reply path; full `tool_input` available |
| Dropped file → session | ✗ | *Send to Claude Code*: file rides with the next message |
| Tokens, context %, rate limits, cost | 120 s JSONL scan, text matching | `session.measure` pushes `context`, `rateLimits`, `cost` after each turn |
| Final answer, duration, usage | Parsed from the transcript | `turn.complete` carries `answer`, `durationMs`, `usage` |
| Liveness | 30-minute sweep | Command long-poll = heartbeat |
| Claude can reach the notch | ✗ | `$.tool.register` → `mcp__luna__notify` |
| User commands inside Claude Code | ✗ | `$.command.register` → `/luna …`; `immediate: true` runs mid-turn |
| Older Claude Code (< 2.1.287) | ✓ | ✗ — Luna requires 2.1.287 (§4) |

A mod **cannot** restyle or answer Claude Code's own permission dialog. It answers the `PermissionRequest` hook before the dialog would appear, as `luna-hook` did.

## 3. Spike results (Claude Code 2.1.287, 2026-10-02)

Throwaway mod, loaded with `--plugin-dir`, against a Python HTTP-over-Unix-socket listener. All observed, not assumed:

1. **`$.http.fetch(url, { socketPath })` = plain HTTP/1.1 over a Unix socket.** Sends `Host: luna` for `http://luna/...`, `Content-Length`, `Connection: keep-alive`. Server answering `Connection: close` and closing: fine. User agent `Bun/1.4.3`. Round trip 1–5 ms.
2. **`classic.*` fires for settings-hook events with no settings hook configured**, same stdin JSON as a command hook, `hook_event_name` included. Two exceptions:
   - `classic.PreToolUse` carries the tool-call envelope (`tool`, `tool_use_id`, arguments as top-level fields), **no `session_id`, no `hook_event_name`**. Mod rebuilds the `PreToolUse` shape itself.
   - `classic.SessionStart` fires before hooks modules load; mod never sees it. Mod announces the session from its own `session.start`.
3. **`MessageDisplay` fires per streamed chunk**, plus `PostToolBatch`. Noise for Luna → mod forwards only events `HookServer` handles.
4. **`{ decision: { behavior: 'allow' } }` and `{ decision: { behavior: 'deny', message } }` from `classic.PermissionRequest` both work.** Claude Code shows "Allowed by PermissionRequest hook" / "Denied by PermissionRequest hook"; Claude reads the deny message. #19298 concern does not apply.
5. **A mod answering without `next()` skips every settings hook beneath it** (debug log: "nothing beneath it ran for this dispatch"). Mod has a decision → `luna-hook`'s `PermissionRequest` never runs, no duplicate prompt. Mod returns `next(e)` → `luna-hook` and the terminal dialog proceed as before.
6. **`$.prompt.submit({ text, asUser: true })` from a background timer starts a turn** when idle; transcript marks it "Prompt from the luna plugin". **`$.prompt.fill` puts a draft in the prompt box.**
7. **28 s long-poll through `$.http.fetch` completes normally.** No fetch timeout in the way.
8. **`session.measure`** delivers `{ context: { tokens, window, percent }, rateLimits: [{ kind, percentUsed, resetsAt }], cost: { usd }, changed }` after each turn. **`turn.complete`** delivers `durationMs`, `usage` (with `model`), `answer`.
9. **Ctrl-C twice → `SessionEnd` with `reason: prompt_input_exit`.**

### What the declarations settle (Claude Code 2.1.289, 2026-10-04)
Source: the types Claude Code writes beside a loaded mod (`.claude-plugin/types/claude-code/index.d.ts`), plus a throwaway mod whose `session.start` ran in a config folder with no sign-in.

1. **Approval answer is typed.** `classic.PermissionRequest` returns `decision`: `{ behavior: 'allow', updatedInput?, updatedPermissions? }` or `{ behavior: 'deny', message?, interrupt? }` — the shapes `ModBridge` sends. `tool.check` returns only `{ decision, reason }`: cannot carry *Always* or an answer → hold stays on `classic.PermissionRequest`. `interrupt: true` ends the turn with the denial.
2. **Per-session permission mode changes only with an approval.** `updatedPermissions` takes `{ type: 'setMode', mode, destination: 'session' }`. `$.config.set({ key: 'permissionMode' })` writes `permissions.defaultMode` to `settings.json` (every session's default) and refuses `bypassPermissions`.
3. **`/model` via `$.command.run` changes the model "for this session only".** `$.config.set({ key: 'model' })` saves a default instead.
4. **`$.http.fetch` takes no timeout, no signal** (`HttpInit` = `method`, `headers`, `body`, `auth`, `socketPath`). Every wait on Luna needs its own clock: `within()` in the mod.
5. **Subagent runs raise no `turn.start`** → the turn id the mod keeps for *Stop* is always the main loop's.
6. **`$.session.repo()` gives root and remote, not branch.**
7. **`claude plugin test` and `validate` need no sign-in**; `session.start` runs before the sign-in check. Mod tests run in CI.

### Found on the way: the App Store socket path was too long
- macOS caps `sun_path` at 104 bytes.
- Old App Store socket: `~/Library/Containers/dev.higoralves.LunaAppStore/Data/Library/Application Support/Luna/luna.sock` — 112 bytes for `/Users/higoralves`. Python's `connect` refused it → `luna-hook` failed open silently; `HookServer` bound a truncated path.
- Now: container root, `~/Library/Containers/dev.higoralves.LunaAppStore/Data/luna.sock` (under 104 bytes for any account name). `HookServer` refuses a path that does not fit. App Store users connect through the mod, which knows the new path.

## 4. The bridge

**`luna-hook` retired** (decided 2026-10-02): the mod is Luna's only way into Claude Code → Claude Code 2.1.287 required. An old relay that still connects gets an immediate answer with no decision (terminal takes over); Settings → Mod offers to remove it from `settings.json`.

### Wire protocol: HTTP/1.1 on the existing `luna.sock`
`HookServer.handleClient` sniffs the first byte: `{` = retired `luna-hook` JSON line, answered `{}` at once; anything else = HTTP request (`HTTPMessage`, routed by `ModBridge`).

| Endpoint | Request | Reply |
|---|---|---|
| `POST /v1/event` | Hook event in the settings hooks' stdin shape, cut to the fields Luna reads (below), or one of the mod's own | `200 {}` at once |
| `POST /v1/permission` | `PermissionRequest` JSON, whole, plus the mod's `luna_request` id. Held until the user clicks, up to 115 s | `{ "decision": {...} }`, or `{}` = no decision, terminal takes over |
| `POST /v1/permission/cancel` | `{ "luna_request": id }`: the terminal answered that request first | `{}` at once; the card goes, its held connection gets no decision |
| `GET /v1/sessions/{id}/commands` | Long-poll, answered within 1 s (Claude Code holds the next queued prompt behind an in-flight poll, so the hold stays short) | `[{ "id", "kind": "submit" \| "fill" \| "abort" \| "compact", "text"? }]`; `[]` on timeout |
| `GET /v1/tasks/{id}` | `x-luna-token` header | The board ticket a run was started for (`docs/notch/HARNESS.md`); 403 for a token Luna didn't give, 404 for another ticket |
| `POST /v1/tasks/{id}/comment` · `/status` · `/check` | `{body}` · `{state, reason?, phase?}` · `{index, done?}` with `x-luna-token` | A harness's report on its own ticket: `200 {}`. Never an approval, an answer, a start or a move |
| `POST /v1/tools/{name}` | The tool's arguments, with `x-luna-session` and `x-luna-capability` (Labs: Session tools; 404 while off) | `{ "text", "isError" }`; a proposal is held for your click, five minutes at most; 403 for another session's capability, 404 for a tool a session outside Luna doesn't have |

The socket is the user's alone: its file is 0600 before it listens, and a connection from another user's process is closed unanswered (`getpeereid`). 

Mod-only events on `/v1/event`:

| `hook_event_name` | From | Carries | Luna does |
|---|---|---|---|
| `LunaMeasure` | `session.measure` | `context` (`tokens`, `window`, `percent`), `rateLimits[]` (`kind`, `percentUsed`, `resetsAt`), `cost.usd` | Context meter, session cost; account rate-limit windows; `.ratelimit` at 100 % |
| `LunaTurn` | `turn.complete` (main agent) | `durationMs`, `usage.model` | Model chip, last turn's duration |
| `LunaNotify` | `mcp__luna__notify` tool | `message` | "Claude Code says" alert with Claude's message |
| `LunaAction` | `/luna focus \| stop \| show` | `action` | Starts/stops a Pomodoro, or opens the session |
| `LunaHello` | the poll, looking for Luna | `transcript_path`, `permission_mode`, as last seen | Restores the session in the notch with what a restarted Luna forgot, nothing else: no sound, no opening; a question on screen stays |

Ticket tools (0.4.0): in a session Luna started for a board ticket (`LUNA_TASK` and `LUNA_TASK_TOKEN` set) the mod registers `task_read`, `task_comment`, `task_status` and `task_check`, each a request to the routes above through `within()`, failing open with "the ticket was not updated".

Session tools (0.6.0): while both flags are on, Luna answers `SessionStart` and `LunaHello` with `{ "tools": { "capability", "list" } }` (`OutsideTools`), and the mod registers the listed tools it knows by name: the reads of docs/notch/HARNESS.md §2a but `plan_read`, `ticket_propose`, `jira_propose`, `slack_propose`, `github_propose`, `proposal_status`. A session outside Luna holds no ticket and keeps no plan here. The capability is 32 random bytes, in memory on both sides, sent on `/v1/tools` alone; Luna gives one only to Claude Code's own process, as Anthropic signs it (its audit token; another install has none), takes a call only from the process it gave it to, never from a session Luna runs or from Codex, and it ends with that process, its own `SessionEnd`, or the flags. Four cards from outside are open at once in all, each said to be unverified, its folder read from the process. `/clear` starts another session with its own. The start waits a second at most for the answer; a read gives up after 30 s and a proposal after 310 s, and Luna gone is said and the session carries on. Its cards are in its row's thread in Luna's window. Codex in a terminal has none of these yet: its hooks are one process an event, and the shim that would carry them isn't built.

#### What a hook event carries
A `PostToolUse` holds the tool's whole input and response (file contents, command output, megabytes at times); Luna reads none of it. So the mod sends, per event on `/v1/event`, only the fields `HookServer.processEvent` reads; the rest never leaves Claude Code.

Every event: `hook_event_name`, `session_id`, `cwd`, `transcript_path`, `permission_mode` (when Claude Code sent them), the terminal (`term_program`, `bundle_id`), and from 0.3.0 the mod's version (`mod_version`, from its manifest), kept on the session. Plus:

| Event | Also carries | Luna shows |
|---|---|---|
| `UserPromptSubmit` | `prompt`, first 2,000 characters | 60 characters, as a step and in the long-turn scene |
| `PreToolUse` | `tool_name`; of `tool_input`: `command`, `query` (first 2,000 characters), `path`, `file_path` (last 2,000) | The step: "Run · npm test", "Read · App.swift" |
| `PreToolUse` of `AskUserQuestion` | `tool_name`; of `tool_input.questions[]`: `question`, `header`, `multiSelect`, `options[].label` | The question, until the held request makes it answerable |
| `Notification` | `message`, whole | A rate limit; a message ending in `?`, as a step |
| `Stop` | `last_assistant_message` (or `message`), first 2,000 characters | First line, 80 characters |
| `PreCompact` | `trigger` | "Compacting context (manual)" |
| `SessionStart`, `PostToolUse`, `PostToolUseFailure`, `StopFailure`, `SessionEnd`, `SubagentStart`, `SubagentStop` | nothing more | The session's state |

- The list = `READS` and `toolInput` in `tools/plugins/luna/hooks/register.js`. **A field Luna starts reading must be added there, with a mod version bump, or it never arrives** — the notch shows a blank.
- Strings only: Luna reads each as one. A cut never lands inside a surrogate pair — half of one is JSON `JSONSerialization` refuses, losing the whole event.
- `/v1/permission` is not cut: approval shows the request's content, *Always* returns its `permission_suggestions`, a question's answer returns as its whole `tool_input`.
- Session that polled then went quiet 60 s → removed (poll = heartbeat). Session whose poll never got through → 30-minute sweep.
- Held requests queue by arrival, across sessions: head on screen, rest wait (not bounced to their terminals). Released only by `Stop`, `StopFailure`, `UserPromptSubmit` or `SessionEnd` from the same session — a held hook blocks the session's main loop, so its other tool events are subagents'.

### The mod
Lives in `tools/plugins/luna/`. Three ways in:
- **Settings → Claude Code → Mod → Install Mod.** Luna.app carries the plugin as a marketplace (`scripts/notch/bundle-claude-plugin.sh`); the pane copies it to `~/Library/Application Support/Luna/ClaudePlugin`, runs `claude plugin marketplace add` + `claude plugin install luna@luna` (`ClaudePluginInstaller`). Update and uninstall: same way.
- **App Store build**: cannot start another program → pane shows those two commands to paste, pointing at the app bundle.
- **From GitHub**: `claude plugin marketplace add HigorAlves/luna`, then `claude plugin install luna@luna`. The repo's marketplace and the app's bundled one are both named `luna`: remove the other first (`claude plugin marketplace remove luna`).

What it does:
- Forwards only events `HookServer` handles, and only the fields Luna reads (above). Rebuilds `PreToolUse`; announces `SessionStart` itself.
- `classic.PermissionRequest` awaits `/v1/permission`. Decision → returned as is. `{}`, error or missing socket → `next(e)`. **Never** allows anything Luna did not send from a click.
- The terminal shows the same request at the same time (verified 2.1.308, 2026-10-30), and its answer does not end the hook: a Yes is heard as the same thread's `PostToolUse` for the same tool and input; a No interrupts and aborts `next.signal`; a refusal with feedback is `PostToolUseFailure` or `PermissionDenied`. Each sends `/v1/permission/cancel` and returns `next(e)`.
- `Stop` carries `background_tasks` as a count when background work (agents, shells) still runs: a pause, which Luna does not show as finished.
- Pushes `LunaMeasure`, `LunaTurn`; registers `mcp__luna__notify` and `/luna` (immediate → runs mid-turn). Both wait for Luna's answer, at most 3 s: a wedged Luna must not hold Claude's turn.
- Finds the direct or App Store socket, and a Luna started after the session.
  - A quitting Luna leaves its socket file → a file is not a Luna. After a failed poll, the next retry sends `LunaHello` to each existing socket and polls the first that answers: finds either build, and gives a restarted Luna its open sessions back without a new-session sound.
  - Until then, events keep going to the socket that failed, in case Luna is there after all.
  - Long-poll runs on `$.clock.after` → a reload cancels it. Backs off to 10 s while Luna is not running or refuses the poll.
- Talks only to the local socket. No network, no telemetry.

### In the notch
- **Session view:** model, permission mode, context meter (*Compact* past 70 %), session cost; composer that submits as the user once Claude is idle; stop button mid-turn.
- **Claude tab:** link glyph on connected sessions, each one's context %, the plan's rate-limit windows.
- **Dropped file:** *Send to Claude Code* opens the session with the file attached to the composer; Claude reads it from Luna's inbox.

## 5. Still ahead
Decided 2026-10-04, in this order. A step that changes the island waits for its study.

1. **Older-mod notice + command acks.** Mod reports its version since 0.3.0; nothing shows it yet. Luna cannot yet tell whether a queued prompt was taken.
2. **Richer picture, from fields not sent yet:** notification type (instead of text matching), why a turn or session ended, task list, subagents, a question's option descriptions, the branch. Per-turn usage too, so the 120 s transcript scan can stop for bridged sessions (it still feeds the 30-day chart).
3. **Terminal record** of what the notch did (`$.ui.log`), with `/luna status` and `/luna doctor`.
4. **Facts for Claude with the user's prompt** (`prompt.submit`'s `context`): checks on the branch's PR, another session in the same repo, a focus session only when switched on. Facts, never instructions; a terminal line each time.
5. **A `luna` shell command** (`notify`, `focus`, `show`, `status`, `sessions`). Never approves, answers, sends or stops — and no socket route may.
6. **In the notch**, after the study: full questions, progress, subagents, why it stopped, per-session model, redirect, draft to the terminal, run a command, *Always* named by what it would do.
7. **Buddy in the terminal:** its name in the spinner, a hint, a pane on `/luna`.

Not possible today:
- Switching a session's mode outside an approval, or into bypass (§3).
- Racing the terminal (Luna's approval and the terminal's shown at once, first answer wins): needs a way to withdraw a `$.ui.ask`; the API has none.
