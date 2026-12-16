# Branch `feat/session-docs`

The session window's **Docs**: the Markdown and text files Claude writes in a session (plans, notes, task lists), read inside Luna, commented on, and sent back, with a plan waiting on you handled as a plan, not a generic approval.

26 files, about +1,900 / −60, four commits on top of `main`. The only docs touched are `CLAUDE.md` (map and board rules) and `docs/notch/AGENTS.md`.

## Why

Claude Code writes plans (`ExitPlanMode`), notes and task lists as it works. Until now Luna showed them only as a generic "approve this" card or as a diff in Changes. This branch makes them first-class: you read the plan, pin comments to it, answer it, and read the next version Claude writes.

## What it adds

### 1. The session's docs (pure models)
- `Models/SessionDocs.swift`: reads the session's tool calls (Write, Edit, `ExitPlanMode`, `TodoWrite`) and builds a list of docs. Each write is a **version**. Docs are tagged PLAN, NOTES, EDITED (also in Changes) or TASKS. No file is watched.
- `Services/Agents/AgentEvent.swift`: `DocWrite` records what a write carried (whole text, edit strings, plan, tasks) so versions can be rebuilt. A version that can't be rebuilt (an Edit whose old text isn't found, Codex file changes) is read from disk once, when shown.
- `Models/DocBlocks.swift`: a doc as blocks. A comment pins to a block ("Step 4" for a plan step, otherwise the heading path), never a line, so it still points right after a rewrite. It also works out what moved between versions.

### 2. The inspector's Docs tab
- `Views/Agents/InspectorDocs.swift` (`DocsTab`, `DocReader`, `ReviewFoot`, `PlanAnswer`): a doc reads Rendered or Source. Show changes strikes and adds words between versions.
- Comments join the one existing `ReviewTray` alongside the diff's (`ReviewComment.doc`). They stay in memory and are never written into the file.
- Once comments are sent, a later version marks each one **Addressed** (its block changed), **Outdated** (its block is gone) or **Sent**.

### 3. A plan waiting on you
- `ExitPlanMode` becomes `AgentApproval.Kind.plan` carrying its Markdown (`ApprovalInfo.plan`, `HookServer.planText`).
- The thread shows a `PlanCard` (Open in Docs, Approve and build). The header and sidebar say "Plan ready".
- Every answer goes through the one decision path, `HookServer.decide`, which now takes an optional `message`:

| Answer | Effect |
|---|---|
| Approve and build | Allows the plan. The session leaves plan mode (`HeldRequests.approvedPlans`), so the next turn builds. |
| Send review · keep planning | Denies it, with the review as the deny's words. Claude stays in plan mode and rewrites the plan as the next version. |
| Approve with comments | Allows it and steers the review in as build notes. |

### 4. Tests
`SessionDocsTests`, `PlanApprovalTests`, `InspectorDocsTests`, and a `DocsSnapshot` that renders the Docs tray to compare with the study. Existing `ClaudeStream` and `SessionPullRequest` tests were adjusted for the new fields.

## Rules kept
- Nothing is sent without the user's click. Comments reach the agent only as a message, or as the words of the one `decide` that answers a plan. Nothing goes to GitHub.
- No second decision path, no file watcher or poll.
- The terminal mod is unchanged. A stream request (a Luna-run session) answers on its own stdin as before.

## Commits
1. `830f7b6` a plan is a plan waiting on you; the session's docs, blocks and versions
2. `60b1ab6` the inspector's Docs, a plan card in the thread, comments on a doc and its next version
3. `2b81154` docs: the session window's Docs and a plan's answers
4. `fe66236` fix: an approved plan's next turn leaves plan mode; the Docs tray as the study draws it; a Docs snapshot
