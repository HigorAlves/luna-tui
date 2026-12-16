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

## 2d. Slack

- **The buddy** (`SlackSay`, held like GitHub's, and said from the machine's notices instead once the machine works out the inbox, `ChatSay.saysOwn`): a thread back from Done, an ask going past its reply time, a P0 or P1 entering Needs a reply or Decide; one line, the most pressing; in quiet hours P0 only.
The Luna machine holds Slack: it reads it (workspaces, mentions, DMs, threads, watches), sorts it by its rules, owns the rules and answers from the user's click; Luna is its client and makes no Slack call of its own, holds no Slack token and runs no loop or socket. What the machine says is drawn by `SlackInbox` (in memory, from `MachineSlackDomain`) for the board's Inbox Slack tab (`InboxSlack`, `InboxSlackView`, docs/notch/AGENTS.md §3b: the list, the thread read when picked, the reply box, Make a ticket, Snooze, Done; the tab's count joins the Inbox's, and Home's Up next counts what asks you), the buddy's lines (`SlackSay`), `@` mentions of a thread and the session tools (`slack_list`, `slack_read`, `slack_propose`). The wire is docs/notch/MACHINE.md's. With no machine set up the Slack tab says "Connect a Harness" and nothing else of Slack is drawn.
- **Set up on the machine** (Settings → Chat → Slack): the workspaces (each a credential kept by the machine: added, tested, replaced or removed there; Luna holds a pasted token for one request only), what it reads (mentions and DMs, or watched and claimed channels only), its rules (VIPs, always-P0 words, muted channels, reply clocks, quiet hours, Mark read, Read every, the daily digest) and its watches (user groups, words and channels, each workspace's own, with a floor). Each is the machine's setting, written from an edit there.
- **Items** (`SlackMachine.item`): the machine's id (`<team>:<channel>:<root ts>`), its split (Needs a reply, Decide, Waiting on others, For your information, Snoozed, Done), its reply clock (`dueAt`), its triage (priority, category, summary, why, a draft), its facts (the workspace, whether the channel is shared outside, who is in a group message, whether the author is a VIP, the thread's kind and what it is about, the ticket made from it) and why an action is off, in its words. No rule of Luna's moves an item; a split this build has no name for is shown as for your information. Needs a reply and Decide put what is overdue first, then priority, then the oldest; the rest newest first. "Settled by the rules" holds an app's post or a reaction: no reply needed.
- **The machine sorts:** there is no Sort the rest on this Mac; the machine sorts what its rules don't decide.
- **What only your click sends** (each asked of the machine): Reply (as you; the thread's root, a top-level DM in the DM; Nudge first mentions the author; a machine draft sent exactly as shown is the draft's own), Done (the machine moves your read cursor when its Mark read is on), Undo, Snooze, a priority by hand, what a thread is and what it is about, a ticket in the machine's backlog (the title first, the thread quoted and linked by the machine), a watch. A reply that may have been sent (no answer, a 5xx, `idempotency_pending`) is never sent again by itself: a press can, once the thread was read from Slack since (`UnsettledReply`). The machine down is said and nothing is queued. Open in Slack opens the permalink.
- **Nothing is kept:** items, threads and drafts are in memory only, never on this Mac's disk nor in `nb.log`; a link made from Teams' same-ask band is held in memory too (`SlackInbox.linked`). What an earlier Luna kept of its own Slack (its settings and read state in defaults, its two tokens in the Keychain) is left where it is and read by no one.
- **Both builds:** the direct build draws Slack from the machine's stream; the App Store build keeps the machine's address and token and shows Slack's panes only as the machine's credentials.

## 2e. Microsoft Teams

Drawn by the inbox study's `TeamsSettings`, `TeamsList`, `TeamsInbox` and `ChatCompare`; there is no luna-tui code, so it follows the shape of Slack's inbox (§2d). Set up in Settings → Chat → Microsoft Teams; `TeamsInbox` is what the board's Inbox reads for its own Teams tab, beside Slack's. Every endpoint, permission and field below was checked on learn.microsoft.com on 2026-11-02.
- **Sign-in** (`TeamsAuth`, plain URLSession, no MSAL, a public client: no secret, no redirect URI): `POST https://login.microsoftonline.com/{tenant|organizations}/oauth2/v2.0/devicecode` (`client_id`, `scope` + `openid profile`) → the code Settings shows, and Microsoft's page opened only from your click; `POST …/token` with `grant_type=urn:ietf:params:oauth:grant-type:device_code` every `interval` s (`authorization_pending` waits, `slow_down` adds 5 s, `authorization_declined` and `expired_token` stop; AADSTS65001/90094/90095 = an admin must approve). The tenant is the id token's `tid`, else `GET /organization`. Renewal: `grant_type=refresh_token` with the sign-in's own scopes, a minute before the token ends or on a 401 (once, then "sign in again"); `invalid_grant` forgets the tokens. Microsoft out of reach while renewing (offline, its 5xx, a timeout) is only a failed read: the tokens stay and the loop tries again. A refused sign-in (a second 401 after renewing, a refresh token or client Microsoft won't take) stops the loop until a new sign-in or Read now; no settings change restarts it. Both tokens live only in the Keychain (`teams-access-token`, `teams-refresh-token`). The Client ID is yours (Settings, with "How to register Luna in Azure": a public client, Allow public client flows, the delegated permissions) until `TeamsSettings.lunaClientId` is Luna's own. Sign out, after a confirmation, removes both. Docs: v2-oauth2-device-code, v2-oauth2-auth-code-flow (refresh), scenario-desktop-app-registration, id-token-claims-reference, reference-error-codes.
- **What Luna may do** (delegated): Chat.Read (`/me/chats`, `/chats/{id}/messages`, `/chats/{id}/members`); ChannelMessage.Read.All (channel posts and replies; **admin consent**: never in the first sign-in, asked by "Ask again" once your admin said yes; a 403 while it isn't granted shows "Waiting on admin" while chats keep working; once granted, a 403 closes only that channel (a private one, a team you left), which is skipped, and a channel you don't follow refused or gone three reads in a row leaves the sweep until relaunch; "Copy the request" copies a note naming Luna and this one permission); Presence.Read (`/me/presence`); ChatMessage.Send + ChannelMessage.Send (a reply); Chat.ReadWrite (`markChatReadForUser`, asked only when you turn Mark as read on); and, for picking channels, Team.ReadBasic.All (`/me/joinedTeams`) and Channel.ReadBasic.All (`/teams/{id}/channels`); User.ReadBasic.All (`/users/{id}?$select=mail,userPrincipalName`: a channel post names its author by id only, so a VIP picked by email is found there; no admin needed; asked by sign-ins from this build, and until then the emails of people seen in your chats' members serve; once per person per launch, in memory, and only while a VIP has an email); User.Read and offline_access. Graph has no API for the channels you follow in Teams, so Channels starts empty and Add… picks from your teams. TeamworkTag.Read needs an admin and tag mentions are beta-only in v1.0, so a tag mention (a mention naming no user, app or conversation) counts as yours only in a channel you follow.
- **Graph** (`TeamsClient`, `https://graph.microsoft.com/v1.0`, bearer, ephemeral session): `GET /me?$select=id,displayName,mail,userPrincipalName`; `GET /organization?$select=id,displayName`; `GET /me/presence`; `GET /me/chats?$expand=lastMessagePreview&$top=50&$orderby=lastMessagePreview/createdDateTime desc` (one request for every chat's newest message, ≤ 4 pages); `GET /chats/{id}/messages?$top=50&$orderby=lastModifiedDateTime desc&$filter=lastModifiedDateTime gt <cursor>` (only for a chat that moved); `GET /chats/{id}/members` (names, how many people, emails; an hour); `GET /me/joinedTeams`, `GET /teams/{id}/channels` (an hour); `GET /teams/{t}/channels/{c}/messages?$top=20&$expand=replies` (most recently active chain first); `GET …/messages/{id}` and `…/replies?$top=50` (the pane, and filling an item a relaunch knows only by id); `GET /chats/{id}` (the same, for a chat no longer in the list); `GET /users/{id}` (above); `POST /chats/{id}/messages` and `POST /teams/{t}/channels/{c}/messages/{id}/replies` (`{"body":{"contentType":"html","content":…}}`, your words escaped; 201); `POST /chats/{id}/markChatReadForUser` (`{"user":{"id","tenantId"}}`; 204). Paging follows `@odata.nextLink` as written. A 429 (or 503) waits Teams' `Retry-After` in seconds (exponential without one), twice at most and two minutes at most inline; longer, the loop rests that long; and after any 429 reads come every 5 min until one passes without ("Waits as long as Teams asks, then 5 min until it's quiet again"). Bodies: HTML read as plain text (`<at>` as @name, line breaks kept, links as labels, entities read); `importance` `urgent` → ! URGENT, `high` → IMPORTANT. Docs: chat-list, chat-list-messages, chat-list-members, channel-list-messages, chatmessage-list-replies, chat-post-messages, chatmessage-post-replies, chat-markchatreadforuser, presence-get, user-list-joinedteams, channel-list, organization-list, resources/chatmessage, chatmessagementionedidentityset, throttling, permissions-reference.
- **The loop** (`TeamsInbox`): no loop until you're signed in and Teams is On; a read on start, then Read every (1 min) after the previous; the minute's tick between with no Graph call. Teams pushes only to a public server, so nothing is live: Read now asks at once (and tries channels waiting on the admin again). Nothing is read while the Mac sleeps (`NSWorkspace.willSleepNotification` stops the loop); `didWakeNotification` brings one catch-up read. Both heard, never polled.
- **One read:** your presence (with quiet on presence); every chat's preview; each chat that moved since its cursor (24 h on the first): 1:1 and group chats with Chats on, meeting chats with Meeting chats on (only meetings you were in: their chats are yours), anything mentioning you with @mentions on; your own message marks the chat answered ("you asked 1 h ago" when it ended in "?"), a reaction on yours is a settled reaction row; the channels you follow, every post and reply after the cursor; the channels you don't follow, round-robin (the longest unswept first) for mentions of you, enough each read that every one is looked through about once in 15 min, ten a read at most (Graph allows 20 channel reads a second per app in a tenant and one per channel; Luna's are one after another), which Settings' Watch note says in minutes; then up to five items a relaunch knows only by their record and neither step read again (an older post, a channel no longer followed, a quiet chat), filled straight from Teams with their own message's words (or the newest by someone else when that one is gone) without counting as new; a 404 forgets one, as do three failed tries, or one try on an item a week old. A reaction on your message is seen only when Luna reads that chat again, which is when its newest message moves: "Reactions to your messages show when that chat next has a message" (re-reading your own newest messages every few reads would cost requests every few minutes for a settled row). @channel and @team only in channels you follow, with the switch on. Cursors move only once the read is written; what you did meanwhile outlives it.
- **Items** (`TeamsItems`): a chat is one row (`chat:<id>`: several mentions in it fold in); a channel post and its replies are one row (`post:<team>:<channel>:<root>`); a new message after Done brings it back. Kinds for the tab's chips: chat, group chat, meeting chat, post (All · Chats · Channels · Meetings). Splits and order as Slack's: Needs a reply, Decide, Waiting on others, FYI, Settled by your rules (bots and connectors with that Muted token, muted channels, reactions), Snoozed, Done. Meta in the study's words: "Release sync · group chat · 5 people", "Sprint review · meeting chat", "Platform › incidents · post · 4 replies", "Platform › releases · @Mobile team", "connector post · settled by rule".
- **Priority:** Teams' own flags first (switchable): Urgent P0, Important at least P1 ("Rafa marked it Urgent in Teams"); then the rules Teams shares (§2f): always-P0 words, VIPs never below P1; a chat from a person, a mention of you (or a tag) or a flagged message expects a reply, P2 or its floor; then Sort the rest (Apple's on-device model, Slack's sorter, off by default). Reply clocks are the shared ones. **Quiet:** quiet hours say P0 only; while Teams says Busy or Do not disturb (or in a call, a meeting, presenting, focusing), P1 and up. The buddy's lines go through `TeamsSay`, held like Slack's; the log says a line's item id, kind and priority, never its words.
- **What only your click sends:** Reply (as you: in the chat, or under the post, never a new post), then done; Done (with Mark as read on and Chat.ReadWrite granted, `markChatReadForUser`), Undo, Snooze (the Inbox's times), a priority by hand, Open in Teams (the message's `webUrl`, a chat's own when Graph gives none), Make a ticket ("From Teams: @author in <place> · <link>", the post or chat quoted; refused while its ticket exists).
- **The tab** (Inbox → Teams, `docs/notch/AGENTS.md` §3b): the list, the thread (a post with its replies under it, a chat plain), the reply box, Make a ticket (source `.teams`, `externalRef` `teams:<item>`: created on the machine with the source `{ kind: "notch", ref: "teams:<item>", id }` and read back from it, so every Mac finds the ticket and Make a ticket is not offered twice), Snooze, Done, the All · Chats · Channels · Meetings segment, the sidebar's "Teams read 40 s ago · Acme", and Home's Up next counting what asks you. **Same ask, two tools:** an open Slack item from a person within 6 h that names the same link or ticket key, or shares two words no other open item uses, is shown as the same ask (none on a tie: no guess); one ticket can carry both links, each added only from your click.
- **Not done:** a meeting chat's "recorded · notes ready" link: Luna doesn't record meetings yet. Slack's tab doesn't show the same-ask band back (it's offered from Teams' side, over the machine's Slack items).
- **On disk** (per Mac, `TeamsInboxState`): ids, kinds, times, counts, match keys (a tag by kind only), flags, your state, the triage's labels, each chat's and channel's cursor. Never a word of a message, nor a chat's, channel's or person's name; a relaunch reads them again. The channels you follow and mute (`TeamsSettings`) are kept by team and channel id only, their names read again from `/me/joinedTeams` and `/teams/{id}/channels` and held in memory. Luna's log (`TeamsLog`) gets call names without ids, status codes and Microsoft's AADSTS codes; emails, anything quoted and links are cut from Microsoft's words before they reach it.
- **Failures:** a read that fails (not a slow-down) is tried again after Read every, then twice that, never more than 5 min apart, until one passes. Settings shows the failure in red in Microsoft's words, whether or not the account is still known, with its one action: Sign in again when the tokens are gone or refused, else Read now; signed in, beside the signed-in line.
- **Both builds:** network only, so the App Store build reads Teams too.

## 2f. Teams' rules

VIPs, the always-P0 words and the reply clocks are one value (`ChatRules`, `ChatRulesStore`, `Preference.chatRules`, per Mac), read and edited in Teams' pane and shown in Focus: a VIP is matched by Teams' id or by email. Slack's rules are the machine's (§2d) and are not this value. Teams keeps its own switches (flags, Watch, Muted, quiet on presence). An earlier Luna's "Teams only" copy and its Slack ids are still in defaults and read by no one.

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
