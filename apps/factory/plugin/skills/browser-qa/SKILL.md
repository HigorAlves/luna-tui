---
name: browser-qa
description: How the e2e stage starts the app, chooses the driver and drives the scenarios
when_to_use: Use in the e2e stage.
---

# Browser QA

The e2e prompt holds the inputs, the QA files and the answer. This skill says how to drive the browser.

## Step 1: Start or attach the app

- Use the one target that the prompt lists. When the list is empty, use the dev server.
- A dev server that already answers `curl -sf <url>` is attached as it is.
- Else find the dev command in the `dev` or `start` script of `package.json`. Start it in the background. Poll its URL with `curl -sf` until it answers, then use that URL as the base URL.
- Do not run `docker`. The container is the environment.

## Step 2: Choose the driver

- Use Playwright when `node` and `npx` are present. Follow the `playwright-qa` skill.
- If they are not present, use `agent-browser`. Follow the `agent-browser` skill and its QA-RECIPES.md.
- When the Playwright driver returns `fallback`, write the reason in `steps.md`. Then drive the same scenarios with `agent-browser`.

## Step 3: Drive the approved scenarios

- Drive the approved scenarios of the prompt and no other. A scenario is known by its title, copied without a change. The title keys its manifest row, its chapter and its `steps.jsonl` rows.
- Each scenario ends as `pass`, `fail` or `partial`, with the file that shows it. A `partial` row states its reason.
- A scenario that you cannot reach (a missing fixture, a route that does not answer) is `partial` with a `note`. Do not drop it.
