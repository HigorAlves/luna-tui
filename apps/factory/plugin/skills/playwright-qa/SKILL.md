---
name: playwright-qa
description: The Playwright driver of browser-qa, a plain Node script, and the files it writes
when_to_use: Use when browser-qa chooses Playwright.
---

# Playwright QA

Each command here is one simple command on the allow-list of the stage: no `cd`, no `export`, no `$(...)` and no subshell. Write files only in the folders that your prompt allows. For the e2e stage, that is `/out/files/qa/`.

## 0. Preconditions

- `command -v node` and `command -v npx` must succeed. Else write `Playwright unavailable (node missing)` in `steps.md` and return `fallback`. Do not install Node.
- Do not install Playwright or a browser: the image has them. Do not write in the worktree.

## 1. Write the script

Write one script with the Write tool: `/out/files/qa/pw/run.mjs`. It runs with plain `node`, not with `npx playwright test`.

```js
import { createRequire } from "node:module";
const { chromium } = createRequire(import.meta.url)("/opt/luna/lib/node_modules/playwright");
const proxy = process.env.HTTPS_PROXY;
const bypass = (process.env.NO_PROXY ?? "").split(",").map((n) => n.trim()).filter(Boolean).join(",");
const browser = await chromium.launch({ executablePath: "/usr/local/bin/chromium-qa", ...(proxy ? { proxy: { server: proxy, ...(bypass ? { bypass } : {}) } } : {}) });
const context = await browser.newContext({ baseURL: "<base URL>", recordVideo: { dir: "/out/files/qa/pw/video" }, recordHar: { path: "/out/files/qa/network.har" } });
```

- Write one async function for each approved scenario, in the order of the prompt. Give it the scenario title, copied without a change.
- Give each scenario its own page. Write its console messages to `/out/files/qa/console-<n>.log`.
- Take `/out/files/qa/scenario-<n>-<slug>.png` at the moment the scenario shows its result.
- Start a trace when each scenario starts: `await context.tracing.start({ screenshots: true, snapshots: true })`. Stop it when the scenario ends: `await context.tracing.stop({ path: "/out/files/qa/trace-<n>.zip" })`.
- Catch the failure of each scenario: write the error and go on to the next one.
- For a login, read the credential from `process.env.<VARIABLE>`, as the prompt says.
- At the end, close the context and the browser, so the videos and the HAR are written.

## 2. Run the script

Run `node /out/files/qa/pw/run.mjs`. When a scenario fails because of the script (a locator, a wait), correct the script and run it again. Correct each scenario at most 3 times. A scenario that still fails is `fail`.

When the app is wrong and not the script, the scenario is `fail`. Write what happens in its `note`.

## 3. The recording

Join the scenario videos, in the order of the scenarios, into `/out/files/qa/qa-recording.webm`. Write the list of videos with the Write tool to `/out/files/qa/pw/list.txt`. Then run `ffmpeg -f concat -safe 0 -i /out/files/qa/pw/list.txt -c copy /out/files/qa/qa-recording.webm`.

The `start` of each chapter is the sum of the lengths of the videos before it.

## 4. Files of this driver

- `qa-recording.webm`, the joined recording.
- For each scenario: `scenario-<n>-<slug>.png`, `trace-<n>.zip` and `console-<n>.log`.
- `network.har`.
- `steps.md` with one `### Scenario <n> — <title>` section for each scenario, `steps.jsonl` and `qa-manifest.json`, as the prompt says.
- In a manifest row, `evidence[]` holds the file names `qa-recording.webm` and `trace-<n>.zip`. The chapter's `start` gives the time.

## 5. Fallback

When the script cannot start (Playwright cannot be loaded, the browser does not start), return `fallback` with the reason. The run goes on with `agent-browser`.
