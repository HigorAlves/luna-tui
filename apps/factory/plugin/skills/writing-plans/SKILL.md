---
name: writing-plans
description: Cut a change into steps that an engineer with no context can build. Each step has its files, what shows that it is done, and its size. For the plan stage.
when_to_use: Before any code exists.
license: MIT
metadata:
  author: Jesse Vincent
  source: Derived from https://github.com/obra/superpowers
---

# Writing plans

## Overview

Write the plan for an engineer who knows nothing of this codebase and does not know good test design well. Give the engineer what they need for each step: the files to change, what to test, and how to show that the step is done.

The plan stage answers with its structured answer, not with a file. The prompt of the stage lists the answer fields. This skill gives the method for the steps. Read [TEMPLATE.md](references/TEMPLATE.md) for what each field of a step means.

Later stages read `brief`, `criteria[]`, `assumptions[]` and the steps. They do not read `summary`. A rule that you write only in `summary` is lost.

## Scope

If the ticket covers several independent subsystems, plan the one that the ticket is about. Write the split in `assumptions[]`. Keep the other subsystem out of the steps. Each plan gives working, testable software on its own.

## Files

Before you cut the steps, list the files that the change creates or changes, and what each file is for.
- Find the files with the code graph when your prompt names one. Otherwise search the files.
- Give each file one clear purpose. Prefer small, focused files to large files that do too much.
- Keep files that change together in the same place. Split by purpose, not by technical layer.
- Follow the patterns of the codebase. If a file that you change is too large, you can plan a split of it.

## Steps

- Write each step so that one commit can hold it.
- Make each step a vertical change: a test, the code and a commit for one behaviour. Do not plan a horizontal layer.
- Make the first step the thinnest path from end to end that proves the approach.
- Name the files of the step in `files`.
- Write in `done_when` what a test or a command shows when the step is done.
- Give each step an honest `est_loc`: the lines that it adds plus the lines that it deletes, tests included. Make each step small enough that one person can review it in one sitting. [LOC-BUDGET.md](references/LOC-BUDGET.md) gives the formula.

## No placeholders

Each step holds the real content that an engineer needs. Do not write:
- "TBD", "TODO", "implement later" or "fill in details";
- "add error handling", "add validation" or "handle edge cases";
- "write tests for the above" without the behaviour and the place where the test checks it;
- "the same as step 2": repeat the content, because the engineer can read the steps out of order;
- a `done_when` line that says what to do without saying how to see it ("works correctly");
- a type, a function or a method that no step adds and that the code does not have.

## Self-check

After you write the whole plan, compare it with the ticket. Run the self-check in [plan-document-reviewer-prompt.md](plan-document-reviewer-prompt.md) before you answer. In short:

1. **Ticket coverage**: for each criterion of the ticket, find the step that builds it and the criterion that proves it.
2. **Placeholders**: search the plan for the patterns under "No placeholders" and correct them.
3. **Names**: the types, signatures, paths and property names of a later step must match the ones that an earlier step adds. A function called `clearLayers()` in step 3 and `clearFullLayers()` in step 7 is a defect.

Correct each problem in place. If a criterion of the ticket has no step, add the step.
