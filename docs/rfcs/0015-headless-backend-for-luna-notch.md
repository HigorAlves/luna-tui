# RFC 0015 — luna-tui as the headless backend for Luna Notch

- **Author:** Higor Alves
- **Status:** Proposed (2026-12-01); set to Accepted when this PR is merged
- **Created:** 2026-12-01
- **Supersedes:** [RFC 0004](./0004-harness-for-luna-notch.md)
- **Discussion:** to come (the PR that adds this file)
- **Contract:** [0015-contract.md](./0015-contract.md), a part of this RFC
- **Related:** [RFC 0005](./0005-software-factory-v1-5.md) (stages, gates, Evidence Pack), [RFC 0009](./0009-sandbox-state-of-the-art.md) (credentials, egress), [RFC 0011](./0011-small-agent-teams.md) (the foreman), [RFC 0013](./0013-designer-agents.md) (the MCP bridge, the token store)

## Summary

luna-tui becomes a headless backend. Luna Notch (the macOS app) becomes its only client, over REST and Server-Sent Events. The Rust TUI (`apps/board`) is deleted last, and only after the user confirms it.

The backend owns tickets, the planner, GitHub with several accounts, Jira, Slack and the inbox. The notch owns sessions, Teams, Vercel and what runs on the device. Sessions (Claude Code, Codex) replace the planning chat and the foreman of the TUI.

RFC 0004 said the opposite: the notch owned the ticket, Jira and Slack, and its step 7 retired the machine's loops. This RFC reverses that. The loops stay here, and the notch's own clients go.

In this RFC, "the backend" is the machine (`apps/machine`). The [contract](./0015-contract.md) is what both repositories build against. An implementer does not change it alone. What it lists under "Frozen later" is not frozen.

## Context

- **Two of everything.** The notch runs its own clients for Jira, Slack and GitHub. The machine runs the same integrations (`apps/machine/src/adapters/jira/`, `slack/` and `github/`). Both can write to one issue or thread.
- **The first scope is merged.** luna-tui #257 and luna-notch #109 let the notch read GitHub from the machine. The routes are in `apps/machine/src/adapters/http/routes/github.routes.ts`.
- **RFC 0004's rule is in the code.** A task whose `source.kind` is `notch` has no Jira link and no Slack thread (`fromNotch` in `apps/machine/src/domain/jira-link.ts`, `apps/machine/src/application/threads.ts`).
- **The columns already match.** The eight columns come from the state of a task (`COLUMNS` and `COLUMN_OF` in `packages/contracts/src/index.ts`).
- **The stream already replays tasks.** Each change of a `tasks` row takes the next `seq`. A deleted task leaves a tombstone for 30 days (`1794100000000-AddTaskSeq.ts`, `TOMBSTONE_RETENTION_DAYS` in `apps/machine/src/adapters/persistence/prune.ts`).
- **Some rules live only in Rust.** They are in `apps/board/src`: when a card is stale (`look_at` in `model.rs`), the inbox splits (`inbox.rs`), the notices (`notify.rs`) and the digest (`digest.rs`).
- **One GitHub token.** The machine makes one client from `GITHUB_TOKEN` or `GH_TOKEN` (`apps/machine/src/main.ts`, `apps/machine/src/config.ts`).
- **One Jira site, one Slack workspace.** The config holds one of each (`JiraConfig` and `SlackInboxConfig` in `config.ts`). One client of each serves the whole machine (`jiraApi` and `slackApi` in `main.ts`).

## Goals

- The notch is a client of one backend. It has no Jira, Slack, GitHub or board poller of its own.
- Each domain moves to the backend in its own pull requests, behind a flag, with parity first.
- Never two writers: the flag that turns a domain to the backend also turns the notch's own loops for it off.
- A ticket runs in the backend pipeline, or a session works it on this Mac and reports.
- Several GitHub accounts work at the same time. The backend chooses one by repository.
- Several Jira sites and several Slack workspaces work at the same time. One that fails does not blank the others.
- Budgets per ticket, per project and per day hold on the backend. The ticket's is RFC 0014's ([parallel build](./0014-parallel-build.md)). So do recipes.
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
- Per-stage Start prompts on the backend. They stay in the notch, per Mac, for sessions that "Start on this Mac" starts. No pipeline run reads them.
- Card limits. They go away with the notch's local board (N-del).
- GitHub Enterprise. The backend works with github.com only. Enterprise accounts in the notch stop working when its local GitHub client is deleted (N-del).

## Who owns what

| Backend (`apps/machine`) | Luna Notch |
|---|---|
| Tickets: text, labels, due date, comments, subtasks, priority, number, execution | Sessions (Claude Code, Codex) and the session's tools |
| Budgets per ticket (RFC 0014's ceiling), per project and per day | Recipes of a local session, which stay usable there |
| Recipes that a pipeline run uses | The look of every screen |
| The planner: projects, templates, recurrences, views, day plan, timeboxes, rituals, focus log | The window, the island, shortcuts, the `ProposalDesk` |
| GitHub with several accounts, and which account a repository uses | Teams and Vercel |
| Jira, several sites: loops, issues, comments, transitions, import, mapping | On-device models, speech, the calendar |
| Slack, several workspaces: inbox, rules, watches, replies, retention | The client half of the inbox: local session requests and Teams are merged there |
| The inbox, the digest and the notices | Display, and the keys that act on them |
| Stages, gates, engines, slots, the floor, logs and artifacts | Start, Stop and Update of the backend, from a click (direct build) |
| Credentials for GitHub, Jira and Slack | The backend's address and its own API token |

Rules:

- The backend talks to GitHub, Jira and Slack for every ticket, whatever its source, except old `notch` rows.
- The backend runs on this Mac at `127.0.0.1`. The address is a setting.
- The App Store build uses a pasted address and token (Keychain). It has no lifecycle controls.
- The columns are the backend's eight, from the state. A drag becomes a legal action or says why not.
- The third stage is "Plan" (`COLUMNS` in `packages/contracts/src/index.ts`). The notch's header over its first group of columns is "Planning", so the two never share a name.
- The look of the notch follows the Luna UI Study. Where the study and this RFC disagree on behaviour, this RFC wins.

## The contract, in short

The full text is [0015-contract.md](./0015-contract.md). These are its main rules.

- **Compatibility.** Until B8 every existing route keeps its request and response shape, so the TUI keeps working. New routes may require more.
- **Ticket.** A ticket is a row of `tasks`. The planner's fields are in a 1:1 side table, so an edit of a label does not move `updated_at`. A new ticket has a new source kind, `luna`. Rows with the kind `notch` keep today's behaviour.
- **Concurrency.** `If-Match` conflicts per field. A 409 carries the server's item, and the client never drops the user's text silently.
- **Idempotency.** One table holds the keys of every POST that creates or sends. A send whose outcome is unknown is not sent again by itself.
- **Clocks.** No clock answers the gates of a ticket that a session made. The user is asked to confirm this default.
- **Sessions.** One session holds a ticket, in the new state `in_session`. The contract has its routes, its from and to table, and how each list treats it.
- **The stream.** One cursor covers tickets and planner entities. `reset` and `instanceId` rest on rows in Postgres. Every existing message is listed as kept or replaced.
- **Credentials.** The server mints each id. A response never contains a secret. A credential is bound to its host, and a deleted one is never replaced by the environment.
- **Several of each.** GitHub accounts, Jira sites and Slack workspaces each have their own error. A write names its target or is refused when several are configured.
- **Never two writers.** A domain's loops and automatic writes run only while its area is enabled. The notch turns that on in the step that turns its own loops off.
- **Budgets and recipes.** A budget stops a ticket between stages, with no new state. A ticket's ceiling keeps the one writer that RFC 0014 gave it. Raise, for a project or a day, is a person's click. A recipe in a pipeline run starts no CLI.
- **No host paths.** A repository on the wire is `host/owner/name`. An address beyond loopback is https.

## Multi-account GitHub routing

`RoutedGitHub` stands behind the `GitHub` port (`apps/machine/src/application/github.ts`). For each call it takes the account in this order:

1. the account picked for the repository;
2. the default account of the repository's owner;
3. the only account, when there is one.

Otherwise the call fails with 409 `no_account`.

- A write never falls back silently to another account. A wrong-account comment or merge is worse than a refusal.
- Every write names its repository. Today `replyToThread`, `resolveThread`, `threadResolved` and `enqueuePr` take only a node id. They gain a slug.
- "Our own comment" means the author is in the set of the accounts' logins. One login decides it today in:
  - `apps/machine/src/application/pr-watch.ts`, which also keeps it after the first read;
  - `apps/machine/src/application/evidence-publish.ts`;
  - `apps/machine/src/application/stages/ship-monitor.ts`, `rereview.ts` and `pr-review.ts`.
- A set that cannot be read counts no approval. The ship monitor already does this for an unknown login.
- A git credential helper answers by `owner/name`. Today compose sets `!gh auth git-credential` for all of `https://github.com`, so git never names the repository. The helper needs `credential.useHttpPath`.
- No session gets a GitHub token from the backend. In a session, a `gh` account keeps working from `gh`. A pasted-token account uses the folder's own sign-in.
- One account that fails does not blank the others. The routes and fields are in the contract.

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
- The tool list is always the same. Luna never hands a session the machine token. That is not a boundary: see Privacy.
- Text from Slack and Jira reaches a session as untrusted data.
- Outside the app, Claude Code uses the mod. Codex in a terminal is served in part, by a shim from a clicked config edit.
- For both, the session socket gains mode 0600, a `getpeereid` check and a capability per session first.

## Privacy

- Slack text and the GitHub, Jira and Slack tokens live on the backend. A notch user's text and tokens stayed on the device before this RFC.
- Slack text is cleared 30 days after an item is done. It is never logged.
- The prune deletes done `slack_items` after 30 days (`KEEP_DONE_MS` in `apps/machine/src/domain/slack-item.ts`, `prune` in `slack-inbox.ts`). That covers one of the places that hold Slack text.
- B6 takes the rest into the retention job:
  - `slack_drafts`, which has `text` and `original`;
  - the truth files under `ground-truth/conversation/`;
  - the decision records of the Slack packs. They are kept 365 days by default (`MACHINE_DECISIONS_RETENTION_DAYS`);
  - the folders of failed triage runs. They are kept `MACHINE_RETENTION_DAYS`;
  - the history that Intake keeps on a card (`CardFields.history` in `packages/contracts/src/card.ts`);
  - `approvals.requested`, `events.payload` and the stage run folders, where they hold that text;
  - the traces, if they hold it. `pnpm start` starts Laminar, and runs are traced once it has a key. B6 checks.
- Notices and the digest store ids only, never text.
- The text of an item that is never done is kept. Only done starts the 30 days.
- A session that reads Slack or Jira sends that text to its model's provider. So does a pack.
- Jira text now persists on the backend (`tickets.canonical`). The notch stored none.
- A private thread's text is not kept in the truth files today (`conversation-truth.ts`). That stays.
- Tokens are write-only over the API and are mode 0600 on disk.
- Under compose the store is a Docker named volume that only the machine container mounts. A session cannot read it with `cat`. A process with Docker access still reaches it.
- Under `pnpm dev` the store is files of mode 0600 in `$MACHINE_STATE_DIR/credentials`. A session that runs as the user can read them.
- **The API token is readable.** It stays in `~/.config/hardness/machine-api-token`. A session that runs commands as the user can read it and call the API with it. It can then act through the backend, gates included, but no answer contains a secret.
- The same holds for credentials in the environment, in legacy files and in `$MACHINE_STATE_DIR/mcp`, which stay where they are.
- The privacy page says all of this. Today the notch's secrets are in the Keychain.
- The notch rewrites its rules and its privacy page in its Slack PR. The App Store build shows the same text.

## What is removed, and when

**RFC 0004's exclusions.** They are in `jiraOf` and `branchLinkOf` (`domain/jira-link.ts`), `detectJira`, `abort` and `autoApprovePlans` (`application/pipeline.ts`), `NotchTaskError` (`application/jira-tasks.ts`) and the four returns in `application/threads.ts`. The automatic answers of an escalated gate have one more (`gateUntrusted`). They stay for rows with `source.kind: "notch"`, which gain no Jira or Slack write. New tickets have the kind `luna`, so no exclusion meets them. B5 and B6 keep them. `JiraSync` applies to tickets of any other source, and never to an old `notch` row. The code goes with the TUI, or later, when no open `notch` row is left.

**After the user confirms (B8, last).** These go together, and not before:

- `apps/board`;
- the `/foreman` and `/ticket-chat` routes with the `foreman` and `ticket_chat` packs, roles and prompts;
- the pinned tests (`packages/contracts/src/index.test.ts`, `readme.test.ts`, `apps/machine/src/domain/luna-ci-parity.test.ts`, `scripts/setup/lib.test.sh`, the site tests);
- the CI `board` job, the board checks in `luna.yaml`, the Makefile and package scripts, the setup scripts, the docs and the site copy;
- `stage.started`, `task.closed`, `artifacts.path`, `slack.items`, the old forms of the routes, and the synchronous routes that have a job.

**In the notch (N-del).** The local clients, one PR per domain, after the user has proven that domain. The tickets PR also removes the card limits. The local Start prompts stay. The GitHub PR ends the notch's Enterprise accounts.

The machine's Jira, Slack and PR loops, and the MCP bridge, are not removed. RFC 0004's step 7 is void.

## Rollout

luna-tui #258 and #259 are merged, and this RFC builds on both. One pull request per domain per repository, backend first. Each PR regenerates `apps/machine/openapi.json` and updates `docs/api.md`. Each PR that is larger than the budget carries a `Size-budget-override:` line.

B1 fixes a gap first. `full-document.ts` and `openapi.test.ts` never pass `prDesk`. So five GitHub routes are missing from `openapi.json`: the detail, ready, lookup, search and `POST /github/pr`.

| PR | Scope |
|---|---|
| B0 | This RFC, the RFC 0004 header, the "Keep the TUI's integrations" section of `CLAUDE.md` |
| B1 Foundation | `main.ts` split into bootstrap modules, the settings and credential store (a `credentials` volume in `compose.yaml`, a backup and restore note in the docs, no migration, `make down` keeps it), hot-swappable ports, `/capabilities`, the idempotency table, the stream, logs and artifacts, `make update`. Fixes: environment passthrough in `compose.yaml`, the MCP redirect port, `prWatch` independent of `MACHINE_GITHUB_PRS` |
| B2 GitHub | `RoutedGitHub`, the account picks, the slug on node-id calls, own comments by the set of logins, the git credential helper; PR comment, thread reply and resolve, check re-run, per-file patch |
| B3 Tickets and planner | Budgets per project and day with raise, and `task.hold`; recipes; migrations, `domain/board-moves.ts`, `application/planner.ts`, session execution, batch, numbers, `task.repo`, the matrix of state and event |
| B4 Inbox | `domain/inbox.ts` and `application/inbox.ts`, with the Rust tests ported as fixtures; notices deduplicated in Postgres |
| B5 Jira | Several sites; issue detail, list, comment, transition, projects, statuses, import, mapping. The exclusions for `notch` rows stay |
| B6 Slack | Several workspaces; thread read, rules and VIPs as settings, retention. The exclusions for `notch` rows stay |
| B7 Ops areas | `/floor`, jobs as 202 beside the synchronous routes |
| B8 Delete the TUI | Last, after the user confirms |

| PR | Scope in luna-notch |
|---|---|
| N1 Foundation | One transport loop with registered domains, the address and token, `Mirror`, `Outbox`, `TicketPatch`, the Machine pane, the key registry core |
| N2 GitHub | Backend accounts; the session PR tab, composer, search and lookup off `gh`; Pulls keys |
| N3 Tickets and planner | `BoardBacking`, verbs as patches and actions, "Start on this Mac" through `/session`, the ticket workspace, the export, the "Plan" stage under the "Planning" header |
| N4 Sessions MCP | Tools, `ProposalDesk`, binding, hand-off, plan to tickets |
| N5 Inbox | The snapshot swap, the client-side merge, the digest |
| N6 Jira | Adapters, the credential hand-over |
| N7 Slack | Shared chat types first, then the adapter and watches |
| N8 Machine mode | One "Machine" window mode (Floor, Backlog, Tickets, Compliance, Economy, Repos) and the log viewer |

| Wave | Backend | Notch |
|---|---|---|
| 0 | #258 and #259, merged by the user; B0 | none |
| 1 | B1 | N1, with fixtures from B1 |
| 2 | B2, B3 | N2, then N3 once B3's contract is merged; N8 on fixtures |
| 3 | B4, B5, B6, B7 | N4, N5 |
| 4 | none | N6, N7, N8 |
| 5 | The user tests end to end; B8 only after confirmation | N-del per domain |

Rules for the pilot:

- The step that turns a domain to the backend turns the notch's loops off and `settings/{area}.enabled` on, together. A failure of either leaves both off.
- In the notch, `JiraSync`, `GitHubBoardSync`, `AutoApproval` and the Jira import stop with the tickets flag. The Jira poller stops with the Jira flag.
- The backend's `JiraSync` runs under the tickets area, and its Jira watch and intake under the Jira area. So wave 3 starts no loop that the notch still runs.
- The notch retires its SwiftData board records and never deletes them.
- The outbox holds only things that already happened, such as focus minutes and session reports.
- The user merges. Nobody merges or deploys for the user.

## Alternatives considered

**Keep RFC 0004: the notch owns the ticket, Jira and Slack.** Rejected. The notch would keep copies of integrations that the machine already has and tests. The two would keep drifting.

**Keep both boards and sync them.** Rejected. Two stores of one ticket need a conflict rule for each field, and each move and comment would risk a second write.

**Keep the TUI as the operator's console.** Rejected. It is about 59 thousand lines, and each feature would need a second implementation. Its views move to the notch's Machine mode.

**A second ticket table for the planner.** Rejected. A ticket and its run would need joins and two lifecycles. A 1:1 side table keeps one row as the ticket.

**Planner fields as columns of `tasks`.** Rejected. A label edit would move `updated_at`, and with it staleness, the inbox order and the digest.

**Reuse `implementing` for a session.** Rejected. After a restart, `recover()` would escalate the ticket, and the caps per repository would count it.

**Let sessions hold the machine token.** Rejected. The token controls gates, merges and every credential.

**Ask with the CLI's permission prompt.** Rejected. Both CLIs accept Luna's own tools on their own in the notch today.

**One GitHub account with an environment switch.** Rejected. The user works across accounts at the same time.

**A default Jira site or Slack workspace for writes.** Rejected. A comment on the same key of the wrong site, or a reply in the wrong workspace, is a write that nobody asked for.

**One poller over all sites or workspaces.** Rejected. One refused token or one rate limit would stop the reads of all of them, as it does now.

**The notch keeps the credentials and sends one per call.** Rejected. The loops run without the notch, so the backend needs the credentials when the Mac app is closed.

## Risks

1. **Two writers during the pilot.** Both sides could write to Jira, Slack or GitHub. The one flag that switches both limits it.
2. **A session ticket in a pipeline path.** A query over open tasks may forget `in_session`. A matrix test covers each state and event.
3. **A write from the wrong account, or to the wrong site or workspace.** A refusal replaces a fallback and a default.
4. **Muscle memory.** The old `X` and `C` keys change meaning. `y` confirms both, and a one-time line says that keys changed.
5. **One token controls every credential.** A caller with the machine token can replace them, though it cannot read them. Remote use needs TLS.
6. **An edit that meets a 409.** A run changes a ticket often. The conflict is per field, so only an edit of the same field meets one.
7. **Text kept elsewhere.** A copy of Slack text outside `slack_items` outlives the 30 days until B6 covers it.
8. **Ids that collide.** A Jira key or a Slack channel id repeats across sites and workspaces. A query that forgets the site would act on another ticket. Migrations and tests cover each key in the contract's table.
9. **One failing site blanks the rest.** Today one refused token ends a pass for all. A test fails one site and one workspace and checks the others.
10. **Two writers of one ceiling.** A ticket's ceiling has one route, `POST /tasks/{id}/budget`, and one gate that grants. A second route would let two limits disagree. So the budgets of this RFC stop at the project and the day.
11. **A readable API token.** A session that runs commands as the user can read the API token and call the backend as the notch does. Luna never hands it over. That is not a boundary. This RFC leaves the token where it is. Moving it is open, and it is in the contract's list "Frozen later".
12. **Docker access reaches the store.** A process that can run Docker can read the credentials volume. Under `pnpm dev` the same user can read the files.
13. **A lost volume.** `docker compose down -v` or a volume prune deletes the credentials, and the Keychain copy is gone by then. The docs say how to back them up and restore them. A backup holds the secrets in the clear.
14. **A send with no known outcome.** A backend that stops between a send and its record answers `idempotency_pending`. A person decides, so a reply is never sent twice by itself.
15. **Unverified, checked in wave 1.** The owner and mode of the files in the named volume. The sandboxed App Store network to loopback. The test time in CI.

## Open questions

What is open is the contract's list "Frozen later". Each row names the PR that freezes it.

## Verification

- **Backend:** no secret in any response; credentials that outlive `make down` and `make up`; no stage container that mounts the volume; a restart with an `in_session` ticket; a batch that fails as a whole; a hot swap under polling; one Jira site and one Slack workspace that fail while the others read; the same key on two sites; a raise of a project or a day that lets a held ticket go on; a ticket's budget read the same on `Task.budget` and `GET /budgets`; a retry of a send after a stop; a PATCH of one field while another changes; a `reset` below the pruned `seq`; a redirect that gets no secret; a path traversal on artifacts; `openapi.json` against the mounted routes.
- **End to end:** credentials entered in Settings, then a PR read as the right account. A ticket from New to Done with its gates from the notch. A session that proposes three tickets, with one accepted card. `@LUNA-14` and a start verb, the PR reported, then a hand-off. Jira and Slack replies from the notch, with no duplicate from the old loops. With the backend stopped, the notch says so and nothing falls back.
