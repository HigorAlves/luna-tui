# RFC 0015 — the contract between the backend and Luna Notch

This is the contract of [RFC 0015](./0015-headless-backend-for-luna-notch.md). Both repositories build against it. An implementer does not change it alone.

What is not decided here is in one list at the end, "Frozen later". Nothing on that list is frozen. `B1` to `B8` and `N1` to `N8` are the pull requests of the RFC's rollout.

## General rules

### Compatibility until B8

- Until B8 every existing route keeps its request and its response shape. A response may gain fields. A request may gain optional fields.
- On an existing route, `If-Match`, `gate`, `site` and `workspace` are optional. On a new route that needs one, it is required. Without it the answer is 428 `precondition_required`.
- `PATCH /tasks/{id}` exists today, so it takes `If-Match` as optional. The notch always sends it.
- With exactly one Jira site or Slack workspace configured, an old-form write uses it. With several it answers 409 `site_required` or `workspace_required`.
- Old fields that the TUI reads stay beside their replacements. They are `stage.started`, `task.closed`, `artifacts.path`, and the three GitHub and Slack snapshots.

### Addresses and repositories

- A new contract carries no host path. Older fields (`repoPath`, `worktreePath`, `localPath`, `reposDir`) stay until their notch PR has moved off them.
- A repository on the wire is `repo: "host/owner/name"`, for example `github.com/acme/app`. Only github.com works. The host is on the wire so that another one needs no new field.
- A route with `{owner}/{name}` in its path takes `?host=`, with `github.com` as the default.
- `task.repo` is the new field. B3 adds it. `repoPath` stays beside it.
- A PR keeps `repo` as `owner/name`, its shape today, and gains `host`.
- An address beyond loopback must be https. The client refuses plain http. The backend serves no TLS, so a proxy in front ends it.
- Beyond loopback the backend refuses to start without a token today (`apps/machine/src/config.ts`).

### Errors

The shape is `{ error, message }`, as today. A conflict adds `current`, the item as the server has it now.

| Status | `error` | When |
|---|---|---|
| 400 | `unknown_ref` | a batch row names a reference that is in neither the body nor an earlier key |
| 400 | `unsupported_host` | a GitHub credential for a host other than github.com |
| 401 | `token_required` | `/settings/credentials*` on a backend with no machine token |
| 409 | `stale_seq` | a field that the PATCH names changed after `If-Match` |
| 409 | `stale_rev` | a settings area changed after `If-Match` |
| 409 | `stale_gate` | the `gate` is not the open one (exists today) |
| 409 | `invalid_transition` | the ticket's state does not take the action |
| 409 | `illegal_move` | the column is not a legal move now |
| 409 | `local_session` | a session holds the ticket |
| 409 | `session_held`, `session_mismatch` | another session holds it; the id is not the holder's |
| 409 | `idempotency_conflict` | the key came with another body (exists today) |
| 409 | `idempotency_pending` | the first request with this key has no recorded answer |
| 409 | `id_taken` | the client id is in use, or was |
| 409 | `site_required`, `workspace_required` | several are configured and the write names none |
| 409 | `no_account` | no GitHub account is chosen for the repository |
| 409 | `identity_taken`, `no_secret` | see Credentials |
| 409 | `limit_too_low` | a raise of a project or a day that does not reach above the spend |
| 428 | `precondition_required` | a new route misses `If-Match`, `gate` or a key |

A 401 for a wrong machine token stays `unauthorized`, as `apps/machine/src/adapters/http/access.ts` answers it.

## Concurrency

### `If-Match` is per field

- `If-Match` is the `seq` that the edit was made on, as a bare decimal (`If-Match: 4182`), with no quotes.
- The server refuses with 409 `stale_seq` only when a field that the PATCH names changed after that `seq`. Writes to other fields do not conflict.
- The body is `{ error, message, current }`. `message` names the field.
- The server keeps the `seq` at which each editable field last changed (`field_seq`, a jsonb column). A trigger fills it, so no writer is missed.
- The editable fields of a ticket are the ones of `PATCH /tasks/{id}` and of `plan-fields`. A planner entity follows the same rule with its own `seq`.

The client does this on `stale_seq`:

1. It adopts `current` for the field in conflict.
2. It keeps the user's text visible, with a way to send it again.
3. It never drops the text without saying so.

N1's `Mirror.conflicted` drops the edit today, so N1 changes it.

### Writes by the machine

- A machine write that changes nothing visible does not re-stamp `seq`. One that re-stamps publishes the task.
- Today neither holds. `JiraWatch.poll` calls `setJira` for each linked open ticket on each pass. The update re-stamps `seq`, and the task is published only when a field changed.
- `setJira` writes only when a field other than `syncedAt` changed. B1 does this, and B5 keeps it per site.
- B1 also moves the publication into the store: a committed change of a `tasks` row publishes it. Today `main.ts` publishes on four kinds of event.

### `updated_at`

- Any ORM write moves `updated_at`, whether `save` or `update`. `updateTask` uses `update`. Only raw SQL does not move it.
- These read it: the stale look (`look_at`, 20 minutes), the inbox order, the digest (`is_new`) and the prune of old runs (`pruneOldRuns`).
- So the planner's fields are in the side table `task_plan`, 1:1 with `tasks`. Its trigger touches the `tasks` row in SQL. That re-stamps `seq` and leaves `updated_at`.
- A touch must still re-stamp when B1 makes an unchanged row keep its `seq`.

### Gates

- A decision sends `gate`, the id of the open approval. The server answers 409 `stale_gate` otherwise.
- `gate` stays optional on `POST /tasks/{id}/decision` until B8. The notch always sends it.
- The body also takes `approval`, with the same meaning. The server takes both until B8, and `gate` wins when both come (`tasks.routes.ts`). `gate` is the name in this contract.
- The first answer wins, with one exception. A High-risk plan needs two names (`approver` of `DecisionInput`), so the first approval leaves the gate open.
- `POST /tasks/{id}/gate/hold` takes `{ hold }`, and answers 409 `no_escalation` when no escalated gate is open. It is in the ticket's `actions` as `hold` and `release`.

## The ticket

- A ticket is a row of `tasks`. There is no second ticket table.
- `POST /tasks` takes the new optional fields of this table, beside today's.

| Field | Where | Notes |
|---|---|---|
| `id` | `tasks` | a UUID from the client |
| `number` | `tasks` | from the server, per project; null with no project |
| `projectId` | `task_plan` | a planner project. `Task.project` already exists as free text of the entry contract (`packages/contracts/src/card.ts`) and stays |
| `repo` | `tasks` | `host/owner/name` |
| `labels` | `task_plan` | label ids |
| `dueAt`, `manualPriority`, `estimateMinutes` | `task_plan` | `manualPriority` is `none`, `low`, `medium`, `high` or `urgent` |
| `day`, `dayOrder`, `startMinute` | `task_plan` | the day plan and the timebox; `day` is `yyyy-MM-dd` |
| `order` | `task_plan` | a number, the place in a column |
| `recurrenceId`, `eventRef`, `recipeId` | `task_plan` | |
| `dependsOn` | the card, today | not a new field. It is the card's own, flat on the task (`task.schema.ts`), 20 at most. A batch sets it |
| `hold` | computed | see Budgets |
| `execution`, `session` | `tasks` | see Sessions |

### `PATCH /tasks/{id}/plan-fields`

- `If-Match` is required. The body has any of the `task_plan` fields, and null clears one. The answer is 200, the `Task`.
- A `Task` carries the `task_plan` fields flat, beside the others.
- `number`, `hold`, `dependsOn`, `execution` and `session` are not `task_plan` fields, and this route refuses them with 400.

### Numbers and projects

- Only the backend gives numbers. A project has a `prefix` and a counter. The display name is `<prefix>-<number>`.
- A ticket with no project has a null number. The client shows the short id, as the TUI does.
- A ticket that changes project takes the next number of the new one. Its old number is never given again.
- A prefix is unique among the projects that are not archived.

### Sources

- A ticket that the notch or a session makes has the new source kind `luna`: `{ kind: "luna", by: "person" | "session" }`. It is trusted (`trustOf`).
- It is an ordinary ticket. The machine's Jira and Slack rules apply to it, as the settings of each domain say.
- The clocks never answer a ticket with `by: "session"`. That covers `autoApprovePlans` and the automatic answers of an escalated gate (`domain/gate-auto.ts`). A person answers its gates. This is a default that the user is asked to confirm.
- The clocks apply to a ticket with `by: "person"`, as the repository's `luna.yaml` says.
- Rows with `source.kind: "notch"` keep today's behaviour. They gain no Jira or Slack write, and `jiraKey` still only names the branch.
- The exclusions for `notch` rows stay: `fromNotch`, `NotchTaskError`, `detectJira`, the Stop at a gate (`abort`), `autoApprovePlans`, and the automatic answers (`gateUntrusted` is true for a `notch` task).
- They are removed with the TUI (B8), or later, when no open `notch` row is left. B5 and B6 keep them.
- `JiraSync` applies to a ticket of any other source, `luna` included. It never applies to an old `notch` row.

### `actions` and `moves`

- A ticket carries `actions: [{ id, allowed, reason, confirm }]` and `moves: [{ to, allowed, reason, confirm }]`.
- `allowed` is true exactly when `reason` is null. `confirm` is a sentence to show first, or null.
- A PR keeps today's `PrActionState`: `{ action, allowed, reason, needsClone }` (`packages/contracts/src/github.ts`). New Jira, Slack, backlog and job items use `actions`.
- The client shows `reason` and never guesses it.

### `POST /tasks/{id}/move`

- The body is `{ to, gate?, confirm?, reason?, approver? }`. `to` is a column (`COLUMNS`), not a state. `If-Match` is required.
- It answers 409 `stale_seq` only when the state, the open gate or the session changed after `If-Match`.
- A move that is not legal answers 409 `illegal_move`, with the reason in `message`.
- A move that decides a gate must carry `gate`. Without it the answer is 428.
- A move that needs a note, such as a send back, must carry `reason`. Without it the answer is 400 `reason_required`.
- A move whose `confirm` is not null needs `confirm: true`. Without it the answer is 428, with the sentence in `message`.

### Comments and subtasks

| Route | Body and answer |
|---|---|
| `GET /tasks/{id}/comments` | `{ comments: [Comment] }`, oldest first |
| `POST /tasks/{id}/comments` | `{ id?, body, kind?, author? }` → 201 `Comment` |
| `PATCH /tasks/{id}/comments/{commentId}` | `{ body }`, with `If-Match` |
| `DELETE /tasks/{id}/comments/{commentId}` | 204 |
| `GET /tasks/{id}/subtasks` | `{ subtasks: [Subtask] }`, in order |
| `POST /tasks/{id}/subtasks` | `{ id?, text, order? }` → 201 `Subtask` |
| `PATCH /tasks/{id}/subtasks/{subtaskId}` | `{ text?, done?, order? }`, with `If-Match` |
| `DELETE /tasks/{id}/subtasks/{subtaskId}` | 204 |

- `Comment` is `{ id, taskId, author, name, body, kind, at, seq }`. `author` is `person`, `session` or `machine`. `kind` is `note`, `summary`, `question`, `answer` or `status`.
- `Subtask` is `{ id, taskId, text, done, order, seq }`.
- Both are entities of the stream.

## Idempotency and client ids

- One table holds the keys: `idempotency_keys (key, route, request_hash, status, response, at)`. `(route, key)` is unique. A row lives 30 days.
- The table below says which routes take `Idempotency-Key`, 1 to 200 characters.
- Proposals and the notch's `Outbox` use the same keys. A session report carries its key as `reportKey`.
- The same key and body answers what the first request answered. The same key with another body is 409 `idempotency_conflict`.
- The hash covers every field sent. Today `orderHash` (`pipeline.ts`) hashes a fixed list, so a new field would not conflict. On `POST /tasks` alone, `start` stays out of the hash and defaults stay filled in, because existing retries rely on both.
- A request that sends writes its row before it sends. If the backend stops between the two, a retry answers 409 `idempotency_pending`. It never sends a second time by itself. The client shows it, and a person decides.
- The keys of `tasks.idempotency_key` stay readable.
- A client `id` that is in `tasks` or in `task_tombstones` answers 409 `id_taken`. The key is looked at first, so a retry of the same request still answers the task.
- `task_tombstones.id` is the primary key, so a reused id would make its second delete fail. A tombstone lives 30 days, as a key does.

| Key | Routes |
|---|---|
| Required (new) | `POST /tasks/{id}/comments`, `POST /tasks/{id}/subtasks`, `POST /planner/{entity}`, `POST /jobs`, the GitHub PR comment, thread reply and check re-run, and each new Jira or Slack route that creates or sends (B5, B6) |
| Optional (exist today) | `POST /tasks`, `POST /backlog`, `POST /slack/items/{id}/reply`, `POST /slack/items/{id}/task`, `POST /slack/watches`, `POST /tasks/{id}/jira/create`, `POST /tasks/{id}/questions/post`, `POST /tasks/{id}/findings`, `POST /tickets/{key}/card`, `POST /github/pr`, `POST /github/prs/{owner}/{name}/{number}/actions` |
| In the body | `POST /tasks/batch` (`idempotencyKey` of a row), `PATCH /tasks/{id}/session` (`reportKey`) |
| None | `POST /tasks/{id}/session` and `handoff` (`sessionId` decides), `POST /tasks/{id}/move` and `decision` (`gate` and `If-Match` decide), `POST /settings/credentials` (`identity_taken` decides, and the table keeps no hash of a secret) |

### `POST /tasks/batch`

The body is `{ tickets: [{ ref, id, idempotencyKey, …, dependsOnRefs?, start? }] }`, with 50 rows at most. The answer is 201:

```json
{ "tickets": [
  { "ref": "a", "id": "…", "number": 14, "created": true, "start": { "ok": true, "state": "triage" } },
  { "ref": "b", "id": "…", "number": 15, "created": true, "start": { "ok": false, "error": "no_checkout", "message": "…" } } ] }
```

- The batch takes no `Idempotency-Key` header. Each row has its own `idempotencyKey`, in the scope of `POST /tasks`. So the same row alone on `POST /tasks` answers the same ticket.
- `ref`, `start` and `dependsOnRefs` stay out of the hash.
- The create is one transaction: all rows or none.
- A row whose key and body already made a ticket answers it with `created: false`. Its references are not resolved again. A conflict in one row refuses the batch, and `message` names its `ref`.
- A reference names a `ref` of the body, else a ticket made before under that value as its key. A client that uses a row's key as its `ref` can drop a row that was created. Any other reference is 400 `unknown_ref`.
- The references become the `dependsOn` of the new card.
- A retry of the same batch is safe. A retry with fewer rows is safe as well.
- Starts run after the commit, one for each row. `start` is null for a row that did not ask. Else it is `{ ok: true, state }` or `{ ok: false, error, message }`.
- A row that is past `draft` answers `ok: true`, with its state. A start that stops at a gate is `ok: true`. So is one that waits for a dependency: its state is `draft`, and it starts by itself later.
- A row whose repository has no checkout answers `no_checkout`.

## Sessions

`tasks.execution` is `pipeline` or `session`. `tasks.session` is null or:

```json
{ "sessionId": "uuid", "agent": "claude-code", "client": "luna-notch", "stage": "Build", "status": "working", "summary": null,
  "pr": { "repo": "github.com/acme/app", "number": 12, "state": "open" }, "checks": null, "costUsd": 1.2, "takenAt": "…", "reportedAt": "…" }
```

- It never carries a path.
- `agent` is `claude-code`, `codex` or `apple`. `stage` is `Plan`, `Build`, `Verify`, `Evidence` or `Ship`. `status` is `working`, `waiting`, `done` or `failed`.
- `checks` is `{ state, passed, total }`. `costUsd` is the total so far, not a difference.

### Routes

| Route | Body | Answers |
|---|---|---|
| `POST /tasks/{id}/session` | `{ sessionId, agent, client }` | 201, the `Task`. The same `sessionId` again: 200, the `Task`. Another session holds it: 409 `session_held`. Wrong state: 409 `invalid_transition` |
| `PATCH /tasks/{id}/session` | `{ sessionId, stage?, status?, summary?, pr?, checks?, costUsd?, reportKey }` | 200, the `Task`. A wrong id, or no session: 409 `session_mismatch`. A `reportKey` seen before: 200 and no change |
| `DELETE /tasks/{id}/session` | `{ sessionId }`, or `{ force: true }` from a person's click | 204. A wrong id: 409 `session_mismatch` |
| `POST /tasks/{id}/handoff` | `{ sessionId }` or `{ force: true }`, and `branch?`, `note?` | 200, the `Task`. A wrong id: 409 `session_mismatch` |

- The notch sends its local session UUID as `sessionId`.
- The server cannot see a click. The notch's executor sends `force` only from one, and no session holds the machine token.
- A late report of a session that ended answers 409 `session_mismatch`. The outbox drops it and says so.

### From and to

| Event | From | To | Notes |
|---|---|---|---|
| take | `draft`, route `feature`, not queued | `in_session` | any other state: 409 `invalid_transition` |
| report | `in_session` | `in_session` | the column follows `stage` |
| release | `in_session` | `draft` | `execution` is `pipeline` again |
| force release | `in_session` | `draft` | from a person's click |
| takeover of a dead session | `in_session` | `in_session` | a force release, then a take by the new session. Nothing expires by a clock |
| hand-off | `in_session` | `draft`, then `start` | one transaction. It enters where `start` enters. `branch` and `note` reach the first stage as context only |
| `pr_opened` | `in_session` | `in_session` | by a report with `pr`. The backend reads that PR from then on |
| `pr_merged` | `in_session` | `closed` | the backend saw the merge on GitHub, not the session's word |
| PR closed, not merged | `in_session` | `in_session` | `pr.state` says it |
| finish | `in_session` | `closed` | a person's move to Done. `status: "done"` alone closes nothing |
| `start` | `in_session` | none | 409 `local_session` |
| archive, delete, merge into another | `in_session` | none | 409 `local_session`: end the session first |
| another ticket merged into it | `in_session` | `in_session` | allowed, as into any open ticket |
| abort, resume, decision, answers, rewatch | `in_session` | none | 409 `invalid_transition` |
| restart of the backend | `in_session` | `in_session` | `recover()` does not look at it |

- A take clears `startWhenReady` of the card. Else a release to `draft` could start a ticket that waits for a dependency, with no click.
- A session ticket has no plan and no groups here. After a hand-off it goes through the stages as any ticket does, and Build may use parallel writers.
- The writers start from the tip of the card's own branch. The session's `branch` is context, so the machine neither locks nor picks it.
- A session on one ticket and a pipeline on another of the same repository work in separate folders. The machine does not know the session's files.
- The event `merged` of `apps/machine/src/domain/transition.ts` is the merge of a duplicate, not of a PR. The session's endings are new events. Today `archive` and `merged` apply from any state that has not ended, so both gain the refusal.
- A merge of a ticket into another is refused already: `in_session` is not in `BEFORE_BUILD` (`pipeline.ts`).

### Where `in_session` shows

`in_session` is in none of `RUNNING`, `RUN_OR_GATE`, `WAITING_ON_USER` and `TERMINAL`. It is never `implementing`, because `recover()` aborts and escalates a running state with no container and no place in the queue. Host pollers (`ci_watch`, `awaiting_ship`, `shipping`) are the exception there: they run again.

| List, figure or special case | Behaviour | Code |
|---|---|---|
| Column | from `session.stage`; Build without one | `columnOf`, `COLUMN_OF` |
| `waitingOnYou`, `running`, `queued` | false | `serialize.ts` |
| Stage slots, caps per repository and per stage | takes none | `repoAtCap`, `claimNextQueuedTask` |
| Run slots | takes none. They are leases of stage containers and of the machine's own checks | `application/run-slots.ts` |
| Parallel writers, step groups, the slice ledger | none. They belong to `implementing` | `stages/parallel-build.ts`, `domain/step-groups.ts` |
| Automatic answers of an escalated gate | none: it is never escalated | `domain/gate-auto.ts` |
| `/floor` | its own list, `sessions` | B7 |
| `/inbox` | in no split; the notch adds its own sessions | `apps/board/src/inbox.rs` |
| Digest | only once it ended, under Closed | `apps/board/src/digest.rs` |
| Notices | none while it is held | `apps/board/src/notify.rs` |
| Stale | never | `look_at` |
| TUI look | Working, as `look_at` falls through; nothing changes there | `apps/board/src/model.rs` |
| Metrics, open | counted, and a new `inSession` figure makes the parts add up | `metrics-query.ts` |
| Metrics, stages and first pass | none: it has no stage run | `metrics-query.ts` |
| SLA gate and stage clocks | none | `domain/sla.ts` |
| SLA cycle clock and Jira due date | run, as for any open ticket. Only `pr_watch` is excepted from the cycle clock | `domain/sla.ts` |
| Archive by a clock | never | `AUTO_ARCHIVE_GATES` |
| PR busy | not busy. The notch adds its own session's busy | `busy` in `pull-request.ts`, `pulls.ts`, `pr-tasks.ts` |
| The task on a PR row | never the first choice, as `pr_watch` | `findTask` in `main.ts` |
| Jira transition | `luna.yaml` `jira.on.in_session`, as for any state; no default | `jira-sync.ts` |
| Jira "picked up" comment | none; that is for `start` | `jira-sync.ts` |
| Foreman | an open ticket with no action | `domain/foreman.ts` |
| Duplicate check, card search | a candidate, as any open ticket | `intake-dedup.ts`, `card-search.ts` |
| Sweeps and worktrees | nothing to sweep: `worktreePath` is null | `sweep.ts` |
| PATCH of text, plan fields, stages, Jira link | allowed | |
| Budgets | it never holds for one. Its ceiling can be set and applies after a hand-off; see Frozen later for its cost | `holdForBudget`, `setBudget` |
| Drafts that start by themselves | not while it is held: `releaseHeld` starts drafts only | `pipeline.ts` |

## The stream

### One cursor

- `changes.seq` comes from `task_seq`, under the same advisory lock as the `tasks_seq` trigger. One cursor covers tickets and planner entities.
- `changes` holds one row for each entity: `(seq, entity, id, op, at)`. A delete leaves its row for 30 days.
- The replay merges `tasks`, `task_tombstones` and `changes` in `seq` order, in one snapshot.
- `source=` and `names=` filter task messages only. Entity messages pass, as all messages that are not about one task do today.

### Instance and reset

- `instanceId` is in Postgres, beside the sequence: `stream_state (instance_id, pruned_seq)`. A wiped database gives a new one. `/health` shows it.
- The prune of tombstones and `changes` writes the highest `seq` it removed to `pruned_seq`, in the same transaction. Nothing records it today.
- The last `seq` is the greatest of `tasks`, `task_tombstones`, `changes` and `pruned_seq`. Today `lastSeq` reads the first two, so a prune of the newest tombstone would lower it.
- `reset` is sent when `since` is below `pruned_seq`, or above the last `seq`. `reset.seq` is the last `seq`.
- It comes before `ready`, in place of the replay. The client reads everything again and continues from `reset.seq`, so a second `reset` does not follow.
- The client sends its own cursor. It never caps it by the newest `seq` of a list.
- A client that sees another `instanceId` drops its cursor before it connects. That replaces the cap. `min` in N1b's `TaskBook.swift` changes in N1c.

### A full read

1. The client reads `GET /tasks` and `GET /planner/{entity}` for each entity of the stream.
2. It connects with `/events?since=`, with the lowest `seq` that those answers returned. After a `reset` it uses `reset.seq`.

- The `seq` of a list is the last `seq` in the snapshot that the list was read in, not the newest of its rows. `GET /tasks` keeps its array and returns it in the header `X-Luna-Seq`.
- A list that returned the newest `seq` of its rows could be below `pruned_seq`, and the stream would reset again.

### Same-`seq` refreshes

- A `task.updated` whose `seq` did not move is not sent to a stream with `since`. Two cases exist today.
- **A partial approval** gets a `seq` from B1 on, because the open gate changed.
- **An SLA flip** gets none. It follows from `dueAt`, and the client computes it. This is stated, not a gap.

### Messages

| Message | Status |
|---|---|
| `task.updated`, `task.deleted`, `ready`, `ping` | kept |
| `task.event`, `task.metrics`, `task.shipped`, `budget.alert` | kept; `budget.alert` gains the scope `project` |
| `github.prs`, `github.prs.all`, `github.activity` | kept, whole snapshots; the Swift client reads them |
| `slack.items` | kept until B8, with the items of every workspace; the notch reads `slack.changed` |
| `stage.started` | replaced by `run.started`; sent beside it until B8. It carries `cwd` and a container name |
| `task.closed` | replaced by `task.updated` and `run.ended`; sent beside them until B8 |

New, with a `seq`. The two `entity` messages are replayed:

| Message | Payload |
|---|---|
| `entity.updated` | `{ type, entity, id, seq, value }` |
| `entity.deleted` | `{ type, entity, id, seq }` |
| `reset` | `{ type, seq, reason: "pruned" \| "ahead" }` |

`entity` is `project`, `label`, `template`, `recurrence`, `view`, `day`, `focus`, `recipe`, `comment` or `subtask`.

New, live only:

| Message | Payload |
|---|---|
| `run.started` | `{ type, taskId, runId, stage, attempt, engine, startedAt }` |
| `run.ended` | `{ type, taskId, runId, stage, status, outcome, endedAt }` |
| `inbox.changed`, `notices.changed`, `floor.changed` | `{ type }` |
| `jira.changed` | `{ type, site }` |
| `slack.changed` | `{ type, workspace }` |
| `backlog.changed`, `tickets.changed`, `compliance.changed`, `economy.changed`, `repos.changed` | `{ type }` |
| `settings.changed` | `{ type, area, rev }` |
| `credentials.changed` | `{ type, id }` |
| `budgets.changed` | `{ type, scope, id }` |
| `job.changed` | `{ type, id, state }` |

A `*.changed` is an invalidation. The client reads the list again.

`run.*` is about stage runs. A parallel writer is a sub-run of one (`<runId>-writer-<step>`), as the parity run is. Writers show as `task.event` rows (`build.phase`, `build.writer`), as today.

## Settings and credentials

### Areas

- The areas are `github`, `jira`, `slack`, `tickets`, `planner`, `budgets` and `inbox`.
- `GET /settings/{area}` answers `{ area, rev, enabled, values }`. `rev` is an integer.
- B1 freezes this envelope only. The `values` of each area are under Frozen later.
- `PATCH /settings/{area}` takes a part of `values`, or `enabled`, with `If-Match: <rev>`. A stale one answers 409 `stale_rev`, with `current`.
- No area holds a host that a credential is sent to. So a PATCH cannot point a stored secret elsewhere.

### `enabled`, and never two writers

- A domain's loops and automatic writes run only while `settings/{area}.enabled`. The notch turns it on in the step that turns its own loops off. A failure of either leaves both off.
- On an install whose loops ran before B1 (a credential from the environment or a legacy file), the first boot sets `enabled: true`. The TUI keeps working. On any other install it is false.
- `tickets` gates `JiraSync` and the GitHub writes about tickets, except old `notch` rows, which get no Jira write. `jira` gates the Jira watch and the intake. `slack` gates the poller, the socket, the digest and the replies. `github` gates the PR loops.
- In the notch, `JiraSync`, `GitHubBoardSync`, `AutoApproval` and the Jira import stop with the tickets flag. The backend's intake is then the only one. The Jira poller stops with the Jira flag.
- A write from a person's click does not need `enabled`. The notch sends none while its own client is on.

### Credentials

| Route | Body and answer |
|---|---|
| `GET /settings/credentials` | `{ credentials: [{ id, kind, set, last4, source, host, identity, scopes, updatedAt, problem }] }` |
| `POST /settings/credentials` | a body of the kind below → 201, the same shape. The server mints `id` |
| `PUT /settings/credentials/{id}` | the same body, to replace the secret |
| `DELETE /settings/credentials/{id}` | 204 |
| `POST /settings/credentials/{id}/test` | see the table of answers |

| Kind | Body | `identity` |
|---|---|---|
| `github` | `{ kind, host, token }` | `{ id, login }` |
| `jira` | `{ kind, site, email, token, expiresAt?, cloudId? }` | `{ site, accountId, displayName, timeZone }` |
| `slack` | `{ kind, userToken, appToken?, botToken? }` | `{ teamId, teamName, userId, userName }` |

| Answer of a test | When |
|---|---|
| 200 `{ ok: true, identity, scopes, expiresAt }` | the service took it |
| 200 `{ ok: false, error, message }` | the service refused it or was not reached; `error` is a `problem` code |
| 409 `identity_taken` | another credential of the kind has this identity. `message` names it, and `identity` stays null |
| 409 `no_secret` | nothing is stored under the id |
| 404 | no such id |

- `id` is minted by the server and means nothing. `identity` is null until a test or a first call fills it.
- A site is named by its address, and a workspace by its team id. Each comes from the credential's `identity`, not from the client.
- `source` is `store`, `env` or `file`. A credential from the environment has a fixed id: `env-github`, `env-jira` or `env-slack`. One from a file has `file-github`, `file-jira` or `file-slack`.
- The config reads these three kinds from the environment alone today. So no `file` credential exists until one is added.
- A PUT on a fixed id stores the credential and keeps that id. Its `source` becomes `store`.
- `scopes` is a list of strings for GitHub and Slack. It is null for Jira and before a test.
- `problem` is null or `{ code, message }`. `code` is `unauthorized`, `expired`, `missing_scope`, `unreachable`, `rate_limited` or `identity_taken`.
- No response contains a secret. `last4` is null for a secret under 16 characters.
- The precedence is the store, then the environment, then the legacy file.
- A DELETE leaves a tombstone. The environment or a file never takes the place of a deleted credential.
- A new value takes effect without a restart. The redactor learns it at once. `machineSecrets` reads the config today.
- Each file has mode 0600. The store writes a temporary file and renames it. `fileTokenStore` (`apps/machine/src/adapters/mcp/tokens.ts`) is the pattern.

### Where the store is

- Under compose the store is in a Docker named volume, `credentials`, mounted only into the `machine` container. It is not a folder of the user's home.
- `MACHINE_CREDENTIALS_DIR` names the folder inside the container. Compose sets it to the mount.
- Under `pnpm dev` the machine runs on the host. The store is then `$MACHINE_STATE_DIR/credentials`, with files of mode 0600 that the same user can read.
- The two stores are separate. A credential entered in one is not in the other.
- No stage, check or proxy container mounts the volume.
- A session cannot read the volume as a file of the host. A process with Docker access still can, through `docker exec`, `docker cp` or a container that mounts it.
- `make down` and `pnpm stop` run `docker compose --profile observe down`, which keeps named volumes. Nothing in the repository may run it with `-v`.
- The sweeps work under `$MACHINE_STATE_DIR` and never touch the store. Under `pnpm dev` no sweep removes `credentials`.
- Nothing migrates. Credentials in the environment and in legacy files stay where they are and are read as before, until a person stores new ones.
- The API token (`MACHINE_API_TOKEN`, or `~/.config/hardness/machine-api-token`) stays where it is.
- The MCP tokens (`$MACHINE_STATE_DIR/mcp`) stay where they are.

### A credential is bound to its host

- `host` is fixed by the kind: `github.com`, the Jira site, `slack.com`. A `github` credential with another host answers 400 `unsupported_host`. A PUT that changes it, with no new secret, clears the secret.
- Test and loops send the secret only to that host, over https.
- A request with a secret never follows a redirect. The Jira and Slack adapters use plain `fetch`, which follows them today.
- A kind has a short list of its own extra hosts: `api.github.com` for github.com, `api.atlassian.com` for a Jira token with `cloudId`, and Slack's files and socket hosts.
- `/settings/credentials*` answers 401 `token_required` when no machine token is configured. On loopback a backend can run with none today (`access.ts`).

## GitHub with several accounts

`RoutedGitHub` takes the account of a call in this order: the one picked for the repository, the default of its owner, the only account. Otherwise the answer is 409 `no_account`. A write never falls back.

| Route | Body and answer |
|---|---|
| `GET /github/accounts` | `{ accounts: [{ id, host, login, polledAt, error }], owners, repos }` |
| `PUT /github/accounts/owners/{host}/{owner}` | `{ account: id \| null }` |
| `PUT /github/accounts/repos/{host}/{owner}/{name}` | `{ account: id \| null }` |
| `POST /github/prs/{owner}/{name}/{number}/comments` | `{ body }` → 201 `{ id, url }` |
| `POST /github/prs/{owner}/{name}/{number}/threads/{threadId}/replies` | `{ body }` → 201 `{ id, url }` |
| `POST /github/prs/{owner}/{name}/{number}/threads/{threadId}/resolve` | `{ resolved: true }` → 200 |
| `POST /github/prs/{owner}/{name}/{number}/checks/rerun` | `{ runIds? }`, all failed runs without it → 202 `{ rerun: [runId] }` |
| `GET /github/prs/{owner}/{name}/{number}/files/patch?path=` | `{ path, previousPath, patch, truncated }` |
| `POST /github/pr` | new form: `{ repo, branch, title, body?, base?, draft? }` |
| `POST /github/clone` | new form: `{ repo }` |

- A PR gains `account`, the credential id that reads it. `mine` and `reviewRequested` are that account's.
- A repository with no account chosen, where several see it, has `account: null`. Then `mine` and `reviewRequested` are true when one of the accounts says so. Its actions are off, with the reason.
- `PrSnapshot` gains `accounts: [{ id, error, polledAt }]`. One account that fails does not blank the others. `error` and `polledAt` stay, for the TUI.
- The new form of `POST /github/pr` pushes nothing. It opens a PR for a branch that is already on the host. A branch that is only in a local worktree is pushed by its session first. With no such branch the answer is 409 `no_branch`. The form with `path` pushes, as today, until B8.
- The new form of `POST /github/clone` clones under the folder the backend sees, by the repository's name.

## Jira sites and Slack workspaces

- Several of each are configured at once. Each has its own credential, poller, cursor, identity, backoff and error.
- A ticket's Jira link carries `site`. A Slack item, watch, draft and source carries `workspace`.
- An id includes the site or the workspace. `PLAT-123` can exist on two sites, and a channel id does not name a workspace.
- A write goes to the one it names. The rule for old forms is under Compatibility.
- A bare Jira key in a ticket's text links nothing when several sites are configured, until a person or a full address names one.
- One that fails does not blank the others. Its items stay as last read. `error` and `polledAt` are per site and per workspace.
- Rows from before take the one that was configured. A Jira link's `url` already holds its site.
- Automatic sends name theirs in the settings. `settings/slack` holds the workspace and channel of the status report, the digest, the incident channel and the bot's threads. `settings/jira` holds the site of incident searches and of action items.
- `settings/jira.repos` maps a `host/owner/name` to `{ site, project }`. The `jira` block of `luna.yaml` keeps its project and intake query and names no site.

What holds one client or one identity today:

| Code | What it holds |
|---|---|
| `main.ts` | one `jiraApi`, one `slackApi`, one `SlackSender`, one `SocketMode`, one `JiraTasks`, `JiraSync`, `JiraWatch` and `JiraIntake` |
| `adapters/jira/rest.ts`, `adapters/slack/web-api.ts` | one site or token per client, so a client per site or workspace fits; the user and channel caches live inside the client |
| `application/pipeline.ts` | one `jiraSite`, which `detectJira` uses for a key in the text |
| `application/jira-tasks.ts` | one `site`, one client, one `TokenExpiry`; `JiraStatus` has one `site` and one `error` |
| `application/jira-watch.ts` | one time zone and one auth warning. A refused token or a rate limit ends the whole pass |
| `application/jira-intake.ts` | one `me`; `answered` is keyed by issue key. A refused token ends the pass for every repository |
| `application/jira-sync.ts`, `jira-actions.ts`, `incidents.ts`, and `JiraTickets` in `main.ts` | one client |
| `findTaskByJiraKey` (`adapters/persistence/task-store.ts`) | matches a key alone, and `already_linked_elsewhere` rests on it |
| `JiraLink`, the `jira` and `slack` sources (`packages/contracts`) | no site, no workspace |
| `tickets` table | `key` is the primary key |
| `application/slack-inbox.ts` | one `me`, `sinceTs`, backoff and error; `cursors`, `sweptAt` and `dirty` are keyed by channel id |
| `SlackSnapshot` (`packages/contracts/src/slack.ts`) | one `me`, one `error`, one `socket` |
| `slack-store.ts` | `slack_items.id` is `<channel>:<ts>`. `latestTs` is the newest of all items. `slack_watches` is unique by kind and value |
| `application/slack-send.ts` | one port for each write |
| `application/threads.ts`, `channel-claims.ts`, `status-report.ts` | channels by id alone; one bot token and channel |

After a restart `slack-inbox.ts` starts from `latestTs`. With one shared value, a workspace that was failing would skip the messages it missed. So each workspace keeps its own cursor.

## The planner

| Entity | Fields, beside `id` and `seq` |
|---|---|
| `project` | `name`, `prefix`, `hue`, `repo`, `recipeId`, `archived`, `budgetUsd` (a calendar month; read-only here) |
| `label` | `name`, `hue`, `excludedFromCapacity` |
| `template` | `title`, `brief`, `estimateMinutes`, `manualPriority`, `labels`, `subtasks`, `projectId` |
| `recurrence` | `rule`, `startDay`, `atMinute`, `templateId`, `stoppedAfter` |
| `view` | `name`, `filter`, `options` |
| `day` | `plannedAt`, `shutDownAt`; `id` is `yyyy-MM-dd` |
| `focus` | `taskId`, `day`, `seconds`, `at`; append only |
| `recipe` | `name`, `agent`, `needsPlugin`, `start`, `reply`, `phases`, `doneWhen`, `model`, `mode` |

| Route | Does |
|---|---|
| `GET /planner/{entity}` | `{ items, seq }`. `comment` and `subtask` are entities here as well, and take `?taskId=` |
| `POST /planner/{entity}` | 201, the item. A client `id` is allowed, and `Idempotency-Key` is required. Not for `comment` and `subtask` |
| `PATCH /planner/{entity}/{id}` | the fields given, with `If-Match` per field. Not for `comment` and `subtask` |
| `DELETE /planner/{entity}/{id}` | 204, and `entity.deleted`. Not for `comment` and `subtask` |

- A comment or a subtask is written under its ticket. Only its read is here.

- A timebox is `day`, `startMinute` and `estimateMinutes` of a ticket. It is not an entity.
- Rituals are the `day` record and the hours in `settings/planner`.
- A label or a project that a ticket names is removed from it in the same transaction as its delete. The ticket's number stays.
- `rule` of a recurrence is `{ kind: "daily" | "weekdays" | "weekly" | "everyNDays" | "monthly", days?, n?, day? }`.
- `filter` and `options` of a view are JSON that the server stores and does not read.
- `recipe` fields follow `luna-harness.json` of the notch's `docs/HARNESS.md`. In a pipeline run a recipe starts no CLI and adds no runtime. Its text reaches a pack as `StageInput`, and an engine it names must be in the pack's `allowed` list.

## Budgets

### A ticket's ceiling

The ceiling of a ticket is RFC 0014's (the [parallel build](./0014-parallel-build.md)). This contract adds no second writer for it.

- `POST /tasks/{id}/budget` sets it: `{ exempt }`, or `{ ceilingUsd }`, where null takes the card's own away (`BudgetInput` in `packages/contracts/src/gates.ts`).
- The machine's ceiling (`MACHINE_TASK_BUDGET_USD`) applies to a card with neither.
- `Task.budget` is `{ ceilingUsd, exempt, grantedUsd }`, the ceiling in force. `ceilingUsd` is null when nothing limits the card.
- A card over its ceiling stops between stages and escalates (`over_budget`). Its gate carries `taskCeiling: { spentUsd, ceilingUsd }`.
- An approve at that gate grants one more ceiling's worth: the card's own, else the machine's. The held stage then runs. An exempt card gets no grant and goes on.
- `POST /tasks/{id}/budget` does not open the gate. A card that waits there stays until a person approves, and that approve grants one more as well.
- The approve is an ordinary decision, with `gate`. The machine never answers that gate by itself (`domain/gate-auto.ts`).
- A person's click sets the ceiling and approves. No session tool does either.
- `POST /tasks/{id}/budget` re-stamps `seq` and publishes no task today. B1's rule (a committed change publishes) covers it.

### Projects and days

- `GET /budgets` answers `{ budgets: [{ scope, id, limitUsd, spentUsd, window, rev }] }`. `scope` is `ticket`, `project`, `day` or `repo`. `id` is a task id, a project id, `today` or a repository.
- A `ticket` row is a view: `limitUsd` is `Task.budget.ceilingUsd`, and `spentUsd` the sum of its stage runs. It has `exempt` and `grantedUsd` too, and `rev` is null. It is there for each open ticket with a ceiling in force or an exemption.
- A `repo` row is a view of `monthly_budget_usd` of `luna.yaml`.
- `PUT /budgets/{scope}/{id}` takes `{ limitUsd: number | null }`, with `If-Match: <rev>`. `scope` is `project` or `day`. Any other is 400.
- This route is the only writer of a project's budget, and a PATCH of `project` with `budgetUsd` answers 400.
- `POST /budgets/{scope}/{id}/raise` takes `{ limitUsd }` and answers `{ budget }`, for the same two scopes. `limitUsd` must be above the spend, else 409 `limit_too_low`.
- A raise sets the limit, and the queue continues. Only a person's click raises.
- The day's ceiling comes from the environment today (`MACHINE_DAILY_BUDGET_USD`). A stored limit wins over it.
- A ticket held by a project, a day or a repository waits in the queue with its state kept, as `heldForDay` and `heldForRepoMonth` do. There is no new state.

### `task.hold`

- `task.hold` is `{ kind: "budget", scope, spentUsd, limitUsd }` or null. The client shows a ticket with it as paused for a budget.
- For `scope: "ticket"` it is read from `taskCeiling` of the open gate. For the others it is the hold that keeps the ticket in the queue.
- The budget of Build, of the design agents and of an engine are other things, and `hold` does not show them.

## Inbox, digest and notices

| Route | Answer |
|---|---|
| `GET /inbox?split=` | `{ items: [{ taskId, split, since, actions }], counts, seq }`. `split` is `approve`, `review`, `failed`, `stale` or `all` |
| `POST /inbox/approve-all` | `{ split, gates: [{ taskId, gate }] }` → `{ results: [{ taskId, ok, error?, message? }] }` |
| `GET /digest?since=` | `{ since, groups: [{ group, taskIds }] }`. `group` is `shipped`, `escalated`, `needs_you` or `closed` |
| `POST /digest/seen` | `{ at }` → 204 |
| `GET /notices?since=` | `{ notices: [{ id, kind, ref: { entity, id }, at, seenAt }] }` |
| `POST /notices/seen` | `{ ids }` → 204 |

- The splits, groups and order are the Rust board's (`inbox.rs`, `digest.rs`). Its tests are ported as fixtures.
- A notice stores ids and a kind, never a title or a text. The client builds the sentence from the item.
- `kind` is `needs_you`, `escalated`, `paused`, `gate_overdue`, `stage_overdue`, `jira_moved`, `pr` or `slack`.
- A notice is unique by kind, reference and the moment the item entered that condition. So it is made once.

## Jobs

- `POST /jobs` takes `{ kind, input }` and answers 202 with the job. `GET /jobs/{id}` reads it, and `GET /jobs` lists the last day. `DELETE /jobs/{id}` asks it to stop.
- A job is `{ id, kind, state, startedAt, finishedAt, error, result }`. `state` is `queued`, `running`, `done`, `failed` or `cancelled`.
- `kind` is `release_notes`, `change_evidence`, `status_report`, `access_review`, `design_spec`, `design_audit` or `economy_import`.
- `input` is the body of the synchronous route of the same name, with `repo` in place of a path. `result` is that route's answer.
- The synchronous routes stay beside the jobs until B8. `POST /repos/config/prove` already answers 202 and stays as it is.

## Logs and artifacts

- `runId` is a stage run, or a sub-run of one whose stage run belongs to the task.
- `GET /tasks/{id}/runs/{runId}/log?from=&limit=` answers `{ lines: [{ n, at, text }], next }`. `next` is null at the end of a run that ended.
- `GET /tasks/{id}/runs/{runId}/log/stream` is an event stream. Each `line` event has `id: <n>` and the same shape. It resumes after `Last-Event-ID`. An `end` event closes it.
- Each line passes the redactor before it leaves.
- `GET /tasks/{id}/artifacts/{artifactId}` sends the bytes. It supports Range.
- It answers with `nosniff`, `Content-Disposition: attachment` and a `Content-Security-Policy` of `sandbox; default-src 'none'`. It has the same origin as `/docs`, whose page keeps the token (`persistAuthorization`).
- The path of an artifact comes from its row and must be inside the run's output folder after links are resolved.
- On the wire an artifact has `name` and `href`. `href` is relative to the backend's address and needs the bearer token. `path` stays beside them until B8, because the Rust `Artifact` requires it.

## Capabilities and health

- `GET /capabilities` answers `{ version, areas: [{ id, enabled, sites?, workspaces?, accounts? }] }`.
- `GET /health` gains `instanceId` and `version`. Today it answers `ok`, `problems`, `slots` (the stage pool), the policy, `tracing` and `reposDir`.

## Fixtures

The fixtures of the Swift package are captured from a running backend PR, before its notch PR starts.

## Frozen later

Not decided here. Each PR freezes its row before the notch PR named starts.

| Item | Frozen by | Before |
|---|---|---|
| An Evidence comment by an account that the repository no longer uses | B2 | N2 |
| How a pasted-token account works in a local session | B2 | N2 |
| The window of the day budget: the trailing 24 hours (backend) or the calendar day (notch) | B3 | N3 |
| Whether `session.costUsd` counts toward the budgets | B3 | N3 |
| Which recipe fields a pipeline run reads. `agent`, `needsPlugin` and `mode` belong to a CLI | B3 | N3 |
| Project settings that change the pipeline (stages skipped, plan approval by a clock) | B3 | N3 |
| The bodies of issue list, detail, comment, transition, import and mapping | B5 | N6 |
| The bodies of thread read, rules and VIPs | B6 | N7 |
| Whether the 30 days cover a ticket made from a Slack message | B6 | N7 |
| Whether a removed workspace's text is cleared at once | B6 | N7 |
| The body of `/floor`. It shows the stage pool (`slots`) and the run slots (`runSlots`, held and waiting) apart. No route shows the run slots today | B7 | N8 |
| `values` of the `github` area | B2 | N2 |
| `values` of the `tickets`, `planner` and `budgets` areas | B3 | N3 |
| `values` of the `inbox` area | B4 | N5 |
| `values` of the `jira` area, with the names under Jira sites as its start | B5 | N6 |
| `values` of the `slack` area, with the names under Slack workspaces as its start | B6 | N7 |
| Where the API token is kept. Until then it stays where it is | open | B1 merges |
| That no clock answers a ticket with `by: "session"` (the default) | the user confirms | N3 |
