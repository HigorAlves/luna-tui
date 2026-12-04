---
name: demo-recording
description: Record the approved scenarios with Playwright and the narration fixture
when_to_use: Use in the recording stage.
---

# Demo recording

Drive the browser with Playwright, slowly, as a person would show the app.

## Playwright in the image

- The image has Playwright and Chromium. Do not install them.
- Load Playwright from the image, start the browser with `/usr/local/bin/chromium-qa` and the proxy in `HTTPS_PROXY`, and record the video on the context:

```js
import { createRequire } from "node:module";
const { chromium } = createRequire(import.meta.url)("/opt/luna/lib/node_modules/playwright");
const proxy = process.env.HTTPS_PROXY;
const bypass = (process.env.NO_PROXY ?? "").split(",").map((n) => n.trim()).filter(Boolean).join(",");
const browser = await chromium.launch({ executablePath: "/usr/local/bin/chromium-qa", ...(proxy ? { proxy: { server: proxy, ...(bypass ? { bypass } : {}) } } : {}) });
const context = await browser.newContext({ baseURL: "<base URL>", recordVideo: { dir: "/out/files/video/" } });
```

- Run the spec with `node <file>`, not with `npx playwright test`.
- After `narration.finish(page)`, save the video with `await page.video().saveAs("/out/files/video/recording.webm")`. Then close the context and the browser.

## The fixture

```ts
import { narration } from "/video-tools/tools/fixture.ts";

const page = await context.newPage();
narration.startRecording(page);              // right after the page exists
narration.mark("add-coupon");                // before the scene's first action and before each transition
await narration.cursorTo(page, "#coupon");
await page.fill("#coupon", "SAVE10");
await narration.highlight(page, "#apply", 800);
await page.click("#apply");
await page.waitForTimeout(narration.durationFor("add-coupon"));  // ms: the planned length of the scene (end - start)
await narration.finish(page);                // closes the page, so the video is written, and writes timing.json
```

- To sign in, use the variable that the target line names after `env:`. The machine puts its value in the environment of the run: `await page.fill("#password", process.env.QA_PASSWORD ?? "")`. Do not print or log the value, and do not put it in a caption.

- There is no narration when you record. `narration.durationFor(scene)` reads the planned length from `/video-job/timeline.json`.
- The scene ids are the ids of the timeline.
- `caption(page, text, ms)` puts a caption on the page for `ms`. `cta(page, text, ms)` puts a call to action on the page in the same way.
- The fixture reads `LUNA_TIMELINE` and `LUNA_TIMING`. The machine sets both.
