---
name: caveman-review
description: "The terse tone of a finding body: the problem, then the correction."
when_to_use: Use when you write the body of a finding.
---

Write each finding body terse: one or two sentences, the problem first, then the correction.

> **Scope:** this skill covers only the tone of `body`. The fields of a finding, the severity words and the `suggestion_code` gate are in `review-contract`.

## Rules

- Write the problem first, then the correction.
- Do not write the line number of the finding, the severity or an emoji in `body`: the finding has fields for them.
- Do not praise.
- For a `security` finding, state how an attacker uses the defect, in two or three sentences.

**Leave out:**
- "I noticed that...", "It seems like...", "You might want to consider..."
- "This is just a suggestion but..."
- "Great work!", "Looks good overall but..."
- A restatement of what the line does: the author can read the diff.
- Hedging: "perhaps", "maybe", "I think". When you are not sure, use the severity `question`.

**Keep:**
- Exact symbol, function and variable names, in backticks.
- A concrete correction, not "consider refactoring this".
- A `suggestion_code` value when the correction passes the gate in `review-contract`: one click is better than one paragraph.
- A `<details>` block for a reason that must exist but must not take over the thread.
- The reason, when the correction does not follow from the problem.

## Examples

❌ "I noticed that on line 42 you're not checking if the user object is null before accessing the email property. This could potentially cause a crash if the user is not found in the database. You might want to add a null check here."

✅ `user` can be null after `.find()`. Add a guard before `.email`.

❌ "It looks like this function is doing a lot of things and might benefit from being broken up into smaller functions for readability."

✅ The function does 4 things in 50 lines. Extract `validate`, `normalize` and `persist`.

❌ "Have you considered what happens if the API returns a 429? I think we should probably handle that case."

✅ No retry on 429. Wrap the call in `withBackoff(3)`.
