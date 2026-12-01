# RFC 0014 — luna-tui as the headless backend for Luna Notch

- **Author:** Higor Alves
- **Status:** Accepted (2026-12-01)
- **Created:** 2026-12-01
- **Supersedes:** [RFC 0004](./0004-harness-for-luna-notch.md)
- **Discussion:** to come (the PR that adds this file)
- **Related:** [RFC 0005](./0005-software-factory-v1-5.md) (stages, gates, Evidence Pack), [RFC 0009](./0009-sandbox-state-of-the-art.md) (credentials, egress), [RFC 0011](./0011-small-agent-teams.md) (the foreman), [RFC 0013](./0013-designer-agents.md) (the MCP bridge, the token store)

## Summary

luna-tui becomes a headless backend. Luna Notch (the macOS app) becomes its only client, over REST and Server-Sent Events. The Rust TUI (`apps/board`) is deleted last, and only after the user confirms it.

The backend owns tickets, the planner, GitHub with several accounts, Jira, Slack and the inbox. The notch owns sessions, Teams, Vercel and what runs on the device. Sessions (Claude Code, Codex) replace the planning chat and the foreman of the TUI.

RFC 0004 said the opposite: the notch owned the ticket, Jira and Slack, and its step 7 retired the machine's loops. This RFC reverses that. The loops stay here, and the notch's own clients go.

In this RFC, "the backend" is the machine (`apps/machine`). The contract freeze below is what both repositories build against. An implementer does not change it alone.

## Context

- **Two of everything.** The notch runs its own clients for Jira, Slack and GitHub. The machine runs the same integrations (`apps/machine/src/adapters/jira/`, `slack/` and `github/`). Both can write to one issue or thread.
- **The first scope is merged.** luna-tui #257 and luna-notch #109 let the notch read GitHub from the machine. The routes are in `apps/machine/src/adapters/http/routes/github.routes.ts`.
- **RFC 0004's rule is in the code.** A task whose `source.kind` is `notch` has no Jira link and no Slack thread (`fromNotch` in `apps/machine/src/domain/jira-link.ts`, `apps/machine/src/application/threads.ts`).
- **The columns already match.** The eight columns come from the state of a task (`COLUMNS` and `COLUMN_OF` in `packages/contracts/src/index.ts`).
- **The stream already replays tasks.** Each change of a `tasks` row takes the next `seq`. A deleted task leaves a tombstone for 30 days (`1794100000000-AddTaskSeq.ts`, `TOMBSTONE_RETENTION_DAYS` in `apps/machine/src/adapters/persistence/prune.ts`).
- **Some rules live only in Rust.** They are in `apps/board/src`: when a card is stale (`look_at` in `model.rs`), the inbox splits (`inbox.rs`), the notices (`notify.rs`) and the digest (`digest.rs`).
- **One GitHub token.** The machine makes one client from `GITHUB_TOKEN` or `GH_TOKEN` (`apps/machine/src/main.ts`, `apps/machine/src/config.ts`).

## Goals

- The notch is a client of one backend. It has no Jira, Slack, GitHub or board poller of its own.
- Each domain moves to the backend in its own pull requests, behind a flag, with parity first.
- Never two writers: the flag that turns a domain to the backend also turns the notch's own loops for it off.
- A ticket runs in the backend pipeline, or a session works it on this Mac and reports.
- Several GitHub accounts work at the same time. The backend chooses one by repository.
- The notch enters a credential once. The backend stores it, and no response contains it.
- A session may propose. A person accepts. A session never decides a gate.
- With the backend down, the notch says so. Nothing falls back.

## Non-goals

- A merge of the old notch board into the backend. The backend starts empty. The notch exports the old board to JSON and Markdown first.
- A second client, a web client or a multi-user backend.
- Teams, Vercel and on-device models on the backend.
- A queue of user actions while the notch is offline. The notch refuses the action and gives the reason.
- A copy of the TUI's planning chat (`t`) and foreman (`m`). Their routes go with the TUI.
- New features in `apps/board`.

## Who owns what

| Backend (`apps/machine`) | Luna Notch |
|---|---|
| Tickets: text, labels, due date, comments, subtasks, priority, number, execution | Sessions (Claude Code, Codex) and the session's tools |
| The planner: projects, templates, recurrences, views, day plan, timeboxes, rituals, focus log | The window, the island, shortcuts, the `ProposalDesk` |
| GitHub with several accounts, and which account a repository uses | Teams and Vercel |
| Jira: loops, issues, comments, transitions, import, mapping | On-device models, speech, the calendar |
| Slack: inbox, rules, watches, replies, retention | The client half of the inbox: local session requests and Teams are merged there |
| The inbox, the digest and the notices | Display, and the keys that act on them |
| Stages, gates, engines, slots, the floor, logs and artifacts | Start, Stop and Update of the backend, from a click (direct build) |
| Credentials for GitHub, Jira and Slack | The backend's address and its own API token |

Rules:

- The backend talks to GitHub, Jira and Slack for every ticket, whatever its source.
- The backend runs on this Mac at `127.0.0.1`. The address is a setting.
- The App Store build uses a pasted address and token (Keychain). It has no lifecycle controls.
- The columns are the backend's eight, from the state. A drag becomes a legal action or says why not.

## Contract freeze

### Ticket

- A ticket is a row of `tasks`. There is no second ticket table.
- The planner's fields of a ticket are in a 1:1 side table, `task_plan`. They include labels, due date and manual priority.
- A planner edit must not move `tasks.updated_at`. These read it:
  - a running card is stale after 20 minutes without a change (`look_at`, `STALE_SECS` in `apps/board/src/model.rs`);
  - the inbox sorts by it (`apps/board/src/inbox.rs`);
  - the digest counts a ticket as new by it (`is_new` in `apps/board/src/digest.rs`);
  - the history of an ended task is pruned by it (`pruneOldRuns` in `prune.ts`).
- `updated_at` is a TypeORM `updateDate` column (`apps/machine/src/adapters/persistence/schemas.ts`). Only a save through the ORM moves it.
- A trigger on `task_plan` touches the `tasks` row in SQL and re-stamps `seq` only. The `tasks_seq` trigger gives the number in commit order.
- A planner edit also publishes the task on the bus. The replay reads Postgres only when a task message reaches it (`apps/machine/src/adapters/http/replay.ts`).

### Execution and `in_session`

- `tasks.execution` is `pipeline` or `session`. `tasks.session` is a jsonb object that names the session.
- There is one new state, `in_session`. It is in none of `RUNNING`, `RUN_OR_GATE`, `WAITING_ON_USER` and `TERMINAL` (`packages/contracts/src/index.ts`). `pr_watch` is the precedent.
- A session ticket never uses `implementing`. `recover()` (`apps/machine/src/application/pipeline.ts`) accounts for every task in a running state after a restart. One with no live container and no place in the queue is aborted, and it escalates.
- `RUNNING` also counts toward the caps per repository, the stage clock and the running figures. A session holds no container, so it takes no slot.
- `RUN_OR_GATE` and `WAITING_ON_USER` would put the ticket in "needs you" and start the gate clock (`apps/machine/src/domain/sla.ts`).
- The transition table covers each state and event. An event that does not apply to `in_session` is refused.

### Session, hand-off, move, batch and plan fields

| Route | Does |
|---|---|
| `POST /tasks/{id}/session` | A session takes the ticket. One session per ticket, and the server enforces it |
| `PATCH /tasks/{id}/session` | The session reports |
| `DELETE /tasks/{id}/session` | The session lets the ticket go |
| `POST /tasks/{id}/handoff` | Hands a session's ticket to the pipeline |
| `POST /tasks/{id}/move` | `{ to, gate?, confirm? }`: the legal action behind a drag to a column |
| `PATCH /tasks/{id}/plan-fields` | The fields of `task_plan` |
| `POST /tasks/batch` | Creates several tickets, all or nothing. `dependsOnRefs` names tickets of the same batch. Each ticket has its own start result |

- `/tasks/{id}/start` answers 409 `local_session` while a session holds the ticket.
- Comments and subtasks have their own routes under `/tasks/{id}`.
- Every item carries `actions` or `moves`: `{ id, allowed, reason, confirm? }`. The client shows `reason` and never guesses it.

### Numbers and client ids

- `POST /tasks` takes a client `id` (a UUID) and an `Idempotency-Key`. It returns `number`.
- `number` is per project, for example the 14 of LUNA-14. Only the backend gives numbers.
- Today `Idempotency-Key` is optional and the database makes the `id` (`apps/machine/src/adapters/http/routes/tasks.routes.ts`, `schemas.ts`). B3 adds the client `id`.
- The same key with another body stays 409 `idempotency_conflict`.

### Concurrency: `If-Match`, `gate` and 409

- A PATCH sends `If-Match: <seq>` of the item it edits.
- A decision sends `gate`, the id of the open approval. `POST /tasks/{id}/decision` already takes it and answers 409 `stale_gate` (`DecisionInput` in `packages/contracts/src/api.ts`).
- On a 409 the client adopts the server's version. It does not retry its own.
- Two clients at one gate: the first answer wins.

### Settings and credentials

- `GET /settings/{area}` reads. `PATCH /settings/{area}` edits with `If-Match: <rev>`.
- `PUT /settings/credentials/{id}` stores a credential. `DELETE` removes it. `POST /settings/credentials/{id}/test` tries it.
- No response contains a secret. A credential reads as `set`, `last4` and `source` only.
- The store is `$MACHINE_STATE_DIR/credentials`, with files of mode 0600. Compose already mounts that folder read-write. `~/.config/hardness` stays read-only (`compose.yaml`).
- The MCP token store is the pattern: a temporary file, mode 0600, then a rename (`fileTokenStore` in `apps/machine/src/adapters/mcp/tokens.ts`).
- The precedence is the store, then the environment, then the legacy file in `~/.config/hardness`. `source` says which one applies.
- A new value takes effect without a restart. The GitHub, Jira and Slack ports are hot-swappable.
- The secret redactor learns each stored value. Today it reads the config (`apps/machine/src/bootstrap/machine-secrets.ts`), which a hot swap would leave behind.
- The notch removes its Keychain copy after Test passes and the user confirms.

### Capabilities and health

- `GET /capabilities` says which areas this backend has on.
- `GET /health` gains `instanceId` and the version. Today it answers `ok`, `problems`, `slots`, the policy and `reposDir` (`machine.routes.ts`).
- `instanceId` names the install. A client that sees another one drops its cursors.

### The stream

- The planner sends `entity.updated` and `entity.deleted`, each with a `seq`. The `changes` table replays them.
- The other areas send `*.changed`, live only. It is an invalidation: the client reads the list again.
- `reset` is sent when `since` is older than the 30-day tombstones. The client reads everything again.
- `run.started` and `run.ended` replace `stage.started` and `task.closed`. The first carries a host path (`cwd`) and a container name today (`StreamMessage` in `packages/contracts/src/api.ts`).
- `task.updated` and `task.deleted` stay as they are, with their `seq`.
- The TUI still reads `stage.started` and `task.closed` (`apps/board/src/model.rs`). The backend sends both forms until B8 removes the old ones.

### Logs and artifacts

- `GET /tasks/{id}/runs/{runId}/log` reads a log. `GET /tasks/{id}/runs/{runId}/log/stream` follows it.
- `GET /tasks/{id}/artifacts/{id}` sends the bytes of an artifact, path-safe, with Range and `nosniff`.
- On the wire, `artifacts.path` becomes `name` and `href`. The Rust `Artifact` requires `path` (`apps/board/src/model.rs`), so `path` stays beside them until B8.

### No host paths, and https beyond loopback

- A new contract carries no host path. A repository is `owner/name`.
- `/github/pr` (`path`) and `/github/clone` (`dest`) gain forms without a path in B2. Older fields, such as `repoPath`, `worktreePath` and `localPath`, stay until their notch PR has moved off them.
- An address beyond loopback must be https, and the client refuses plain http. The backend starts no TLS of its own, so a proxy in front of it ends the TLS.
- Beyond loopback the backend already refuses to start without a token (`apps/machine/src/config.ts`).

### Fixtures

The Swift package's fixtures are captured from a running backend PR, before its notch PR starts.

## Multi-account GitHub routing

`RoutedGitHub` stands behind the `GitHub` port (`apps/machine/src/application/github.ts`). For each call it takes the account in this order:

1. the account picked for the repository;
2. the default account of the repository's owner;
3. the only account, when there is one.

Otherwise the call fails with `no_account`.

- A write never falls back silently to another account. A wrong-account comment or merge is worse than a refusal.
- Every write names its repository. Today `replyToThread`, `resolveThread`, `threadResolved` and `enqueuePr` take only a node id. They gain a slug.
- "Our own comment" means the author is in the set of the accounts' logins. One login decides it today in:
  - `apps/machine/src/application/pr-watch.ts`, which also keeps it after the first read;
  - `apps/machine/src/application/evidence-publish.ts`;
  - `apps/machine/src/application/stages/ship-monitor.ts`, `rereview.ts` and `pr-review.ts`.
- A set that cannot be read counts no approval. The ship monitor already does this for an unknown login.
- A git credential helper answers by `owner/name`. Today compose sets `!gh auth git-credential` for all of `https://github.com`, so git never names the repository. The helper needs `credential.useHttpPath`.
- No session gets a GitHub token from the backend. In a session, a `gh` account keeps working from `gh`. A pasted-token account uses the folder's own sign-in.

## Session consent

Sessions stay in the notch. Claude and Codex accept Luna's own tools without a prompt there. So a permission prompt cannot be the gate, and consent lives in Luna's executor.

| A session may | How |
|---|---|
| Read tickets, PRs, the inbox, Jira, Slack, the backlog and the plan | freely |
| Comment on and update its own bound ticket | freely; the binding is resolved at call time |
| Create, start or send anything else | a proposal: a card that a person accepts once (`ProposalDesk`) |
| Decide a gate, merge, close, archive, delete or abort | never: no tool exists |

- The proposals are `ticket_propose`, `ticket_handoff`, `jira_propose`, `slack_propose` and `github_propose`.
- A person can untick rows of a proposal. Each row is sent with its own idempotency key, so a retry makes nothing twice.
- `ticket_start_work` binds without a card only when the user's latest message named that ticket.
- The tool list is always the same. A session never learns the machine token.
- Text from Slack and Jira reaches a session as untrusted data.
- Outside the app, the session socket gains mode 0600, a `getpeereid` check and a capability per session first.

## Privacy

- Slack text and the GitHub, Jira and Slack tokens live on the backend. A notch user's text and tokens stayed on the device before this RFC.
- Slack text is cleared 30 days after an item is done. It is never logged.
- The prune deletes done `slack_items` after 30 days (`KEEP_DONE_MS` in `apps/machine/src/domain/slack-item.ts`, `prune` in `slack-inbox.ts`). That covers one of the places that hold Slack text.
- B6 takes the rest into the retention job:
  - `slack_drafts`, which has `text` and `original`;
  - the truth files under `ground-truth/conversation/`;
  - the decision records of the Slack packs. They are kept 365 days by default (`MACHINE_DECISIONS_RETENTION_DAYS`);
  - the folders of failed triage runs. They are kept `MACHINE_RETENTION_DAYS`.
- A private thread's text is not kept in the truth files today (`conversation-truth.ts`). That stays.
- Tokens are write-only over the API and are mode 0600 on disk.
- The notch rewrites its rules and its privacy page in its Slack PR. The App Store build shows the same text.

## What is removed, and when

**In the Jira PR (B5).** RFC 0004's exclusions from Jira. They are in `jiraOf` and `branchLinkOf` (`domain/jira-link.ts`) and in `detectJira` (`application/pipeline.ts`). `NotchTaskError` goes as well (`application/jira-tasks.ts`), with its 409 `notch_task` (`adapters/http/app.ts`, `routes/jira.openapi.ts`).

**In the Slack PR (B6).** The four `fromNotch` returns in `application/threads.ts`. B5 and B6 run in parallel, so the last of the two removes the function itself. Docs that describe the exclusions, such as "Notch tasks" in `docs/architecture.md`, change with the code.

**After the user confirms (B8, last).** These go together, and not before:

- `apps/board`;
- the `/foreman` and `/ticket-chat` routes with the `foreman` and `ticket_chat` packs, roles and prompts;
- the pinned tests (`packages/contracts/src/index.test.ts`, `readme.test.ts`, `apps/machine/src/domain/luna-ci-parity.test.ts`, `scripts/setup/lib.test.sh`, the site tests);
- the CI `board` job, the board checks in `luna.yaml`, the Makefile and package scripts, the setup scripts, the docs and the site copy;
- `stage.started`, `task.closed` and `artifacts.path`.

**In the notch (N-del).** The local clients, one PR per domain, after the user has proven that domain.

The machine's Jira, Slack and PR loops, and the MCP bridge, are not removed. RFC 0004's step 7 is void.

## Rollout

luna-tui #258 merges first. One pull request per domain per repository, backend first. Each PR regenerates `apps/machine/openapi.json` and updates `docs/api.md`. Each PR that is larger than the budget carries a `Size-budget-override:` line.

B1 fixes a gap first. `full-document.ts` and `openapi.test.ts` never pass `prDesk`. So five GitHub routes are missing from `openapi.json`: the detail, ready, lookup, search and `POST /github/pr`.

| PR | Scope |
|---|---|
| B0 | This RFC, the RFC 0004 header, the "Keep the TUI's integrations" section of `CLAUDE.md` |
| B1 Foundation | `main.ts` split into bootstrap modules, the settings and credential store, hot-swappable ports, `/capabilities`, the stream, logs and artifacts, `make update`. Fixes: environment passthrough in `compose.yaml`, the MCP redirect port, `prWatch` independent of `MACHINE_GITHUB_PRS` |
| B2 GitHub | `RoutedGitHub`, the account picks, the slug on node-id calls, own comments by the set of logins, the git credential helper |
| B3 Tickets and planner | Migrations, `domain/board-moves.ts`, `application/planner.ts`, session execution, batch, numbers, the matrix of state and event |
| B4 Inbox | `domain/inbox.ts` and `application/inbox.ts`, with the Rust tests ported as fixtures; notices deduplicated in Postgres |
| B5 Jira | Issue detail, list, comment, transition, projects, statuses, import, mapping; RFC 0004's Jira exclusions go |
| B6 Slack | Thread read, rules and VIPs as settings, retention; RFC 0004's Slack exclusions go |
| B7 Ops areas | `/floor`, jobs as 202, repositories by `owner/name` |
| B8 Delete the TUI | Last, after the user confirms |

| PR | Scope in luna-notch |
|---|---|
| N1 Foundation | One transport loop with registered domains, the address and token, `Mirror`, `Outbox`, `TicketPatch`, the Machine pane, the key registry core |
| N2 GitHub | Backend accounts; the session PR tab, composer, search and lookup off `gh`; Pulls keys |
| N3 Tickets and planner | `BoardBacking`, verbs as patches and actions, "Start on this Mac" through `/session`, the ticket workspace, the export |
| N4 Sessions MCP | Tools, `ProposalDesk`, binding, hand-off, plan to tickets |
| N5 Inbox | The snapshot swap, the client-side merge, the digest |
| N6 Jira | Adapters, the credential hand-over |
| N7 Slack | Shared chat types first, then the adapter and watches |
| N8 Machine mode | One "Machine" window mode (Floor, Backlog, Tickets, Compliance, Economy, Repos) and the log viewer |

| Wave | Backend | Notch |
|---|---|---|
| 0 | #258 merged by the user; B0 | none |
| 1 | B1 | N1, with fixtures from B1 |
| 2 | B2, B3 | N2, then N3 once B3's contract is merged; N8 on fixtures |
| 3 | B4, B5, B6, B7 | N4, N5 |
| 4 | none | N6, N7, N8 |
| 5 | The user tests end to end; B8 only after confirmation | N-del per domain |

Rules for the pilot:

- The flag of a domain turns the notch's poller and `JiraSync`, `GitHubBoardSync` and `AutoApproval` off in the same change.
- The notch retires its SwiftData board records and never deletes them.
- The outbox holds only things that already happened, such as focus minutes and session reports.
- The user merges. Nobody merges or deploys for the user.

## Alternatives considered

**Keep RFC 0004: the notch owns the ticket, Jira and Slack.** Rejected. The notch would keep copies of integrations that the machine already has and tests. The two would keep drifting.

**Keep both boards and sync them.** Rejected. Two stores of one ticket need a conflict rule for each field, and each move and comment would risk a second write.

**Keep the TUI as the operator's console.** Rejected. It is 56 thousand lines, and each feature would need a second implementation. Its views move to the notch's Machine mode.

**A second ticket table for the planner.** Rejected. A ticket and its run would need joins and two lifecycles. A 1:1 side table keeps one row as the ticket.

**Planner fields as columns of `tasks`.** Rejected. A label edit would move `updated_at`, and with it staleness, the inbox order and the digest.

**Reuse `implementing` for a session.** Rejected. After a restart, `recover()` would escalate the ticket, and the caps per repository would count it.

**Let sessions hold the machine token.** Rejected. The token controls gates, merges and every credential.

**Ask with the CLI's permission prompt.** Rejected. Both CLIs accept Luna's own tools on their own in the notch today.

**One GitHub account with an environment switch.** Rejected. The user works across accounts at the same time.

**The notch keeps the credentials and sends one per call.** Rejected. The loops run without the notch, so the backend needs the credentials when the Mac app is closed.

## Risks

1. **Two writers during the pilot.** Both sides could write to Jira, Slack or GitHub. The one flag that switches both limits it.
2. **A session ticket in a pipeline path.** A query over open tasks may forget `in_session`. A matrix test covers each state and event.
3. **A write from the wrong account.** A refusal replaces a fallback.
4. **Muscle memory.** The old `X` and `C` keys change meaning. `y` confirms both, and a one-time line says that keys changed.
5. **One token controls every credential.** A caller with the machine token can replace them, though it cannot read them. Remote use needs TLS.
6. **`seq` moves often.** A stage that moves a task also moves its `seq`, so an edit during a run can meet a 409. The client adopts the server's version.
7. **Text kept elsewhere.** A copy of Slack text outside `slack_items` outlives the 30 days until B6 covers it.
8. **Unverified, checked in wave 1.** Docker uid mapping on 0600 files, the sandboxed App Store network to loopback, and the test time in CI.

## Open questions

- **The column of `in_session`.** `COLUMN_OF` needs one entry for each state. B3 proposes Build and freezes it before fixtures are captured.
- **The cycle clock.** `computeSla` excepts `pr_watch` from the cycle target (`apps/machine/src/domain/sla.ts`). B3 says whether `in_session` is excepted as well.
- **Two exclusions that are neither Jira nor Slack.** One is the notch's Stop at a gate (`abort` in `pipeline.ts`). The other is the automatic plan approval, which skips a `notch` task (`autoApprovePlans`). B3 says what becomes of each. The notch's own `AutoApproval` is off by then.
- **An Evidence comment by another account.** The machine finds its comment by its marker and author (`evidence-publish.ts`). B2 says what it does when the repository's account changed since.
- **A ticket made from a Slack message.** Its description holds text from the thread (`toTask` in `slack-inbox.ts`). B6 says whether the 30 days apply to it.
- **Pasted-token accounts in local sessions.** Today they use the folder's own sign-in. The user may ask for another way.

## Verification

- **Backend:** no secret in any response; a restart with an `in_session` ticket; a batch that fails as a whole; a hot swap under polling; a path traversal on artifacts; `openapi.json` against the mounted routes.
- **End to end:** credentials entered in Settings, then a PR read as the right account. A ticket from New to Done with its gates from the notch. A session that proposes three tickets, with one accepted card. Jira and Slack replies from the notch, with no duplicate from the old loops. With the backend stopped, the notch says so and nothing falls back.
