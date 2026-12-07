---
name: review-contract
description: The review finding contract — its fields, severities, finding rules and suggestion gate.
when_to_use: Use when you write review findings.
---

# Review contract

This skill defines one review finding. Each stage prompt lists the fields of its own answer, and any extra finding fields that it wants.

Two stages use two sets of severity words:

| Stage | Severity words |
|-------|----------------|
| `reviewing` and the review passes | `bug`, `security`, `api-surface`, `test`, `suggestion`, `question`, `nit` |
| `verifying` | `blocker`, `should_fix`, `nit` |

## Finding fields

The example has the shape of the `reviewing` stage.

```json
{
  "path": "src/auth.ts",
  "line": 42,
  "start_line": null,
  "side": "RIGHT",
  "severity": "bug",
  "title": "Null deref when token absent",
  "body": "`parseToken()` returns null when `authorization` is missing, and the next line reads `.userId`. Return 401 early.",
  "suggestion_code": "const token = parseToken(req);\nif (!token) return res.status(401).end();",
  "confidence": 0.92
}
```

- Required: `path`, `line`, `severity`, `title`, `body` and `confidence`.
- `path`: the path from the repository root. Not a URL, and no `a/` or `b/` prefix.
- `line`: a line that the diff changes.
  - For a line of the new file, set `side` to `RIGHT` and give the line number of the new file.
  - For a removed line, set `side` to `LEFT` and give the line number of the old file.
  - Compute the number from the hunk header `@@ -OLD,N +NEW,N @@` plus the offset in the hunk. The offset alone is wrong.
  - GitHub refuses the full review when one comment is on a line that the diff does not change.
- `start_line`: the first line of a span (`start_line: 45, line: 47`); else `null`.
- `title`: one line, 80 characters or fewer.
- `body`: terse, as `caveman-review` defines it.
- `suggestion_code`: see the gate below; else `null`.
- `confidence`: from 0 to 1.

## Finding rules

Report a problem only when this change adds it or makes it visible. Read the code around the problem before you report it. Give each finding a `confidence` from 0 to 1: how sure you are that the problem is real. Report a problem only when that confidence is 0.8 or more. When you are less sure and the answer decides whether the code is wrong, ask about it. In the `reviewing` stage and the review passes, write a `question` finding with that lower confidence. In the `verifying` stage, write a `should_fix` finding whose title starts with `Question:`, and ask the question in `body`. Set the severity from the effect of the problem, not from the size of the correction.

## Severity words of the reviewing stage

| Severity | Meaning | Blocks |
|----------|---------|--------|
| `bug` | The code does the wrong thing, or a criterion of the spec is not met | blocks |
| `security` | An attacker can use the defect: auth bypass, injection, secret leak, unsafe deserialization, SSRF | blocks |
| `api-surface` | An endpoint exposed in error, a breaking change to a public shape, a dead public path | blocks |
| `test` | A test for new or changed behaviour is missing | blocks |
| `nit` | A point of style or naming that no linter decides | does not block |
| `suggestion` | An improvement with no defect, or a breach of a documented standard | does not block |
| `question` | You need the author's answer to decide if the code is wrong | does not block |

The `verifying` stage uses only `blocker`, `should_fix` and `nit`: its prompt says what each one means.

A finding that blocks makes the machine request changes. A review with no finding approves, and so does a review whose findings are all `nit`. Any other review comments. The machine computes the review event from the severities. The `verdict` in your answer is a proposal that the machine computes again.

The machine starts each posted line comment with a label from the severity of its finding, such as `[Security]`, `[Bug]` or `[Nit]`. Do not write a label yourself.

## The `suggestion_code` gate

Set `suggestion_code` only when all four conditions are true:

- The replacement has 6 lines or fewer.
- The replacement fully corrects the problem.
- The replacement is valid code and uses only names that exist at that line.
- The replacement does not rename, move or restyle code.

If one condition is false, set `suggestion_code` to null and describe the correction in `body`.

## Standards and the smell baseline

The standards of a repository are the project context in your prompt and the files `CODING_STANDARDS.md`, `CONTRIBUTING.md` and `CLAUDE.md`, when they exist. A breach of a documented standard has severity `suggestion`, and its body cites the rule. In the `verifying` stage, it is a `nit` of category `convention`.

Below the standards is a fixed smell baseline: [references/SMELLS.md](references/SMELLS.md). It applies also when a repository documents nothing. A smell is always a judgement: a `suggestion`, or a `nit` in the `verifying` stage. A documented standard always overrides it.
