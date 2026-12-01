# RFC 0014 — Parallel writers, run slots and progress-based stops

- **Author:** Higor Alves
- **Status:** Accepted
- **Created:** 2026-12-01
- **Related:** [RFC 0005](./0005-software-factory-v1-5.md) (Build), [RFC 0009](./0009-sandbox-state-of-the-art.md) (sandbox), [RFC 0013](./0013-designer-agents.md) (helper workspaces, picks)

## Summary

A big ticket should finish sooner and interrupt a person less, on one laptop, as one branch and one pull request.

1. **Stops follow progress, not size.** A run goes on while it improves something and stops when it does not.
2. **Caps grow with the work**, and one ceiling in money bounds a card.
3. **Writing is small, running is big.** A container is small while its agent writes and gets the sandbox's full size only while it holds a run slot. There is one slot by default.
4. **More than one writer** builds a big plan's independent step groups at once; the machine puts their commits on the card's branch.

## Why

Measured on the first big ticket and the one after it: Build is about 80% of a clean run; a Build run spent 92% of its time with no command running; an idle agent's container used 0.3 GB of the 12 GB it was allowed; checks peaked near 4 GB and 5 CPUs; of a 20-step plan's 190 step pairs, 13 share a file, which leaves 12 separate groups. Fixed caps (60 turns for a planner, for a fix round) stopped runs whose work had grown. Raising caps alone hides a stuck run: one slice took five hours against tests that contradicted each other.

## Decisions (the owner's)

- Fewer interruptions first, then speed. One pull request per ticket.
- A card may cost 100 USD before it asks. The running stage finishes first. One card may be exempted by name.
- The Docker VM does not grow.
- The agent stays in a sandbox while it writes.
- Nothing here is specific to a repository or a tool. Two writers are on by default; `build.writers: 1` turns it off for a repository.

## Design

### Progress (`build.no_progress_minutes`, 45)

Progress is any of: a slice turned red, green or committed; a scenario reported red that was not; a new commit; a failing test or check count lower than the lowest so far on the same command; a file set changed beyond files already touched counts only once per file. Working minutes are counted as `domain/build-budget.ts` counts them. A run with none for the limit ends with a stop of its own kind (`no_progress`): what it was doing, the last failing line, what it tried, a suggestion; the machine may answer it like any stop of the loop guard. The repeat guard stays.

### Caps

Every fixed turn or time cap whose work can grow is scaled by a count of that work (slices, scenarios, requests, findings, changed files), with a bound. A pack whose work does not grow keeps its cap. A run that ends on its cap after progress continues from where it is, as Build does today (`continued`), rather than failing.

### The card's ceiling

`MACHINE_TASK_BUDGET_USD` keeps its meaning (the stage finishes, then the card asks). An approve at that gate grants one more ceiling's worth; the machine never answers it. `POST /tasks/{id}/budget` sets a card's own ceiling or exempts it; the board shows spent of ceiling.

### Run slots

A lease the machine grants. The factory asks for one, over the `/out/checks` mailbox, before a shell command whose intent is test, build or package work (`core/economy/observe.ts` already reads intents, tool by tool-agnostic), and gives it back when the command ends. While it holds one, the container is raised to the sandbox's size with `docker update`; afterwards it is lowered to `sandbox.writing`. `MACHINE_RUN_SLOTS` (default 1) is how many are out at once on the host, checks and sweeps the machine runs itself included, oldest first. A lease ends by itself when its container is gone or its time is over. A command that died of memory without a slot is told so and retried with one. No mailbox, no answer in time, or `docker update` refused: the command runs as it would today. The wait is not working time.

### Groups

The planner says which earlier steps each step needs (`needs`). Two steps are in one group when they share a file, when either's files are not known, or when they are a plain chain (one needs only the other, and is the only step that needs it). A step with no `needs` at all belongs to the group of the step before it (a plan from before this RFC is one group). Any other need does not join groups, it orders them: a group is ready when every step it needs outside itself is done, so a foundation step that all others need, and a last step that needs them all, do not make the plan one group. Groups that need each other in a circle are one group. Groups are ordered by their first step.

### Writers

Build runs, in order: the tests step as today; the parallel phase; the ordinary run. The phase runs when `build.writers` > 1, the plan has at least `build.parallel_min_steps` steps not done, and at least two groups are left that can be ready at the same time at some point (a foundation group may run alone first). Each writer is an `implementing` run on one group, in a workspace of its own made like a helper's (`adapters/git/helper.ts`), with the files of every other group locked to it. The machine takes a finished writer's commits into the card's repository, checked as a helper's are, and cherry-picks them onto the card's tip by plumbing; the card's branch moves only by fast-forward and only by the machine. Then the next ready group starts from the new tip; a group whose needs did not land stays undone. A writer that fails, stops, conflicts or touches a locked file leaves its steps undone: nothing is asked of a person in the phase, and the ordinary run builds what is left on the merged branch. The sweep, the scope check and Verify run on the whole branch, as today. At most `build.writers` runs at once; each counts in the card's budgets. A rate limit on one pauses the phase.

## Not in this RFC

Resuming the phase inside a group after a machine restart (the group starts again from the card's tip), more than one Codex login, writers on other hosts.
