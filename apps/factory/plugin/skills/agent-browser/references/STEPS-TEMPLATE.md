# `steps.md` template (e2e stage)

Write this file to `/out/files/qa/steps.md`. Image paths are relative to that folder.

```
# QA — <feature name> — <ISO date>

App: <URL> (target: <name>)
Build: <commit-sha-short>
Driver: <agent-browser --version output, or Playwright>
Auth: <signed in as <user> (target <name>) | no login>

## Scenario 1 — <the scenario title, copied without a change>

1. **Open <page>** — expected: <…> — actual: <…> — ![](scenario-1-open.png)
2. **Fill the form with valid data** — expected: <…> — actual: <…>
3. **Submit** — expected: redirect to /dashboard — actual: <…> — ![](scenario-1-submitted.png)

Result: pass

## Scenario 2 — <the scenario title, copied without a change>

1. **Submit an empty required field** — expected: inline error "Email is required" — actual: no error — ![](scenario-2-validation.png)

Result: fail

## Scenarios

| Scenario | Result | Evidence |
|---|---|---|
| 1 — POST /export returns 202 + Location header | pass | scenario-1-submitted.png |
| 2 — Toast reads "Export queued" | fail | scenario-2-validation.png (the toast never renders) |
| 3 — Retry after 24h resets quota | partial | a browser session cannot reach it: it needs a clock shift |

## Console
- <error count> errors / <warning count> warnings
- Notable lines: "Uncaught TypeError ..." (console.log:42)

## Network (from the HAR)
- Requests: <count>
- 4xx/5xx: <count>
- Notable: <for example "POST /api/refund returned 200 with body {ok: true}">

## Verdict

Every scenario passes. No console errors.

or

Scenario 2 fails at step 1: Submit does nothing. The console shows `Uncaught TypeError: cannot read property 'token' of undefined` (console.log:14). See scenario-2-validation.png.
```

The verdict line here is text for a person. The stage verdict comes from the rows of `qa-manifest.json`, as the prompt says. Each scenario in the table has a row in the manifest. Each `partial` row states its reason in both files.

When the recording could not be made, write this line: `Motion proof: skipped — ffmpeg not installed`.
