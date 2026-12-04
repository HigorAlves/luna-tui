---
name: inline-review
description: How the reviewing stage shapes its findings as inline review comments.
when_to_use: Use in the reviewing stage when you write `comments[]`.
---

# Inline review comments

Turn your findings into review comments. Each comment sits next to the code that it is about, and it can carry a one-click suggestion block. The author then sees comments next to the code, not one long text.

The fields of a finding, the anchor rule, the severity words, which severities block, the finding rules and the suggestion gate are in `review-contract`. Read that skill first. This skill covers only the shape of the comments.

## When not to use

A reply in an existing thread is the work of the `addressing` stage (`receiving-code-review`), not a review.

## Suggestion blocks

GitHub shows a fenced `suggestion` block in a comment body as an "Apply suggestion" button. Use one only when `suggestion_code` passes the gate in `review-contract`. When it does not pass, keep the prose only.

The format and one template for each kind of finding are in [COMMENT-TEMPLATES.md](references/COMMENT-TEMPLATES.md). Read it when you write a comment body.

## The preview gate

Nothing goes out until the person has seen it. The board shows the event, the review body and every comment with its file, line and severity. The person posts it with one key, edits it or drops it.

## Rules

1. Do not credit an AI in the review body or in a comment.
2. Each comment body is terse, as `caveman-review` defines it: one problem, with the suggestion block below it when there is one.

The payload that the machine builds from your `comments[]` is in [BACKENDS.md](references/BACKENDS.md).
