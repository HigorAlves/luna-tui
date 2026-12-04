# QA recipes (e2e stage, agent-browser)

The procedure of a browser run with `agent-browser`. Each command here is one simple command: no `cd`, no `export`, no `$(...)` and no subshell. The QA folder is `/out/files/qa/`. `<url>` is the base URL of the target in the prompt.

## Before the first command

- Have the base URL of the target. When the dev server already answers, use it. Do not start a second server.
- Have the approved scenarios from the prompt, each with its title copied without a change. Give each one a number `<n>`.
- Write `/out/files/qa/steps.md` with the Write tool: the header of [STEPS-TEMPLATE.md](STEPS-TEMPLATE.md). That makes the folder.

## Open, capture, record

```bash
agent-browser open <url>
agent-browser network har start
agent-browser record start "/out/files/qa/qa-recording.webm"
agent-browser set viewport 375 667 2          # a phone-sized viewport
agent-browser set device "iPhone 14"          # or a named device
```

## Sign in

Use the credential as the prompt says: `qa-fill <selector> <VARIABLE>`.

```bash
qa-fill 'input[name="email"]' QA_ADMIN_USER
qa-fill 'input[name="password"]' QA_ADMIN_PASSWORD
agent-browser find role button click --name "Sign in"
agent-browser wait --url "**/dashboard"
```

Write the sign-in in `steps.md` as `Auth: signed in as admin (target <name>)`. When a variable is not set, score the scenarios that need the login `partial` and give the reason.

## Drive a scenario

```bash
agent-browser snapshot                                           # accessibility tree with @eN refs
agent-browser screenshot --annotate "/out/files/qa/scenario-<n>-<slug>.png"   # at the moment the scenario shows its result

agent-browser click @e2
agent-browser fill @e3 "test@example.com"
agent-browser press Enter

agent-browser find role button click --name "Submit"             # semantic locators when refs are unstable
agent-browser find label "Email" fill "test@example.com"

agent-browser wait --text "Welcome"
agent-browser wait --url "**/dashboard"
agent-browser wait --load networkidle
```

Use `--annotate` on each screenshot. Take one `scenario-<n>-<slug>.png` for each scenario that you score `pass` or `fail`.

## Capture the files

```bash
agent-browser network har stop "/out/files/qa/network.har"
agent-browser console
agent-browser snapshot
agent-browser record stop        # before close, or the file is lost
agent-browser close
```

Write the output of `console` to `/out/files/qa/console.log` and the last `snapshot` to `/out/files/qa/snapshot-final.txt` with the Write tool.

## Files of this driver

- `scenario-<n>-<slug>.png` for each scenario that you scored `pass` or `fail`.
- `qa-recording.webm`, the recording.
- `network.har`, `console.log` and `snapshot-final.txt`.
- `steps.md` (template: [STEPS-TEMPLATE.md](STEPS-TEMPLATE.md)), `steps.jsonl` and `qa-manifest.json`, as the prompt says.

## Optional files

- A GIF for a ticket, because a GIF shows inline in Jira and a WebM does not: `ffmpeg -y -i "/out/files/qa/qa-recording.webm" -vf "fps=8,scale=960:-1:flags=lanczos" "/out/files/qa/qa-recording.gif"`. When it fails, the WebM is enough.
- A Chrome DevTools trace: `agent-browser trace start "/out/files/qa/trace.json"`, then `agent-browser trace stop`.
