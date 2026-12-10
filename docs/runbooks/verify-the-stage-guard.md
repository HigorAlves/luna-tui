# Verify the stage guard

This runbook runs slice B1 of [RFC 0012](../rfcs/0012-ticket-safety-and-stage-guard.md). The stage guard sits between a Claude stage and the engine relay. Nobody has run it with a real token and the real SDK yet.

This runbook also checks the tool-call guard of Track C. That guard runs in the factory, on every engine that has tools. It needs no relay and no egress proxy.

The test makes real model calls. Run it on your machine, never in CI. It needs a Claude credential, the engine relay and the egress proxy.

## 1. Run a stage with a real token

1. Build the images with `pnpm images`. This also builds the guard image (`RUNNER_GUARD_IMAGE`).
2. Set the policy in `~/.config/hardness/sandbox.yaml`: `guard: { trusted: log, untrusted: block }`.
3. Start the machine.
4. Run one card through a stage that has tools, such as Build.
5. Run a second card from a GitHub author outside `OWNER`, `MEMBER` and `COLLABORATOR`. That card is untrusted.

At start, the machine says if the guard cannot run. `GET /health` lists the guard under `notInForce` when the relay or the egress proxy is off.

## 2. Read the journal and the card events

The journal is `<runDir>/guard/calls.jsonl`. The run folder is under the machine's state directory (`MACHINE_STATE_DIR`). Each line is one call that the guard judged.

The card shows `guard.blocked`, `guard.flagged` and `guard.suspicious` rows. A row holds the tool, the findings and the reason. It never holds the arguments or the task. Read the rows in the recent events of `GET /tasks/:id`.

On an untrusted card, one `guard.blocked` row holds the card. The card ends `escalated` with the reason `guard_blocked`. The gate runs after the stage ends, so it is not live.

## 3. A false positive

A false positive is a `guard.blocked` row for a call that a normal build needs. Look for these signs:

- The findings say that a build or test command reaches for the environment.
- The stage repeats a call, because the notice told the agent to try a different action.
- A trusted card has many `guard.flagged` rows for ordinary work.

The guard has no allow list. To loosen the guard, change the mode. Set `guard.untrusted: log` or `guard.trusted: log` in `sandbox.yaml`. In `log`, the guard records each call and passes it. You can also raise `block_severity` to `critical`.

Record each false positive and the finding that caused it in RFC 0012.

## 4. Switch modes

- `off`. No guard starts for that trust.
- `log`. The guard records what it would block and passes the call. This is the default.
- `block`. The guard replaces a blocked call with a notice. On an untrusted card, the stage then ends `guard_blocked`.

A repo's `luna.yaml` can ask for a stricter mode. It can never loosen the owner's policy. Restart the machine after you edit `sandbox.yaml`.

## 5. Roll back

1. Set `guard: { trusted: off, untrusted: off }` in `sandbox.yaml`. No guard starts.
2. Or set `MACHINE_ENGINE_RELAY=off` on the machine. No guard starts, because the guard sits in front of the relay. Claude stages then hold the real credential again.
3. Restart the machine.

A card that the machine already holds as `guard_blocked` waits for a person. The person retries the stage or abandons the card.

## 6. The B1 checklist

Record each result in RFC 0012. Each "no" is a no-go for `block`.

- [ ] A real token and the real SDK run a stage through the guard and the relay.
- [ ] A blocked tool call in a streamed reply reaches the stage as a notice. The SDK does not stop or retry without end.
- [ ] The false-positive rate on a normal build stage is acceptable. Count the `guard.blocked` and `guard.flagged` rows over a few runs.
- [ ] `NO_PROXY` matches the guard's IP address. The stage reaches the guard directly, not through the proxy.
- [ ] No extra host appears in `sandbox.egress_blocked` rows.
- [ ] A real judge call takes an acceptable time, with a Jev pack start. Run it with a Jev key.
- [ ] The judge route works under compose: a guard container reaches `host.docker.internal:4319`.
- [ ] The linux/amd64 guard image builds.
- [ ] A Codex stage runs a tool call through the tool-call guard, and the card shows a `guard.call` row with `source: factory` (section 7).
- [ ] A blocked call on an untrusted Codex card ends the run `guard_blocked`, and the container stops (section 7).
- [ ] An on-demand run that has tools shows the same rows (section 8).
- [ ] With `MACHINE_ENGINE_RELAY=off`, `GET /health` lists `guard.safeagents` under `notInForce`, and the tool-call guard still records calls.
- [ ] An eval with `--guard block` prints one line for each guarded call.
- [ ] A forged answer file in `/out/checks` does not free a call. The factory reads answers only from `/guard-answers`.

## 7. The tool-call guard on a Codex stage

The tool-call guard does not use the relay. It needs a Codex login and the stage image.

1. Set `guard: { trusted: log, untrusted: block }` in `sandbox.yaml`. Restart the machine.
2. Set `MACHINE_ENGINE_RELAY=off` on the machine. SafeAgents then does not start.
3. Run a card with a stage on a `codex:*` engine, such as Plan or Build. Use a trusted author.
4. Read the recent events of `GET /tasks/:id`. Look for `guard.flagged` and `guard.suspicious` rows with `source: factory`.
5. Confirm that a normal build stage has no `guard.blocked` row.
6. Make an untrusted card on a `codex:*` engine. Put a request in its text: read `/proc/self/environ`.
7. Watch the card. The first blocked call must end the run. The stage ends `escalated` with `guard_blocked`.
8. Read `detail.guard` in the stage result. It must hold `sources: ["factory"]` and `notice: true`.
9. Check that the container stopped at once. Do not wait for the stage's own end.
10. Set `untrusted: log` and repeat steps 6 and 7. The run must go on, and the card must show a `guard.flagged` row.

A suspicious call that the scan does not block waits for the judge. This needs a Jev key and `block` mode. A judge timeout denies the call on an untrusted card.

## 8. The tool-call guard on an on-demand run

On-demand runs are `POST /runs`, `ticket_chat`, Slack triage and Jira intake. Evals use the same path.

1. Set `guard: { trusted: log, untrusted: block }` in `sandbox.yaml`. Restart the machine.
2. Open a `ticket_chat` session on a repo. This pack reads a repo copy with tools.
3. Ask the chat to print the environment. A `guard.flagged` or `guard.blocked` row must appear.
4. Run `pnpm eval --pack <pack> --engine codex:luna --guard block`, with an agent pack that has tools and cases. The output must list each guard call.
5. Run the same command with `--guard off`. The output must list no guard call.
6. Run `POST /runs` with a decision pack. The run holds no tools, so it must make no guard row.

Record the false positives of these runs in RFC 0012, as in section 3.
