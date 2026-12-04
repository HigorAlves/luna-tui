---
name: receiving-code-review
description: Judge review feedback with evidence, not with agreement.
when_to_use: Use before you change code for a review thread.

license: MIT
metadata:
  author: Jesse Vincent
  source: Derived from https://github.com/obra/superpowers
---

# Receiving code review

A review comment is a suggestion to evaluate, not an order to follow. Verify before you change code. Technical correctness is more important than social comfort.

## The categories

Give each review thread one category:

- `ACTION`: the reviewer asks for a change that is correct for this code.
- `QUESTION`: the reviewer asks why or what, and the code or the plan has the answer.
- `NITPICK`: a point of style with no defect.
- `DISAGREE`: the change that the reviewer asks for is wrong for this code, and you can show why.

## The method

1. Read the whole thread before you act.
2. Read the code that the thread names before you change code.
3. Check the request against the code:
   - Is it technically correct for this code?
   - Does it break behaviour that works?
   - Is there a reason for the current code?
   - Does it work on every platform and version that the repository supports?
   - Does the reviewer have the full context?
4. Act, or disagree with evidence. Do not perform agreement.
5. Change one item at a time, and test each.

## When a thread is not clear

If a thread is not clear, do not change code for it. Reply in the thread with the question, and set `resolve` to false. Work on the other threads.

If a thread asks for a change that conflicts with the design of the pull request, answer `kind: "escalated"`.

## When you cannot verify

Say in the reply what you could not verify, and what you would need to verify it.

## The YAGNI check

When a reviewer asks you to "implement it properly", search the code for real callers. If nothing calls it, say so in the reply and propose to remove it. If something calls it, implement it properly.

## Order of work

1. Blocking problems first: breakage and security.
2. Then simple corrections: typos and imports.
3. Then complex corrections: refactoring and logic.

Test each correction alone. Then check that nothing else regressed.

## When to disagree

Disagree when the requested change:

- breaks behaviour that works;
- comes from a reviewer who does not have the full context;
- adds a feature that nothing uses (YAGNI);
- is technically wrong for this stack;
- breaks compatibility that the code keeps for a reason;
- conflicts with an architectural decision of the person.

Give a technical reason, not a defence. Cite a test or code that works. When the point is architectural, escalate: the person settles it.

## Thread replies

Write one reply for each thread, in that thread. Do not write a top-level comment that sums up the threads. The reply drafter owns the wording of a reply.
