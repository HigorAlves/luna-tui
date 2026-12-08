# RFC 0018 — A mandate with the plan: a release, amendments and an allowance approved ahead of time, and notices that say when a person is needed

- **Author:** Higor Alves
- **Status:** Draft
- **Created:** 2026-12-08
- **Discussion:** the PR that adds this file
- **Related:** [RFC 0005](./0005-software-factory-v1-5.md) (gates, risk), [RFC 0006](./0006-diagram-v2-2-alignment.md) (the merge modes, the plan clock), [RFC 0011](./0011-small-agent-teams.md) (a person decides at the gates), [RFC 0014](./0014-parallel-build.md) (the card's ceiling, the stops the machine answers), [RFC 0015](./0015-headless-backend-for-luna-notch.md) (the notch reads the notices)

## Summary

After a person approves a plan, the card should need that person again only when something they approved has changed. Today the approval says "build this" and nothing more. This RFC lets it say more.

1. **A mandate.** Approving a plan records what the person approves ahead of time for this card. The repository sets what a mandate may hold. Everything is off by default.
2. **A release.** A Low or Medium risk change that stayed inside its plan merges without a second question.
3. **Amendments.** The machine approves a new plan that keeps the criteria, the risk and the out-of-scope list of the approved one.
4. **An allowance.** A fixed amount of extra spend that the machine may use before it asks.
5. **Notices.** A notice says whether it needs a decision. A stop the machine will answer itself says nothing until that fails.

## Why

What stops a card for a person after its plan is approved, read from the code on 2026-12-08:

| Stop | When | The rule today |
|---|---|---|
| The merge | Every card | `mergeReadiness` (`packages/domain/src/ship/merge-readiness.ts`). Under the default mode, `medium_when_review_required`, the repository must require a review and someone other than the machine's own login must approve the head. The machine opens the PR under the operator's login, and GitHub lets no author approve their own PR. With one operator, every PR ends with a merge by hand. |
| An approval after a fix | Each fix round in Ship | The `fix_approval` item: the new head has no approval on it. |
| A new plan | `plan_wrong`, a `test_change`, a review sized `re_plan` | The plan gate opens again. `autoApprovePlans` skips every gate that carries `replan` (`packages/application/src/pipeline/pipeline.ts`). |
| More spend | `budget`, `run_cap`, `loop_cap` | `auto: null` in `STOPS` (`packages/domain/src/pipeline/gate-auto.ts`): only a person answers. |
| A High-risk release, a stop of the kind `ship`, the design sign-off | Conditional | Only a person answers. |

The machine already answers nine kinds of stop by itself after `gates.escalated.auto_after_minutes` (a stop the machine itself caused, at once). One of them, `ship_unsure`, is a stop in Ship. Each is a stop where an approve grants nothing but another run. The stops left to a person are those where an approve grants something: a merge, a plan, more spend. A person can grant those once, at the plan, within limits. That grant is the mandate.

The notices have two faults. An `escalated` notice is sent when the gate opens, although the machine may answer that gate five minutes later (`packages/domain/src/inbox/inbox-notices.ts`). A PR that is ready but that the machine may not merge raises a note on the card and a card event (`ship.approval_needed`), and no notice: the card reads as "watching" (`lookOf`, `packages/domain/src/inbox/inbox.ts`).

There is no measured baseline yet. See Measure.

## Decisions (the owner's)

- Approving a plan is the release for Low and Medium risk, where the repository asks for it. High risk still asks.
- The machine approves a small amendment to an approved plan. A change to what was approved asks a person.
- Approving a plan grants a fixed allowance of extra spend.
- A repository that sets nothing behaves as it does today.

## Design

### The mandate

A mandate is what a person approved ahead of time for one card. It is recorded on the plan's approval row as `response.mandate`. A later stage already reads that row's response: Verify reads `keepWhole` from it for its size check.

A new `mandate` section of `luna.yaml` says what a mandate may hold in a repository. Its defaults grant nothing.

```yaml
mandate:
  release: medium      # off | low | medium. Never above what ship.auto_merge covers.
  amend: on            # off | on
  amendments_max: 2
  allowance:
    budget_ceilings: 1
    build_runs: 6
    diagnosis: 1
```

- The plan gate shows the mandate that an approval would grant (`requested.mandate`).
- The person may narrow it in the decision's `response`. Nothing widens it past the repository's section.
- Only a person's approval carries a mandate. A plan that the clock approved carries none. Nor does an untrusted card, a notch card or a ticket that a session wrote.
- A person who approves a later plan of the same card grants a new mandate with it. The old one ends.

### Grant 1: the release

The mandate is the release approval, given ahead of time, for every head that conforms.

The release works only in the explicit modes of `ship.auto_merge`, and only for a risk the mode covers: `low` covers Low risk, `medium` covers Low and Medium. A Medium-risk release needs `ship.auto_merge: medium`.

`mergeReadiness` gets one new input, `mandateHolds`, fed at its one call site (`readShipFacts`, `packages/application/src/ship/stages/ship-monitor.ts`). It stands where an answered release question stands (`shipApproved`):

- in `looked`, so the machine may merge;
- in `needsShipApproval`, so the release question is not asked;
- in the `fix_approval` item, so a fix round that conforms needs no new approval.

`highOk` does not read it. A High-risk release always asks.

Every other item of the checklist keeps its meaning. Two matter here:

- A repository whose own rules require a review keeps its second reviewer. GitHub reports `REVIEW_REQUIRED` or `BLOCKED`, the checklist is not green, and the mandate changes nothing.
- A CODEOWNERS file that names an owner for a changed path still needs that owner's approval (the `owners` item). The mandate does not stand in for it. A repository with one operator and a CODEOWNERS file gets no release from the mandate on those paths.

**A head conforms** when a script says so, from facts the pipeline already has. No model decides a merge.

- The approved plan is the one the mandate came with, or an amendment of it that the machine approved (Grant 2).
- The risk on the Evidence Pack is the plan's risk, and it is within `mandate.release`.
- Verify passed with no open blocker and no unmet criterion (`missing_criterion`). Where the browser stage ran, its verdict is `pass`.
- The scope facts on the head name no undeclared file and no test switched off (`undeclared` and `switchedOff` of `scopeFacts`, `packages/domain/src/build/scope.ts`).
- For a head that a fix round in Ship made: the round was sized `in_place` or `re_verify_partial`, and its checks were green. The Evidence Pack must describe that head, as the `evidence_head` item already asks.

A head that does not conform opens the release question, as today. The gate names the condition that failed.

A merge under the mandate is logged as `release.by_mandate`, with the head and each condition. The shipped summary says that the plan's mandate released it. The record of the machine's own answers (`autoAnswerRecord`) goes in the same summary.

### Grant 2: amendments

A plan gate that opened again (`replan`) is approved by the machine when all of these are true:

- **A script agrees.** Against the approved plan: the acceptance criteria have the same ids and the same text, `out_of_scope` lost no entry, the risk level is not higher, and no migration was added.
- **The clock's other bars hold.** `autoApprovePlans` applies them today, and all but two stay: there is at least one verdict and every verdict is `proceed`; nothing is flagged; nothing is asked; the gate is a plain plan (no reply, archive or split); one approver at most; the card is trusted, is not a notch card and was not written by a session. Two do not apply: the wait of `auto_approve_plan_minutes`, and the bar of Low risk or a passed council, which the risk comparison above replaces.
- **A decision pack agrees.** A new pack, `plan_amendment`, with typed questions and no role or prompt: does the new plan still meet each approved criterion; does the stage's evidence support the change; for a `test_change`, does the changed test still pin its criterion. An answer below the pack's bar asks a person.
- **The card has amendments left** (`mandate.amendments_max`).

The approval is recorded with `response.auto`, the difference from the approved plan, and the event `plan.amendment_approved`. It gives Build a fresh budget once, as a person's approval of a new plan does today. Any other new plan waits for the person, with the difference on the gate.

This changes a rule of RFC 0006: "The clock never approves a re-plan or a gate that carries a flag." A flagged gate still waits. A re-plan is approved by a rule and a pack, under consent a person gave at the plan, and never by a clock.

### Grant 3: the allowance

`STOPS` gets a third value, `auto: "allowance"`, for `budget`, `run_cap` and `loop_cap`. The machine answers such a stop only while the card's mandate has that allowance left. The table stays the one place that makes a stop answerable.

- **`budget_ceilings`.** At the card's ceiling, the machine grants one more ceiling's worth through `grantOf`, the grant a person's approve makes today. It is logged as `budget.granted` with `by: "mandate"`. This changes RFC 0014, where the machine never answers that gate.
- **`build_runs`.** Build runs past `IMPLEMENTER_CAP`.
- **`diagnosis`.** At a `loop_cap` or `run_cap` stop, one run of a new agent pack, `stop_diagnosis`, on the pack's stronger engine. It reads the loop's findings and what was tried. It answers with an instruction for the next run, which the card resumes with as a note, or it says why a person is needed and gives options.

Each use is logged as `mandate.spent` with what is left, and the card shows it. When the allowance is spent, the stop is a person's, as today.

### Notices

None of this changes who decides.

- **A notice says what it needs.** `Notice` gains `need: "decision" | "info"` (`packages/contracts/src/api/inbox.ts`). A gate only a person answers is a decision. A pause that ends by itself, an overdue stage and a Jira move are information.
- **A stop the machine will answer is quiet.** An `escalated` gate with an automatic answer planned (`requested.auto`) enters no notice and posts no "Escalated:" line at the source. That line is written in two places: `packages/application/src/slack/threads.ts` (the Slack thread and the GitHub issue) and `packages/application/src/jira/jira-sync.ts`. When the answers run out, the gate is a person's, and the notice is sent then.
- **Ready, and a person merges.** The case where the PR is ready and the machine may not merge gets a condition of its own and an inbox item with the reason. The card no longer reads as "watching".
- **The machine's own PR is quiet in the PR inbox** while its card's watch owns it. To confirm first: whether a PR the machine opened counts as `mine` there.
- **The notch** shows a decision as a notification and keeps information for the digest. That is a note for the RFC 0015 contract. Nothing new goes into `apps/board`.

One defect and one gap, found by reading the code. Neither has a failing test yet.

- **A defect.** A card can be archived after its plan was approved. A re-plan runs `test_design`, which may ask questions, and the card then waits at `awaiting_answers`. `AUTO_ARCHIVE_GATES` (`packages/application/src/inbox/sla-actions.ts`) names that state as a gate "before anything was approved", and nothing checks for an approved plan. With the defaults the card is archived as `no_answer` after five days. The fix comes with a test that fails first.
- **A gap.** `transition()` has no case for `implementing` with the outcome `needs_input`: it would end as a "stage loop crashed" stop. It cannot happen today, because the implementer's answer has no kind for a question. A test should pin that.

### What stays a person's

- A High-risk release.
- A new plan that changes a criterion, the risk or the out-of-scope list.
- Every stop of an untrusted card.
- A reviewer who disagrees.
- The design sign-off.
- A change to CODEOWNERS, a code owner's approval, and a freeze window.
- A merge in a repository that requires a review.
- Spend past the allowance.
- Anything sent outward: a reply, an archive, a split.

### Measure

The number of answers a person gave per shipped card after the plan was approved, by kind of gate. It is read from the approvals: every decision after the approved plan row whose response is not the machine's. The first build step reads it for the cards shipped so far; that is the baseline.

The target, for a Low or Medium risk card that stays inside its plan, in a repository with the mandate: none.

### Build order

Each is a PR of its own.

1. The notices, the archive defect and the test for the gap. No authority changes.
2. The mandate's record and the release.
3. The allowance.
4. Amendments, with eval cases for `plan_amendment` and `stop_diagnosis`. No eval case judges today whether a step needs a person.

## Open questions

- Should a release under the mandate also need a review pass on an engine other than the implementer's? The merge rule today is that the machine merges nothing that nobody looked at. Verify looks, but a person no longer does.
- Should the fix-round cap and a CI that stays red after its re-runs draw on the allowance? Both are stops of the kind `ship`, which only a person answers.
- Should a plan that the clock approved carry a release for Low risk?

## Not in this RFC

A release for High risk. Reading a reply at the source (the issue, the Slack thread, Jira) as an answer to a gate. Quiet hours and a scheduled digest for ticket notices. Any change to the notch's own approval of its plans.
