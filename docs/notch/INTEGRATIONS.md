# Luna — integrations

Golden rule: **check the official docs when implementing.** Formats below = the plan, not a guarantee. Re-read:
- Claude Code mods: https://code.claude.com/docs/en/plugins/mods/overview (hooks: https://code.claude.com/docs/en/hooks)
- Claude API (Messages, web search tool, models): https://docs.claude.com/en/api/overview

---

## 1. Claude Code sessions

### Architecture
```
claude (terminal, VS Code, Claude app) — Claude Code 2.1.287+
  └─ luna mod (tools/plugins/luna, runs inside Claude Code)
       ├─ HTTP over a Unix socket ─► Luna.app   events, held permission requests
       └─ long-poll ◄─ Luna.app                 prompts, stop, compact from the notch
```
- Install: Settings → Claude Code → Mod, which drives the `claude` CLI against the copy built into Luna.app. Protocol + spike results (incl. `deny` works): `docs/notch/MODS.md`.
- Socket: `~/Library/Application Support/Luna/luna.sock`; App Store: `~/Library/Containers/dev.higoralves.LunaAppStore/Data/luna.sock` (container root — a Unix socket path holds 104 bytes).
- Mod adds terminal context (`TERM_PROGRAM`, `__CFBundleIdentifier`, `cwd`) to each event.
- **App doesn't answer → mod calls `next(e)`**; Claude Code carries on. Never a block. Held permission request gives up at 118 s even if Luna is wedged.
- Retired: `luna-hook`, a relay script Luna used to wire into `~/.claude/settings.json`. Luna answers any connection it still makes at once, no decision; the Mod pane offers to remove it: it shows the lines of settings.json that change, and only after the user says yes backs the file up and cuts Luna's entries out, the rest of the file kept as written.

### Events to wire up, and the resulting buddy state
| Event (settings-hook name, forwarded by the mod) | Effect in the app |
|---|---|
| `SessionStart` | creates the task (name = directory), state `idle` |
| `UserPromptSubmit` | state `thinking`, ticker row = start of the prompt |
| `PreToolUse` | state `working`, row = tool + target ("Edit Invoice.swift", "Bash npm test") |
| `PostToolUse` / `PostToolUseFailure` | updates the row; failure stays `working` |
| `PermissionRequest` | `approval` alert (below) |
| `Notification` | by type: waiting for input → `question` if a question was asked, else nothing; usage limit → `ratelimit` |
| `Stop` | state `finished` → `finished` view for 5.2 s; summary = last useful sentence of the answer when available |
| `StopFailure` (if present in the docs) | `error` alert |
| `SubagentStart` / `SubagentStop` | "+ subagent" in the ticker |
| `SessionEnd` | removes the task |

Exact event list and fields: check the docs.

### Approving from the notch
- On `PermissionRequest` the mod **waits** for the app's decision — app gives up at 115 s, mod at 118 s — and returns it from `classic.PermissionRequest` (`decision.behavior` = `allow` or `deny`).
- Requests from several sessions queue: oldest on screen, rest wait with a badge on their pill.
- No answer by the deadline, or app closed → no decision; terminal shows its usual prompt.
- `deny` honoured on `PermissionRequest` (checked on Claude Code 2.1.287; old report: anthropics/claude-code #19298).
- "Always" returns Claude Code's own `permission_suggestions` as `updatedPermissions` → Claude Code persists the rule.
- Y / N shortcuts while the `approval` view is open.

### Answering questions
- `AskUserQuestion` arrives as a held `PermissionRequest`. Each question asked in turn; answers return together as `updatedInput.answers`. "Answer in terminal" releases it with no decision. Never synthetic keystrokes.

### Jumping to the terminal
| Captured context | Action |
|---|---|
| `TERM_PROGRAM=Apple_Terminal` + tty | Terminal AppleScript: select the tab whose `tty` matches, activate |
| `TERM_PROGRAM=iTerm.app` + `ITERM_SESSION_ID` | iTerm AppleScript: select the session, activate |
| `TERM_PROGRAM=vscode` | open the `cwd` folder in VS Code or Cursor (per `__CFBundleIdentifier`) |
| Ghostty, Warp, other | activate the app |
| nothing (Claude app) | activate the Claude app |

Asks for Automation permission the first time (expected).

### Removing the retired hooks: mandatory procedure
1. List the events `luna-hook` is still wired into; show them to the user.
2. Only after the user confirms: copy `~/.claude/settings.json` to `settings.json.bak-YYYYMMDD-HHMMSS`.
3. Remove only Luna's entries; every other hook and setting stays.
4. Delete the script only once settings.json no longer runs it.

---

## 2. n8n workflows (removed)

n8n and Cal.com removed October 2026 (unused). First launch after the update: Luna deletes their Keychain items (`n8n-api-key`, `n8n-url`, `calcom-api-key`) and settings, once (`Integration.removeRetired`). Resend, Stripe and Notion removed the same month: same cleanup, under a new once-marker so installs that ran the first one run it again (`resend-api-key`, `resend-from`, `stripe-api-key`, `notion-api-key`, and their Up next follows). Island email always goes through Mail now. Section number kept so SPEC.md's references still land.

---

## 2b. GitHub

GitHub is the Luna machine's alone (docs/notch/MACHINE.md): Luna keeps no GitHub account, token, poll or write of its own. The machine
reads GitHub with its accounts, set up in Settings → Integrations → GitHub (whether it reads, the accounts, the account of each owner and
repository; "On this Mac": the buddy's alerts), and Luna draws what it says. With no machine, Git and Pulls say "Connect a Harness".

- **Changes between two reads** (`GitHubActivity.events`; the machine sends `github.activity` too): new review request, checks turn red, red → green, approved and green ("ready to merge"), changes requested. The first read after launch raises none; the digest sums it up. `GitHubActivity` is the one hub: the buddy's lines, Home, the Inbox cards, scenes, mentions and a session's git context read it, fed only by `MachineGitHubDomain`.
- **Digest:** one line of what waits on you, at launch then every 2 h by default (Off / 1 h / 2 h / 4 h; Settings → Integrations → GitHub, On this Mac).
- **How the buddy says it** (`GitHubActivity.say`): opens the Inbox with the buddy's message. Held — pill gets a badge — during a Pomodoro focus session, over a pending approval or question, or while another view is open; said at the next chance.
- **Sessions:** a session's `git` and `gh` are this Mac's own: Luna sets no `GH_TOKEN` for them, as a terminal wouldn't. `SessionGitContext` asks `git` in each Claude Code session's folder for branch and `origin`, matches the user's open PR from the machine's list. The session view shows its checks; on failure, "Ask Claude to fix" submits a prompt to that session through the mod. Where a session's `gh` fails and `gh auth status` says it isn't signed in, a one-line hint says so.

## 2c. Jira


- **What only your click writes** (through the machine, each with its own `Idempotency-Key`): a comment from the Jira window, New issue, Move (a transition), Import, Link and Unlink.
- **Context from the comments** (in the Import sheet, only when the issue has comments and Settings → Harness → Tickets & Planner → Suggestions is on): Summarize N comments sends the comments, the latest that fit the model's context first, to the Assistant's engine (`JiraDigestEngines`: Auto and On this Mac → Apple Intelligence on this Mac; Claude or Codex when that is the preference, or picked in the sheet's chip, which lists all three with the ones not set up dimmed; an Auto that would fall back to Claude stays on Apple and says why), only on that click, never in the test host. The model keeps only what helps the work (decisions, constraints, repro steps, links, who asked what) and answers "NOTHING USEFUL" for chatter: the sheet then says "Nothing in the comments worth adding." Otherwise its summary is shown, editable, with Keep and Discard; kept, it ends the brief as "## Context from Jira comments" (once; a second Keep replaces it). Nothing of the comments is stored but what is kept. The machine's own import never runs a model.
- **Due and gate**: a linked ticket's due clock is its issue's due day, ending 23:59:59 UTC, when it has no due date of its own; its Jira priority sets the waiting gate (Highest and High halve it, Lowest doubles it).
- **Branch and PR**: the composer's Work in a new worktree and Push & open pull request name a linked ticket's work after its issue: the project's Jira branch pattern from the machine's project settings (`jira.branch`; Luna's `{type}/{key}` only when the machine has none; a taken name gets `-{id}`), the title "KEY: …", the body ending "Jira: <url>". Luna creates no branch or PR by itself.
The Luna machine holds Jira (docs/notch/MACHINE.md, "Jira"): it keeps each site's token, reads your issues and each project's intake, moves and comments on issues as its tickets go, and takes new issues in. Luna is its client: it draws what the machine says and sends only what you click. Luna has no Jira client, token, loop or sync of its own, and with no machine set up the Jira mode says "Connect a Harness". Each site is added in Settings → Integrations → Jira (its credentials card, the machine's); each project's Jira (site, project, intake JQL and its interval, comments, branch pattern, the status each state moves its issue to, fields set on a move) is the **Jira** tab of its modal in Settings → Harness → Projects.
- **What it shows** (`JiraStore`, from `MachineJiraDomain`): your open issues and what you finished this week, the intake's matches, each site's account, token end and problems, each project's Jira as in force (`GET /projects/{id}/settings`, `jira.*`). Issue text is held in memory while shown, never stored; a board ticket keeps only its `JiraLink` (key, link, type, status, priority, due).
- **Import** (the inspector's Import…, a row's Import, ↩): a sheet shows the ticket before it is made, and Import (⌘↩) asks the machine to make it in Intake, linked (`POST /jira/import`, then the sheet's edits put on the ticket), then offers Open ticket; Import and triage (⌘⇧↩) also has the machine start it, from that click. The machine imports by each project's intake by itself too. Jira → ticket (`JiraTicketDraft`, the sheet's draft): summary → title (editable); description without its tick boxes (and the "Acceptance criteria" heading over them) → the brief; the tick boxes → acceptance criteria, ticked ones ticked; priority Highest/Blocker/Critical → Urgent, High/Major → High, Medium/Normal → Medium, Low/Minor and Lowest/Trivial → Low (the board has nothing lower), any other → none; due day → the ticket's due, 23:59:59 in the account's time zone; labels as they are (added to the board's); type Bug/Defect/Incident → Bug, Story/Feature/Improvement/Epic → Feature, Spike → Research, Documentation → Docs, Chore → Chore, else Task; the board project the Jira project is set up for. The title, chips (an estimate too), description and ticks can be changed before Import.

## 3. Dropped files

- Native drag and drop onto the panel (`fileURL` types). Files copied into `~/Library/Application Support/Luna/inbox/` (= `uploading` phase).
- `choose` view:
  - **Ask a question about it** → `prompt` view with a chip for the file, answered as §5 says: Apple's models read text and code; Claude, when chosen, takes PDFs as a `document` block, images as an `image` block, text and code (≤ 200 KB) as text. Other types: "I can't read that format, but I can send it by mail."
  - **Send by mail** → `mail` view (§6).
- Inbox cleaned after 7 days.

---

## 4. Attaching the buddy to a window

Direct build only: the sandbox can read neither another app's window nor its text.

1. Pull the buddy out of the island and drag it. The window under the pointer gets a **white outline** (a 3 pt rounded stroke, white 75 %, with a soft white glow), found in the window list (`CGWindowListCopyWindowInfo`, owners and frames only: the first layer-0 window not Luna's under the point) and probed again only once the pointer has moved 8 pt. Over no window it fades out.
2. On release: `approve` sound, Happy emote, the island opens on Chat with a chip naming the app at once. The window's listed frame names it among its app's windows.
3. Then, off the main thread, what goes with the question:
   - the window's title (Accessibility);
   - Safari, Chrome, Arc, Firefox or Edge: the front tab's URL, via AppleScript;
   - **the window's text** (`WindowReader`): the selection when there is one, else the text off the window's element tree (`TextTreeWalker`; at most 4,000 elements, 60,000 characters). The chip then reads "Safari · page text · 1,240 words" (selection, page text, document or code); × removes it.
4. Refused, with one quiet line under the chip: Luna's own windows, an app in Settings → Writing → Never read (password managers by default), no Accessibility ("Luna needs Accessibility to read this window."), a selection asked for in a password field. A password field is never read; a window with no text says nothing.
5. The text is cut to fit the model's context (`ContextBudget`) and never stored. Opening Chat on the app in front reads the same way: opening it is asking.

No screen picture is taken; Luna asks for no Screen Recording permission. Automation denied → no URL. Accessibility denied → no title and no text, with the line above.

---

## 5. Chat

Island chat (`PromptView`) goes through `AssistantService`, which asks `AssistantRouter` which engine answers each message. Three engines, each behind `ChatEngine`:

- **On this Mac** (`AppleChatEngine`, FoundationModels' `SystemLanguageModel`): Apple Intelligence's on-device model. Free, private, no key. Streams a `BuddyReply` (text + mood), so the buddy's emote comes with the answer.
- **Apple Private Cloud** (same engine, `PrivateCloudComputeLanguageModel`, macOS 27 only, behind `#available`): for a question and its window or file that don't fit the on-device context. Daily quota; the developer must be approved on developer.apple.com, and until then a call fails and the turn answers on device.
- **Claude** (`ClaudeChatEngine` over `ClaudeService`): the user's own Anthropic API key, in the Keychain (`anthropic-api-key`), separate from Claude Code. `POST https://api.anthropic.com/v1/messages` with the server web search tool (`web_search_20250305`, five searches at most); check model and tool versions against the API docs when updating. Replies arrive whole; every text block is shown (`ClaudeService.answerText`).

Router (Settings → Assistant → Engine: **Auto** (default) · **On this Mac only** · **Claude**):
- Auto prefers Apple whenever Apple Intelligence is available, key or not. What doesn't fit goes to Private Cloud when it's on (Settings → Assistant), available and under quota — with what the question carries: the window's text when it was read, and what `lunaStatus` answers; quota spent → on device, with a line under the reply. Apple unavailable → Claude if a key exists, else the reason.
- On this Mac only never leaves the Mac. Claude answers only when chosen, when the user taps **Ask Claude**, or in Auto when Apple Intelligence is unavailable; the badge then says Claude. Nothing goes to Claude by itself.
- Nothing can answer → the input becomes one row: the reason and its action (System Settings → Apple Intelligence & Siri, wait for the model, or Settings → Assistant).

Behaviour:
- Buddy answers as itself: instructions name the chosen buddy and the user's first name, ask for the user's language and plain text (no Markdown). Apple's claim no web search.
- One conversation per engine; "New chat" resets all of them. Auto moving to Private Cloud carries the on-device transcript.
- Window or file in view goes along the first time seen: window = app, title, address, and the window's text when it was read (§4), cut to the model's context (`ContextBudget`: counted in tokens on device, estimated for Private Cloud; 200 KB for Claude) with a line saying the rest was left out. Apple engines read text files (cut to half the context, about three characters a token); a PDF or image there replies "I can read text files for now…" with Ask Claude when a key exists. Claude takes PDF, image or text blocks (text ≤ 200 KB), read and encoded once (`ChatAttachmentCache`). The window's text reaches Claude only when Claude was chosen or asked (Ask Claude); Auto falling back to Claude sends the app, title and address alone, and the chip says so ("Claude gets this window's name, not its text, unless you choose Claude.").
- On Apple's models the chat has exactly two tools. **readWindow** reads the window in front (its selection or all of it) only when the message points at it ("this", "here": `Deixis`, a word check, not the model's call), never twice, with §4's refusals. **lunaStatus** tells Luna's own data by topic: sessions, calendar, focus, pull requests, deploys, desks. Luna Actions are not tools (SPEC §10d).
- Every typed message goes to Luna Actions' model first (SPEC §10d), on the engine that would answer it — with Claude, Claude, sent the words and the app and desk names; a question comes back here unchanged.
- Reply streams into the chat once a beat (30 Hz, `AssistantService.streamBeat`), named by its engine's badge (`cpu` On this Mac · `cloud` Apple Private Cloud · `sparkle` Claude). Buddy thinks while waiting, then emotes the reply's mood (happy when none). An Apple refusal says so in place, with Ask Claude when a key exists.
- Opening the Chat tab prewarms the on-device model, never while the island is closed. The test host never calls a model.

---

## 6. Email

`mail` view writes an email for the file just dropped: To, Subject (file name when empty), short message. Nothing leaves until **Send** is clicked. `MailSender` always goes through Mail:

- Direct build: writes the email into Mail via AppleScript and sends it (`MailSender.appleScript`; macOS asks once to control Mail). Waits a second before sending: Mail needs a moment to take in an attachment.
- App Store build: cannot script Mail → opens Mail's composer filled in; user sends.

Sent → buddy winks, `send` sound, island says the recipient for two seconds. Failed → composer says why.

---

## 7. macOS permissions requested (summary)

| Permission | Why | When |
|---|---|---|
| Automation → Mail | sending mail | first send |
| Automation → Terminal / iTerm / browser | jumping to the right tab, reading the URL | first use |
| Accessibility (direct build) | reading the window you ask about (§4); moving, parking and following windows (snapping, desks, Luna Actions); reading and replacing a selection (⌃⌥W) | first snap, first window read, first polish |
| Microphone + Speech Recognition | holding ⌃⌥A (Luna Actions) or ⌃⌥Space (Write with Luna), or the chat's mic | first take |

No Screen Recording: Luna never captures the screen.
