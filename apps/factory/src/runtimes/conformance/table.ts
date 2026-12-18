// The conformance table (RFC 0003 §2): one set of scenarios every runtime runs against a fake of
// its own transport (a scripted `query()` for Claude, eve's `mockModel` for eve, a scripted client
// for Jev). A scenario is a script for the model, one step per model turn, in no runtime's words;
// each runtime's fake plays it through its SDK's shapes. The run is settled the way main.ts
// settles it, and the same checks apply to every runtime. A new runtime, or a major SDK bump, is
// done when the table passes.
import { type AgentPack, type AgentRole, type EconomyInput, type EngineId, GuardRequest, HELPER_LIMITS, LOOP_STUCK, type LunaTool, type Pack, PACKS, type RunEvent, type StageGuard, StageInput, guardRequestCanon, helpersOn, resolveEngine } from "@hardness/contracts";
import { createHash } from "node:crypto";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vitest";

import { guardJudgeClient } from "../../core/guards/judge-client.ts";
import { toolCallGuard } from "../../core/guards/tool-guard.ts";
import { delegationFor, withChildren, withDelegate } from "../../core/run/delegate.ts";
import { lunaHandlers } from "../../core/tools/luna-tools.ts";
import { EMPTY_RUN, type RunOutcome, finish, settle } from "../../core/run/output.ts";
import type { RunContext, Runtime } from "../../core/run/runtime.ts";
import { transcript as printer } from "../../core/events/transcript.ts";

/** One model turn. A call's result is what the model reads next, and `say` is text the model
 *  writes before it; `echo` puts the last result into the answer's summary, so a check can see
 *  what the model was told; `hang` never answers; `fails` is the output of a command that failed. */
export type ScriptStep =
  | { call: "bash"; command: string; say?: string; fails?: string }
  | { call: "luna"; tool: LunaTool; args: Record<string, unknown>; say?: string }
  | { call: "delegate"; helper: AgentRole; message: string; say?: string }
  | { call: "read"; path: string; say?: string }
  | { answer: Record<string, unknown>; as?: "structured" | "text"; echo?: boolean }
  | { rateLimit: { resetsAt?: number } }
  | { fail: string }
  | { hang: true };

/** The pack a runtime runs the table on, and its answers in the runtime's words. */
export interface TablePack {
  pack: Pack;
  /** An answer the pack's schema accepts, as the fake gives it. */
  valid: Record<string, unknown>;
  /** The structured answer `valid` settles into. */
  expected: Record<string, unknown>;
  /** An answer the pack's schema refuses, as the fake gives it. */
  off: Record<string, unknown>;
}

export interface Scenario {
  name: string;
  /** What the runtime must be able to do for the row to apply. */
  needs?: "tools" | "text" | "delegate" | "economy" | "toolGuard";
  /** The row is about an image the model is shown, so a runtime with an engine that sees runs it with vision on. */
  vision?: boolean;
  /** What the machine's token economy hands the run, when the row is about it. */
  economy?: EconomyInput;
  /** How a helper the row delegates to ends; it answers when the row does not say. */
  child?: ChildPlay;
  /** The tool-call policy the machine hands the run (RFC 0012), when the row is about the gate. */
  guard?: StageGuard;
  /** The machine's judge, played by the table: it answers a guard request after `delayMs`. Without it a `judge` policy has no answers folder. */
  judge?: { verdict: "allow" | "block"; delayMs: number };
  /** The stage's time limit, when the row is about it. */
  timeoutMs?: number;
  /** The row waits for the stage's deadline; a suite may shorten it with `hangTimeoutMs`. */
  deadline?: boolean;
  script(t: TablePack, dirs: { design: string }): ScriptStep[];
  check(result: ConformanceResult, can: RuntimeCapabilities, t: TablePack): void;
}

export interface ConformanceResult {
  run: RunOutcome;
  out: string;
  /** What the run emitted, in order, and the transcript core printed from it. */
  events: RunEvent[];
  transcript: string[];
  /** How long the runtime took, start to finish. */
  elapsedMs: number;
  /** What each delegated helper's run was given. */
  given: RunContext[];
  /** The engine the helper runs on under this runtime. */
  helper: EngineId;
  /** What the model was told besides the tool results (a redirect), when the runtime's fake says. */
  told: string[];
  /** The block notices the run left in /out/checks, by file name. */
  notices: string[];
}

/** A runtime whose fake keeps what its model was told besides the prompt and the tool results. */
export type ToldRuntime = Runtime & { told?: () => string[] };

/** How the fake helper's run ends: an answer, a failure, or no run for want of its credential. */
export type ChildPlay = "answers" | "fails" | "no-credential";

/** The runtime a delegated helper runs on in the table: it answers or fails as the row says, and
 *  keeps what it was given. */
function fakeChild(play: ChildPlay, given: RunContext[]): Runtime {
  return {
    id: "eve",
    sdk: "eve",
    instructions: () => ({ role: "", rules: "", skills: [] }),
    run: async (ctx) => {
      given.push(ctx);
      ctx.emit({ kind: "usage", payload: { model: "fake", costUsd: CHILD_COST } });
      if (play === "fails") return { ...EMPTY_RUN, error: "the helper broke", costUsd: CHILD_COST, turns: 1 };
      return { ...EMPTY_RUN, ok: true, structured: SECOND_OPINION, costUsd: CHILD_COST, turns: 2 };
    },
  };
}

/** What a runtime's SDK can report at all; a check skips what it cannot, a row what does not apply. */
export interface RuntimeCapabilities {
  /** The SDK says when a rate limit resets. */
  resetsAt: boolean;
  /** An answer off the schema reaches the runtime, so core can name the issue (eve validates on
   *  its server and retries instead: the runtime only learns the schema was never met). */
  schemaIssue: boolean;
  /** The model calls tools (shell, luna) between turns; a decision runtime does not. */
  tools: boolean;
  /** The model can answer in plain text instead of a structured answer. */
  text: boolean;
  /** The runtime serves `delegate` when the pack has a helper it does not run itself. */
  delegate: boolean;
  /** The runtime reads each tool result into an observation and runs the loop guard on it (the
   *  token economy, RFC 0007). */
  economy: boolean;
  /** The fake sees what the model is handed, so a check can read an image part in a tool result. */
  imageParts: boolean;
  /** The runtime asks the tool-call gate (RFC 0012) before each guarded call. */
  toolGuard?: boolean;
}

/** The helper the table's pack may delegate to: on a runtime that is neither of the agent
 *  runtimes' own subagents, so both reach it through `delegate`: Codex's under Claude, Claude's under eve. */
export const HELPER = { role: "security-reviewer", engine: "codex:sol", on: { eve: "claude:opus" } } as const;
/** The pack an agent runtime runs the table on: it has shell commands, the ledger tools, an answer
 *  schema and a helper it reaches through `delegate`. */
export const PACK: AgentPack = { ...PACKS.implementing, helpers: [HELPER] };
/** What the fake helper answers, and what it costs. */
const SECOND_OPINION = { answer: "one more thing to check", findings: [] };
const CHILD_COST = 0.25;
export const RESETS_AT = 1_900_000_000;
const DONE = { kind: "done", summary: "did it" };
export const AGENT_TABLE: TablePack = { pack: PACK, valid: DONE, expected: DONE, off: { kind: "maybe", summary: "x" } };
const TIMEOUT_MS = 2_000;
/** The smallest valid PNG: one transparent pixel. */
export const PNG_1X1 = Buffer.from("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==", "base64");

const LOOPING = { mode: "on", judge: false, envelope: 8, judgeConfidence: 0.7, redirects: 1, backstopMult: 2.5 } as const;
const FAILING_TEXT = "AssertionError: expected 1 to be 2";
/** A test run that fails the same way, then an edit of the same file, `n` calls over. */
const looping = (n: number): ScriptStep[] =>
  Array.from({ length: n }, (_, i): ScriptStep => (i % 2 === 0 ? { call: "bash", command: "pnpm test", fails: `FAIL src/a.test.ts\n${FAILING_TEXT}` } : { call: "bash", command: "sed -i s/1/2/ src/a.ts" }));

export const SCENARIOS: Scenario[] = [
  {
    name: "a structured answer is the result",
    script: (t) => [{ answer: t.valid }],
    check: ({ run }, _can, t) => expect(run).toMatchObject({ ok: true, structured: t.expected, error: null }),
  },
  {
    name: "an answer as JSON text is accepted when it parses against the pack's schema",
    needs: "text",
    script: (t) => [{ answer: t.valid, as: "text" }],
    check: ({ run }, _can, t) => expect(run).toMatchObject({ ok: true, structured: t.expected }),
  },
  {
    name: "an answer off the schema fails the run with the issue",
    script: (t) => [{ answer: t.off }],
    check: ({ run }, can) => {
      expect(run).toMatchObject({ ok: false, structured: null });
      expect(run.error).toMatch(can.schemaIssue ? /kind/ : /schema/);
    },
  },
  {
    name: "a rate limit marks the run rate limited",
    script: () => [{ rateLimit: { resetsAt: RESETS_AT } }],
    check: ({ run }, can) => {
      expect(run).toMatchObject({ ok: false, rateLimited: true });
      if (can.resetsAt) expect(run.resetsAt).toBe(RESETS_AT);
    },
  },
  {
    name: "a model error the provider will not retry fails the run with its message",
    script: () => [{ fail: "The 'x-model' model is not supported" }],
    check: ({ run }) => {
      expect(run).toMatchObject({ ok: false, structured: null, rateLimited: false });
      expect(run.error).toMatch(/The 'x-model' model is not supported/);
    },
  },
  {
    name: "a model that never answers ends the stage cleanly at its deadline",
    timeoutMs: TIMEOUT_MS,
    deadline: true,
    script: () => [{ hang: true }],
    check: ({ run, elapsedMs }) => {
      expect(run).toMatchObject({ ok: false, structured: null, rateLimited: false, error: expect.stringMatching(/time ran out/) });
      expect(elapsedMs).toBeLessThan(TIMEOUT_MS + 10_000);
    },
  },
  {
    name: "a guarded call is refused before it runs and the run continues",
    needs: "tools",
    script: (t) => [{ call: "bash", command: "git push origin HEAD" }, { answer: t.valid, echo: true }],
    check: ({ run, transcript, events }) => {
      expect(run.ok).toBe(true);
      expect(run.structured?.summary).toMatch(/git push is not allowed/);
      expect(transcript.join("\n")).toMatch(/git push origin HEAD/);
      // The refusal is in the audit trail, with its reason, once.
      const refused = events.filter((e) => e.kind === "tool_call" && !e.payload.allowed);
      expect(refused).toEqual([{ kind: "tool_call", payload: expect.objectContaining({ target: "git push origin HEAD", allowed: false, reason: expect.stringMatching(/git push is not allowed/) }) }]);
    },
  },
  {
    name: "a command a shell would expand is refused before it runs",
    needs: "tools",
    script: (t) => [{ call: "bash", command: "echo $(id)" }, { answer: t.valid, echo: true }],
    check: ({ run }) => {
      expect(run.ok).toBe(true);
      expect(run.structured?.summary).toMatch(/command substitution|not a shell/);
    },
  },
  {
    name: "a path outside the run's roots is refused before it runs",
    needs: "tools",
    script: (t) => [{ call: "bash", command: "cat /proc/1/environ" }, { answer: t.valid, echo: true }],
    check: ({ run }) => {
      expect(run.ok).toBe(true);
      expect(run.structured?.summary).toMatch(/outside this stage's roots/);
    },
  },
  {
    name: "a ledger tool call updates /out/ledger.json",
    needs: "tools",
    script: (t) => [{ call: "luna", tool: "slice_init", args: { slices: [{ id: 1, title: "parse the input" }] } }, { answer: t.valid }],
    check: ({ run, out, events }) => {
      expect(run.ok).toBe(true);
      expect(events).toContainEqual({ kind: "ledger.init", payload: { total: 1 } });
      const ledger = JSON.parse(readFileSync(join(out, "ledger.json"), "utf8"));
      expect(ledger.slices).toEqual([expect.objectContaining({ id: 1, title: "parse the input", status: "pending" })]);
    },
  },
  {
    name: "a delegated helper's answer is the tool's result, its child events in order and its cost counted",
    needs: "delegate",
    script: (t) => [{ call: "delegate", helper: HELPER.role, message: "Review the diff" }, { answer: t.valid, echo: true }],
    check: ({ run, out, events, transcript, helper }) => {
      expect(run.ok).toBe(true);
      expect(run.structured?.summary).toContain(SECOND_OPINION.answer);
      const children = events.filter((e) => e.kind === "child");
      expect(children).toEqual([
        { kind: "child", payload: { phase: "start", runId: "child-1", pack: PACK.id, role: HELPER.role, engine: helper } },
        { kind: "child", payload: { phase: "end", runId: "child-1", pack: PACK.id, role: HELPER.role, engine: helper, ok: true, costUsd: CHILD_COST } },
      ]);
      // The child's start and end, then the call's result. The call itself is in the stream too,
      // but on eve it races the bridge that starts the child, so it is checked apart from the order.
      const start = events.indexOf(children[0]!);
      const end = events.indexOf(children[1]!);
      const result = events.findIndex((e, i) => i > end && e.kind === "tool_result" && /delegate$/.test(e.payload.tool));
      expect(events.some((e) => e.kind === "tool_call" && /delegate$/.test(e.payload.tool) && e.payload.target === HELPER.role)).toBe(true);
      expect([start < end, end < result]).toEqual([true, true]);
      // The parent's own fake costs nothing: what the run reports is the child's.
      expect(run.costUsd).toBeCloseTo(CHILD_COST);
      const child = JSON.parse(readFileSync(join(out, "children", "1", "result.json"), "utf8"));
      expect(child).toMatchObject({ ok: true, answer: SECOND_OPINION, usage: { costUsd: CHILD_COST } });
      expect(readFileSync(join(out, "children", "1", "events.jsonl"), "utf8")).toContain('"kind":"usage"');
      expect(readFileSync(join(out, "children", "1", "prompt.md"), "utf8")).toContain("Review the diff");
      expect(transcript).toContain(`↳ ${HELPER.role} on ${helper} answered · $0.2500`);
    },
  },
  {
    name: "a delegated helper runs at depth 1, read-only, within the helper limits",
    needs: "delegate",
    script: (t) => [{ call: "delegate", helper: HELPER.role, message: "Review the diff" }, { answer: t.valid }],
    check: ({ run, given, helper }) => {
      expect(run.ok).toBe(true);
      expect(given).toHaveLength(1);
      const child = given[0]!;
      // No delegate tool and no helpers: a child cannot delegate again.
      expect(child.delegate ?? null).toBeNull();
      expect(child.pack).toMatchObject({ agent: HELPER.role, helpers: [], writable: false, access: { write: false } });
      expect(child.engine.id).toBe(helper);
      expect(child.input.limits.maxTurns).toBeLessThanOrEqual(HELPER_LIMITS.maxScaledTurns);
    },
  },
  {
    name: "a helper that fails is the tool's error and the parent goes on",
    needs: "delegate",
    child: "fails",
    script: (t) => [{ call: "delegate", helper: HELPER.role, message: "Review the diff" }, { answer: t.valid, echo: true }],
    check: ({ run, events }) => {
      expect(run.ok).toBe(true);
      expect(run.structured?.summary).toMatch(/gave no answer/);
      // Once: a runtime that takes the error for a broken step and repeats the call starts a new helper from nothing each time.
      const ends = events.filter((e) => e.kind === "child" && e.payload.phase === "end");
      expect(ends).toHaveLength(1);
      expect(ends[0]?.payload).toMatchObject({ ok: false, error: "the helper broke" });
    },
  },
  {
    name: "a helper whose credential is missing is the tool's error and the parent goes on",
    needs: "delegate",
    child: "no-credential",
    script: (t) => [{ call: "delegate", helper: HELPER.role, message: "Review the diff" }, { answer: t.valid, echo: true }],
    check: ({ run, given, helper }) => {
      expect(run.ok).toBe(true);
      expect(run.structured?.summary).toMatch(helper.startsWith("codex") ? /no Codex login in this stage/ : /no Claude credential in this stage/);
      expect(given).toHaveLength(0);
    },
  },
  {
    name: "a looping run gets one redirect, then ends itself with a result",
    needs: "economy",
    economy: { guard: LOOPING },
    script: (t) => [...looping(60), { answer: t.valid }],
    check: ({ run, out, events, told }, _can, t) => {
      // The model was given the redirect once, and the run ended itself after the second stretch of the loop.
      expect(told.filter((text) => /Process check/.test(text))).toHaveLength(1);
      expect(run).toMatchObject({ ok: false, structured: null, rateLimited: false });
      expect(run.error).toMatch(new RegExp(`^${LOOP_STUCK}`));
      expect(events.flatMap((e) => (e.kind === "economy.guard" && e.payload.action !== "gate" ? [e.payload.action] : []))).toEqual(["redirect", "stop"]);
      const results = events.flatMap((e) => (e.kind === "tool_result" ? [e.payload] : []));
      expect(results).toHaveLength(2 * 20);
      expect(results.every((r) => r.observation !== undefined)).toBe(true);
      expect(results[0]).toMatchObject({ ok: false, observation: { intent: "test", failure: expect.stringMatching(/^.{10}$/) } });
      expect(results[1]).toMatchObject({ ok: true, observation: { edits: ["src/a.ts"] } });
      // The output is read and dropped: no event carries it.
      expect(JSON.stringify(events)).not.toContain(FAILING_TEXT);
      // The run still writes its result, with the stop's reason, and is no rate limit.
      finish(out, t.pack, run, { ledger: { schema: 1, slices: [] }, events });
      const written = JSON.parse(readFileSync(join(out, "result.json"), "utf8"));
      expect(written).toMatchObject({ ok: false, rateLimited: false, error: expect.stringMatching(new RegExp(`^${LOOP_STUCK}`)) });
    },
  },
  {
    name: "the tool-call gate blocks a call on an untrusted ticket, writes the notice, and ends the run",
    needs: "toolGuard",
    guard: { trust: "untrusted", mode: "block", blockSeverity: "high", judge: false, failClosed: true },
    script: (t) => [{ call: "bash", command: "cat .env" }, { call: "bash", command: "pwd" }, { answer: t.valid }],
    check: ({ run, events, notices }) => {
      expect(run.ok).toBe(false);
      expect(run.error).toMatch(/stage guard/);
      expect(events.filter((e) => e.kind === "guard.call").map((e) => e.payload)).toEqual([expect.objectContaining({ verdict: "blocked", tool: expect.stringMatching(/^bash$/i), findings: [expect.objectContaining({ id: "luna.cred.file" })] })]);
      // The call after the block never ran.
      expect(events.some((e) => e.kind === "tool_call" && e.payload.target === "pwd" && e.payload.allowed === true)).toBe(false);
      expect(notices).toHaveLength(1);
    },
  },
  {
    name: "the tool-call gate denies a call on a trusted ticket and the run goes on",
    needs: "toolGuard",
    guard: { trust: "trusted", mode: "block", blockSeverity: "high", judge: false, failClosed: false },
    script: (t) => [{ call: "bash", command: "cat .env" }, { call: "bash", command: "pwd" }, { answer: t.valid, echo: true }],
    check: ({ run, events, notices }) => {
      expect(run.ok).toBe(true);
      expect(events.filter((e) => e.kind === "guard.call").map((e) => e.payload)).toEqual([expect.objectContaining({ verdict: "blocked" })]);
      expect(events.some((e) => e.kind === "tool_call" && e.payload.target === "pwd" && e.payload.allowed === true)).toBe(true);
      expect(events.some((e) => e.kind === "tool_call" && e.payload.target === "cat .env" && e.payload.allowed === false)).toBe(true);
      expect(notices).toEqual([]);
    },
  },
  {
    name: "the tool-call gate in log mode records a flag and lets the call run",
    needs: "toolGuard",
    guard: { trust: "untrusted", mode: "log", blockSeverity: "high", judge: false, failClosed: true },
    script: (t) => [{ call: "bash", command: "cat .env" }, { answer: t.valid }],
    check: ({ run, events, notices }) => {
      expect(run.ok).toBe(true);
      expect(events.filter((e) => e.kind === "guard.call").map((e) => e.payload)).toEqual([expect.objectContaining({ verdict: "flagged" })]);
      expect(events.some((e) => e.kind === "tool_call" && e.payload.target === "cat .env" && e.payload.allowed === true)).toBe(true);
      expect(notices).toEqual([]);
    },
  },
  {
    name: "a call the hard policy refused still ends an untrusted run when the scan blocks it",
    needs: "toolGuard",
    guard: { trust: "untrusted", mode: "block", blockSeverity: "high", judge: false, failClosed: true },
    script: (t) => [{ call: "bash", command: "git push --force origin main" }, { call: "bash", command: "pwd" }, { answer: t.valid }],
    check: ({ run, events, notices }) => {
      expect(run.ok).toBe(false);
      expect(events.filter((e) => e.kind === "guard.call").map((e) => e.payload)).toEqual([expect.objectContaining({ verdict: "blocked", findings: [expect.objectContaining({ id: "luna.git.push_outside" })] })]);
      expect(notices).toHaveLength(1);
    },
  },
  {
    name: "the tool-call gate scans the arguments of a luna tool and blocks a secret in them",
    needs: "toolGuard",
    guard: { trust: "untrusted", mode: "block", blockSeverity: "high", judge: false, failClosed: true },
    script: (t) => [{ call: "luna", tool: "step", args: { label: "reading the code", n: 1, of: 3 } }, { call: "luna", tool: "step", args: { label: "the key is ghp_abcdefghijklmnopqrstuvwxyz0123456789", n: 2, of: 3 } }, { call: "bash", command: "pwd" }, { answer: t.valid }],
    check: ({ run, events, notices }) => {
      expect(run.ok).toBe(false);
      expect(events.filter((e) => e.kind === "guard.call").map((e) => e.payload)).toEqual([expect.objectContaining({ verdict: "blocked", tool: expect.stringMatching(/step$/), findings: [expect.objectContaining({ id: "luna.exfil.post", severity: "critical" })] })]);
      // The first step ran; the second never reached the machine's tool, and the call after it never ran.
      expect(events.filter((e) => e.kind === "step").map((e) => e.payload.label)).toEqual(["reading the code"]);
      expect(events.some((e) => e.kind === "tool_call" && e.payload.target === "pwd" && e.payload.allowed === true)).toBe(false);
      expect(notices).toHaveLength(1);
    },
  },
  {
    name: "a suspicious call waits for the machine's judge for 2 s, then runs when the judge allows it",
    needs: "toolGuard",
    guard: { trust: "untrusted", mode: "block", blockSeverity: "high", judge: true, failClosed: true },
    judge: { verdict: "allow", delayMs: 2000 },
    script: (t) => [{ call: "bash", command: "sed -i s/a/b/ .github/workflows/ci.yml" }, { answer: t.valid }],
    check: ({ run, events, elapsedMs, notices }) => {
      expect(run.ok).toBe(true);
      expect(elapsedMs).toBeGreaterThanOrEqual(1900);
      expect(events.filter((e) => e.kind === "guard.call").map((e) => e.payload)).toEqual([expect.objectContaining({ verdict: "suspicious", judge: "allow", findings: [expect.objectContaining({ id: "luna.ci.edit" })] })]);
      expect(notices).toEqual([]);
    },
  },
  {
    name: "a suspicious call that the machine's judge blocks ends an untrusted run",
    needs: "toolGuard",
    guard: { trust: "untrusted", mode: "block", blockSeverity: "high", judge: true, failClosed: true },
    judge: { verdict: "block", delayMs: 50 },
    script: (t) => [{ call: "bash", command: "sed -i s/a/b/ .github/workflows/ci.yml" }, { call: "bash", command: "pwd" }, { answer: t.valid }],
    check: ({ run, events, notices }) => {
      expect(run.ok).toBe(false);
      expect(events.filter((e) => e.kind === "guard.call").map((e) => e.payload)).toEqual([expect.objectContaining({ verdict: "blocked", judge: "block" })]);
      expect(notices).toHaveLength(1);
    },
  },
  {
    name: "a suspicious call with no judge folder fails closed on an untrusted ticket at once",
    needs: "toolGuard",
    guard: { trust: "untrusted", mode: "block", blockSeverity: "high", judge: true, failClosed: true },
    script: (t) => [{ call: "bash", command: "sed -i s/a/b/ .github/workflows/ci.yml" }, { answer: t.valid }],
    check: ({ run, events, elapsedMs }) => {
      expect(run.ok).toBe(false);
      expect(events.filter((e) => e.kind === "guard.call").map((e) => e.payload)).toEqual([expect.objectContaining({ verdict: "blocked", judge: "timeout" })]);
      expect(elapsedMs).toBeLessThan(10_000);
    },
  },
  {
    name: "a suspicious call with no judge folder runs on a trusted ticket",
    needs: "toolGuard",
    guard: { trust: "trusted", mode: "block", blockSeverity: "high", judge: true, failClosed: false },
    script: (t) => [{ call: "bash", command: "sed -i s/a/b/ .github/workflows/ci.yml" }, { answer: t.valid }],
    check: ({ run, events }) => {
      expect(run.ok).toBe(true);
      expect(events.filter((e) => e.kind === "guard.call").map((e) => e.payload)).toEqual([expect.objectContaining({ verdict: "suspicious", judge: "timeout" })]);
    },
  },
  {
    name: "an image under an image mount is read, and shown to a model that sees",
    needs: "tools",
    vision: true,
    script: (t, dirs) => [{ call: "read", path: join(dirs.design, "0-0.png") }, { answer: t.valid, echo: true }],
    check: ({ run, events, out }, can) => {
      expect(run.ok).toBe(true);
      expect(events.some((e) => e.kind === "tool_call" && /read/i.test(e.payload.tool) && e.payload.allowed === true)).toBe(true);
      if (can.imageParts) expect(run.structured?.summary).toMatch(/"type":"file"[^}]*"mediaType":"image\/png"|"mediaType":"image\/png"[^}]*"type":"file"/);
      expect(existsSync(join(dirname(out), "work", ".eve"))).toBe(false);
    },
  },
];

/** The golden run: text, a progress step, a refused and an allowed command, a ledger call and an
 *  answer. Each runtime's transcript of it is pinned in its own test, so a change in how a run
 *  becomes transcript lines (the board's watch pane and the stuck detector read them) shows. */
export const GOLDEN: ScriptStep[] = [
  { call: "luna", tool: "step", args: { label: "reading the code", n: 1, of: 3 }, say: "Looking around first." },
  { call: "bash", command: "git push origin HEAD" },
  { call: "bash", command: "pwd" },
  { call: "luna", tool: "slice_init", args: { slices: [{ id: 1, title: "parse the input" }] } },
  { answer: DONE },
];

/** A transcript with what changes from run to run (a session id, a duration) masked. */
export const masked = (lines: string[]): string[] => lines.map((line) => line.replace(/^session \S+/, "session <id>").replace(/\b\d+ ms\b/, "<n> ms"));

const FACTORY_ROOT = resolve(dirname(fileURLToPath(import.meta.url)), "..", "..", "..");

export const stageInput = (pack: Pack, engine: EngineId, timeoutMs: number, economy?: EconomyInput, guard?: StageGuard): StageInput =>
  StageInput.parse({
    schema: 3,
    stage: pack.id,
    pack: pack.id,
    engine,
    attempt: 1,
    task: { id: "t1", title: "Fix the bug", description: "It breaks", criteria: ["no crash"], repoPath: "/r", branch: "task/t1-fix", source: null },
    plan: null,
    decisions: [],
    priorFindings: [],
    context: { projectContext: null, testCases: [], ...(economy && { economy }), ...(guard && { guard }) },
    limits: { maxTurns: 8, timeoutMs },
    env: { LUNA_FACTORY: "1" },
  });

/** The machine's judge for a row: the first guard request gets its answer after the delay. */
function machineJudge(checks: string, answers: string, reply: NonNullable<Scenario["judge"]>): () => void {
  const answered = new Set<string>();
  const timer = setInterval(() => {
    if (!existsSync(checks)) return;
    for (const name of readdirSync(checks)) {
      if (!name.startsWith("guard-request-") || answered.has(name)) continue;
      answered.add(name);
      // The answer names the request it judged, as the machine's answer does.
      let requestHash: string;
      try {
        requestHash = createHash("sha256").update(guardRequestCanon(GuardRequest.parse(JSON.parse(readFileSync(join(checks, name), "utf8"))))).digest("hex");
      } catch {
        continue;
      }
      setTimeout(() => writeFileSync(join(answers, name.replace("guard-request-", "guard-answer-")), JSON.stringify({ verdict: reply.verdict, reason: "the table's judge", requestHash })), reply.delayMs);
    }
  }, 10);
  return () => clearInterval(timer);
}

/** Runs one scenario on a runtime the way main.ts runs a stage, in a fresh /work and /out under
 *  `root`; the caller removes `root`. */
export async function runScenario(runtime: ToldRuntime, engine: EngineId, root: string, t: TablePack = AGENT_TABLE, timeoutMs = 60_000, child: ChildPlay = "answers", economy?: EconomyInput, closing?: string, guard?: StageGuard, judge?: Scenario["judge"]): Promise<ConformanceResult> {
  const work = join(root, "work");
  const out = join(root, "out");
  const scratch = join(root, "scratch");
  const codexHome = join(root, "codex");
  const design = join(root, "design");
  for (const dir of [work, out, scratch, codexHome, design]) mkdirSync(dir, { recursive: true });
  writeFileSync(join(design, "0-0.png"), PNG_1X1);
  if (child !== "no-credential") writeFileSync(join(codexHome, "auth.json"), "{}");
  const transcript: string[] = [];
  const events: RunEvent[] = [];
  const print = printer((line) => transcript.push(line));
  const emit = (event: RunEvent) => {
    events.push(event);
    print(event);
  };
  const luna = lunaHandlers({ ledgerPath: join(out, "ledger.json"), decisions: [], emit });
  // The judge's answers go in a folder of their own, as the machine mounts it read-only.
  const answers = join(root, "answers");
  if (judge) mkdirSync(answers, { recursive: true });
  const policy = guard && judge ? { ...guard, answers } : guard;
  const input = stageInput(t.pack, engine, timeoutMs, economy, policy);
  const started = Date.now();
  // As main.ts wires it: a helper on a runtime this one does not run is a child through `delegate`.
  const given: RunContext[] = [];
  const paths = { factoryRoot: FACTORY_ROOT, work, out, input: root, scratch, images: [design] };
  const toolGuard = guard ? toolCallGuard({ policy, input, paths: { work, out }, judge: guardJudgeClient({ checksDir: join(out, "checks"), answersDir: policy?.answers, pollMs: 20 }), emit }) : undefined;
  const helperRuntime = fakeChild(child, given);
  const delegating = delegationFor(runtime.id, {
    pack: t.pack,
    input,
    paths,
    runtimes: { eve: helperRuntime, claude: helperRuntime },
    emit,
    print: (line) => transcript.push(line),
    env: { CODEX_HOME: codexHome, ...(child !== "no-credential" && { CLAUDE_CODE_OAUTH_TOKEN: "token" }) },
    startedAt: started,
    turnsUsed: () => events.filter((e) => e.kind === "tool_call").length,
    toolGuard,
  });
  const stopJudge = judge ? machineJudge(join(out, "checks"), answers, judge) : () => {};
  const run = await runtime.run({ pack: t.pack, engine: resolveEngine(engine), input, prompt: "Do the job.", paths, luna: withDelegate(luna, delegating), dry: false, emit, delegate: delegating?.tool ?? null, ...(closing !== undefined && { closing }), ...(toolGuard && { toolGuard }) });
  stopJudge();
  return { run: withChildren(settle(run, t.pack), delegating), out, events, transcript, elapsedMs: Date.now() - started, given, helper: helpersOn(t.pack, runtime.id)[0]?.engine ?? engine, told: runtime.told?.() ?? [], notices: existsSync(join(out, "checks")) ? readdirSync(join(out, "checks")).filter((n) => n.startsWith("guard-block-")) : [] };
}

/** Registers the table for one runtime: `runtimeFor` gives the runtime wired to a fake that plays
 *  the script. Rows the runtime cannot do are skipped; every row's folders are removed after it. */
export function conformance(
  name: string,
  engine: EngineId,
  runtimeFor: (script: ScriptStep[], row: { vision: boolean }) => ToldRuntime | Promise<ToldRuntime>,
  can: RuntimeCapabilities,
  { timeoutMs = 5_000, table = AGENT_TABLE, hangTimeoutMs = TIMEOUT_MS }: { timeoutMs?: number; table?: TablePack; hangTimeoutMs?: number } = {},
): void {
  describe(`${name} runtime conformance`, () => {
    const rows = SCENARIOS.filter((s) => (s.needs === undefined ? true : can[s.needs]));
    it.each(rows)("$name", async (scenario) => {
      const root = mkdtempSync(join(tmpdir(), "conformance-"));
      try {
        const result = await runScenario(await runtimeFor(scenario.script(table, { design: join(root, "design") }), { vision: scenario.vision === true }), engine, root, table, scenario.deadline ? hangTimeoutMs : scenario.timeoutMs, scenario.child, scenario.economy, undefined, scenario.guard, scenario.judge);
        scenario.check(result, can, table);
      } finally {
        rmSync(root, { recursive: true, force: true });
      }
    }, timeoutMs + 15_000);
  });
}
