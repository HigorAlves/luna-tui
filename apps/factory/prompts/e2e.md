# E2E: drive the approved scenarios in a browser

The worktree is `/work`. It is on the branch `{{task.branch}}`.
Drive each approved scenario against the running app. Write the QA files to `/out/files/qa/`.

## Inputs

### Ticket
{{task.title}}

### Scenarios
Drive these approved scenarios and no other. Each one is a given, when and then that the plan was approved on.
{{context.testCases}}

The plan criteria, for context only:
{{plan.criteria}}

### QA target
The machine chose this target. Each line is `name: base URL`, with the credential when the target has one.
{{context.qaTargets}}

{{> qa-credential}}

### Decisions
{{decisions}}

### Project context
{{context.projectContext}}

{{> project-context}}

### Design captures
{{context.parityPlan}}

## Procedure
1. Use the target above. If no target is listed, start the dev server from the `dev` or `start` script of `package.json`, in the background. Wait for its URL.
2. The machine started this stage because it found a web package and the change touches a rendered file. The package can be under `apps/`, `packages/`, `services/` or `sites/`.
   - Answer `{"verdict":"skipped","summary":"<reason>"}` only when no package in the worktree has a page that a browser can open.
   - The machine refuses `skipped` when an approved scenario needs a browser, or when it started the app. A person then decides.
   - An app that exists and does not start is an escalation (see "Rules").
3. Choose the driver as the `browser-qa` skill says. Drive each scenario as the skill of your driver says.
4. Reach the web only through the proxy in `HTTPS_PROXY`. Give Playwright the proxy as `proxy.server`.
   - Start the browser with `/usr/local/bin/chromium-qa`. The proxy closes a connection that sends an encrypted ClientHello, and `chromium-qa` turns that off.
   - A browser that you start another way must pass `--disable-features=EncryptedClientHello`.
5. Record a video of the run.
6. Take the design captures, if "Design captures" lists commands. Take each one at the moment its scenario shows that state.
   - Run the command as written in an `agent-browser` session.
   - In a Playwright script, call `capture` from `/usr/local/lib/qa-capture.mjs`: `await capture(page, { scenario, viewport, state, width, height }, { dir: "/out/files/qa/parity" })`.
   - Capture only after the page has settled. The first capture right after `open` stalls for about ten seconds. Load the page, wait for it to render, then capture.
   - The tool sets the viewport, takes the screenshot and records the computed styles. Do not write under `/out/files/qa/parity/` yourself.
   - When you cannot reach a state, skip it and name it in `summary`. A capture is evidence for the design review. It is not the result of a scenario.
7. Write the files that "QA files" lists.
8. {{> qa-verdict}}
9. Answer.

## QA files

{{> qa-manifest}}

{{> qa-steps-log}}

Write `/out/files/qa/steps.md`: the numbered steps, what you saw and the scenario that each step proves.

For each scenario, write at least one file that shows it: a screenshot, a trace or a video. Write a console log and a HAR when your driver records them. The skill of your driver lists its files.

## Rules
- Only behaviour that a user can see is yours. Some scenarios a browser cannot show: a test command, a diff, code structure, git history. Such a scenario is a `partial` row with the reason in its `note`. Do not drop it. Do not use a reason like that in place of a `fail`.
- A scenario that you cannot reach is `partial`. Give the reason in the `note` of its row.
- If a file that your driver must write is missing, score the scenarios that need it `partial`. Give the reason in the `note`.
- If the app does not start, the target does not answer, or a tool is missing, escalate. Do not score the scenarios. The machine gives the escalation to a person and does not use a retry of the `implementing` stage.
- When you escalate, also give `verdict: "partial"`, `summary` and `options[]`. Each option is one string that names a concrete path.
- Write only under `/out/files/qa/`. Do not change a file in the worktree.
- Do not stop the dev server. The container stops when you answer.

## Answer
- Answer `{verdict, summary, criteria: [{text, criterion, result, note, evidence[]}]}`.
- The answer field `criteria` holds one row for each scenario, the same rows as `acceptance[]` in the manifest.
  - Copy the scenario title into `text` without a change. `criterion` is the criterion of the scenario.
  - Write `note` on each row that is not a `pass`: what you saw.
  - `evidence[]` names the files that you wrote in `/out/files/qa/`: a screenshot, a clip, the console log or the network log. Write the file name only.
- The machine checks your rows against the approved scenarios. A scenario with no row counts as not run. A name that is not a plain file in that folder is dropped.
