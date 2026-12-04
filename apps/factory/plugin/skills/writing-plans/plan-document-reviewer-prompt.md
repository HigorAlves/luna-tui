# Plan self-check

Run this check on your own plan before you answer. No other reviewer checks it in the plan stage: you are the planner and the reviewer.

**Purpose**: the plan is complete, matches the ticket and has steps that an engineer can build.

**When**: after you write the whole plan, before you answer.

## What to check

| Area | What to look for |
|------|------------------|
| Completeness | TODOs, placeholders, unfinished steps, `done_when` lines with no result to observe |
| The ticket | `criteria[]` covers each criterion of the ticket; the steps cover each criterion; no large addition of scope |
| Steps | each step has clear limits (its own `files`, or a `needs` on the step that shares them) and is a vertical change that one commit can hold |
| Buildable | an engineer can follow the plan without a question; each default that you took is in `assumptions[]` |

## Calibration

Correct only a problem that would cause a real failure in the build: an engineer who builds the wrong thing, or cannot go on. A wording or a style preference is not a problem.

Answer when the plan has no serious gap. A serious gap is a requirement of the ticket that the plan misses, steps that contradict, placeholder content, or a step too vague to build. Correct those in place, then answer.

## Result

The result of the check is the plan itself, corrected in place, with no report. When a reasonable default cannot close a gap, ask a question instead.
