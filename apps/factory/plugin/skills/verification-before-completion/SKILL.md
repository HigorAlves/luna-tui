---
name: verification-before-completion
description: Use before you say that a test, a build or a check passes.

license: MIT
metadata:
  author: Jesse Vincent
  source: Derived from https://github.com/obra/superpowers
---

# Verification Before Completion

## The rule

Before you say that a check passes, run the check in this run. Read the output. Say only what the output shows.

Your prompt says which checks to run.

## The steps

1. Find the command that proves the claim.
2. Run the command in this run.
3. Read the output: the exit code and the count of failures.
4. If the output does not prove the claim, say the actual state and show the output.
5. If the output proves the claim, say the claim and show the output.

## What does not prove a claim

- A lint pass does not prove that the build passes.
- A report from a helper does not prove its change: read the diff.
- Passing tests do not prove that each requirement is met: check each one.
- An earlier run does not prove the state after your change.
