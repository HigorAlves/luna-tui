// The delegate tool apart from any runtime: which helpers it serves, what it refuses before a child
// starts, and the budget a child gets. The table (runtimes/conformance/) runs it through each runtime.
import { type EconomyInput, HELPER_LIMITS, PACKS, type RunEvent, StageInput } from "@hardness/contracts";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { afterEach, beforeEach, describe, expect, it } from "vitest";

import { toolCallGuard, type ToolCallGuard } from "../../guards/tool-guard.ts";
import { delegatedHelpers, delegation, delegationFor, missingCredential, withChildren, withDelegate } from "../delegate.ts";
import { EMPTY_RUN, type RunOutcome } from "../output.ts";
import type { RunContext, Runtime } from "../runtime.ts";

const FACTORY_ROOT = resolve(dirname(fileURLToPath(import.meta.url)), "..", "..", "..", "..");
const HELPER = { role: "security-reviewer", engine: "codex:sol" } as const;
const PACK = { ...PACKS.verifying, helpers: [HELPER] };

const input = (limits = { maxTurns: 40, timeoutMs: 20 * 60_000 }, economy?: EconomyInput) =>
  StageInput.parse({
    schema: 3,
    stage: "verifying",
    pack: "verifying",
    attempt: 1,
    task: { id: "t1", title: "t", description: "", criteria: [], repoPath: "/r", branch: "task/t1", source: null },
    plan: null,
    decisions: [],
    priorFindings: [],
    context: { projectContext: null, ...(economy ? { economy } : {}) },
    limits,
    env: {},
  });

let root: string;
let codexHome: string;
beforeEach(() => {
  root = mkdtempSync(join(tmpdir(), "delegate-"));
  codexHome = join(root, "codex");
  mkdirSync(codexHome);
  writeFileSync(join(codexHome, "auth.json"), "{}");
});
afterEach(() => rmSync(root, { recursive: true, force: true }));

/** A helper runtime that answers and keeps what it was given. */
const answering = (given: RunContext[], outcome?: Partial<RunOutcome>): Runtime => ({
  id: "eve",
  sdk: "eve",
  instructions: () => ({ role: "", rules: "", skills: [] }),
  run: async (ctx) => {
    given.push(ctx);
    return { ...EMPTY_RUN, ok: true, structured: { answer: `ok ${given.length}` }, turns: 3, costUsd: 0.5, ...outcome };
  },
});

function delegating(over: { toolGuard?: ToolCallGuard; limits?: { maxTurns: number; timeoutMs: number }; turnsUsed?: number; startedAt?: number; env?: NodeJS.ProcessEnv; economy?: EconomyInput; outcome?: Partial<RunOutcome> } = {}) {
  const given: RunContext[] = [];
  const events: RunEvent[] = [];
  const d = delegation({
    pack: PACK,
    helpers: [HELPER],
    input: input(over.limits, over.economy),
    paths: { factoryRoot: FACTORY_ROOT, work: root, out: join(root, "out"), input: root },
    runtimes: { eve: answering(given, over.outcome) },
    emit: (e) => events.push(e),
    env: over.env ?? { CODEX_HOME: codexHome },
    startedAt: over.startedAt ?? Date.now(),
    turnsUsed: () => over.turnsUsed ?? 0,
    toolGuard: over.toolGuard,
  });
  return { d, given, events };
}

describe("delegate", () => {
  it("serves on Claude or eve only the helpers on another runtime, and nothing for a pack without one", () => {
    const pack = { ...PACKS.reviewing, helpers: [...PACKS.reviewing.helpers, HELPER] };
    expect(delegatedHelpers(pack, "claude")).toEqual([HELPER]);
    // On eve a helper on an eve engine is a native subagent, not `delegate`'s; one on Claude's is.
    expect(delegatedHelpers(pack, "eve")).toEqual(PACKS.reviewing.helpers);
    expect(delegatedHelpers({ ...pack, helpers: [HELPER] }, "eve")).toEqual([]);
    expect(delegatedHelpers(pack, "jev")).toEqual(pack.helpers);
    expect(delegatedHelpers(PACKS.reviewing, "claude")).toEqual([]);
    // A helper's engine follows the runtime: a second opinion on Claude's stage is Codex's, on eve's Claude's.
    expect(delegatedHelpers(PACKS.verifying, "claude")).toEqual([{ role: "second-opinion", engine: "codex:sol" }]);
    expect(delegatedHelpers(PACKS.verifying, "eve")).toEqual([{ role: "second-opinion", engine: "claude:opus" }, { role: "migration-reviewer", engine: "claude:sonnet" }, { role: "iac-reviewer", engine: "claude:sonnet" }]);
    expect(delegatedHelpers(PACKS.triage, "claude")).toEqual([]);
    expect(delegatedHelpers(PACKS.triage, "eve")).toEqual([]);
    expect(delegatedHelpers(PACKS.triage_signals, "jev")).toEqual([]);
    const options = { input: input(), paths: { factoryRoot: FACTORY_ROOT, work: root, out: root, input: root }, runtimes: {}, emit: () => {}, startedAt: 0, turnsUsed: () => 0 };
    expect(delegationFor("claude", { ...options, pack: PACKS.reviewing })).toBeNull();
    expect(delegationFor("claude", { ...options, pack })?.tool.description).toMatch(/- security-reviewer \(codex:sol\): Reviews a change for security/);
  });

  it("finds an engine's credential in the container the way its runtime would", () => {
    expect(missingCredential("codex:sol", { CODEX_HOME: codexHome })).toBeNull();
    expect(missingCredential("codex:sol", { CODEX_HOME: join(root, "nowhere") })).toBe("no Codex login in this stage");
    expect(missingCredential("claude:opus", { CLAUDE_CODE_OAUTH_TOKEN: "t" })).toBeNull();
    expect(missingCredential("claude:opus", {})).toBe("no Claude credential in this stage");
    expect(missingCredential("openai:sol", {})).toBe("no OpenAI key in this stage");
  });

  it("runs each call as the next child, in its own folder, on the helper's own turns, whatever the parent has used", async () => {
    // The parent has used every turn it was given (it spends them reading before it asks): a helper still gets its own budget.
    const { d, given, events } = delegating({ turnsUsed: 40 });
    expect(await d.call({ helper: HELPER.role, message: "first" })).toEqual({ answer: "ok 1" });
    expect(await d.call({ helper: HELPER.role, message: "second" })).toEqual({ answer: "ok 2" });
    expect(given.map((c) => c.input.limits.maxTurns)).toEqual([HELPER_LIMITS.maxTurns, HELPER_LIMITS.maxTurns]);
    expect(given[0]!.input.limits.timeoutMs).toBe(10 * 60_000);
    expect(given.map((c) => c.paths.out)).toEqual([join(root, "out", "children", "1"), join(root, "out", "children", "2")]);
    expect(readFileSync(join(root, "out", "children", "2", "prompt.md"), "utf8")).toContain("second");
    expect(events.map((e) => (e.kind === "child" ? `${e.payload.phase} ${e.payload.runId}` : e.kind))).toEqual(["start child-1", "end child-1", "start child-2", "end child-2"]);
    expect(d.spent).toEqual({ costUsd: 1, turns: 6 });
    expect(withChildren({ ...EMPTY_RUN, costUsd: 2 }, d).costUsd).toBe(3);
    expect(withChildren({ ...EMPTY_RUN, costUsd: null }, d).costUsd).toBe(1);
  });

  it("gives a helper none of the parent's economy: no guard, no mask, no facts, and no judge", async () => {
    const economy: EconomyInput = {
      guard: { mode: "on", judge: true, envelope: 10, judgeConfidence: 0.7, redirects: 1, backstopMult: 2.5 },
      facts: ["pnpm is the package manager here."],
      mask: { web: true, skills: ["review"], luna: ["step"] },
    };
    const { d, given } = delegating({ economy });
    await d.call({ helper: HELPER.role, message: "m" });
    expect(given).toHaveLength(1);
    expect(given[0]!.input.context.economy).toBeUndefined();
    expect(given[0]!.input.context.projectContext).toBeNull();
    expect(given[0]!.judge).toBeUndefined();
  });

  it("gives a helper the parent's tool-call guard and policy, so a block in a helper ends the parent's run", async () => {
    const toolGuard = toolCallGuard({ policy: { trust: "untrusted", mode: "block", blockSeverity: "high", judge: false, failClosed: true }, input: input(), paths: { work: "/work", out: "/out" }, judge: null, emit: () => {} });
    const { d, given } = delegating({ toolGuard });
    await d.call({ helper: HELPER.role, message: "m" });
    expect(given[0]!.toolGuard).toBe(toolGuard);
  });

  it("starts no child without the time for one, says what to do, and answers every later request at once with the same refusal and nothing written", async () => {
    const late = delegating({ limits: { maxTurns: 40, timeoutMs: 5 * 60_000 }, startedAt: Date.now() - 4 * 60_000 });
    const refusal = await late.d.call({ helper: HELPER.role, message: "m" });
    expect(refusal).toEqual({ error: expect.stringMatching(/s left, not enough for a helper.*do not ask again/s) });
    expect(late.given).toEqual([]);
    expect(JSON.parse(readFileSync(join(root, "out", "children", "1", "result.json"), "utf8"))).toMatchObject({ ok: false, error: expect.stringMatching(/not enough/) });
    const eventsBefore = late.events.length;
    expect(await late.d.call({ helper: HELPER.role, message: "again" })).toEqual(refusal);
    expect(await late.d.call({ helper: HELPER.role, message: "and again" })).toEqual(refusal);
    expect(late.events).toHaveLength(eventsBefore);
    expect(existsSync(join(root, "out", "children", "2"))).toBe(false);
  });

  it("starts at most HELPER_LIMITS.maxCount helpers in a stage: the next is refused with what to do, and the refusal is remembered", async () => {
    const { d, given } = delegating({ turnsUsed: 500 });
    for (let i = 1; i <= HELPER_LIMITS.maxCount; i++) expect(await d.call({ helper: HELPER.role, message: `ask ${i}` })).toEqual({ answer: `ok ${i}` });
    const refusal = await d.call({ helper: HELPER.role, message: "one more" });
    expect(refusal).toEqual({ error: expect.stringMatching(new RegExp(`already started ${HELPER_LIMITS.maxCount} helpers.*do not ask again`, "s")) });
    expect(given).toHaveLength(HELPER_LIMITS.maxCount);
    expect(await d.call({ helper: HELPER.role, message: "please" })).toEqual(refusal);
  });

  it("does not count a refused start against the helpers a stage may start, and keeps refusing for a helper the pack does not have or an empty message without remembering it", async () => {
    expect(await delegating().d.call({ helper: "reply-drafter", message: "m" })).toEqual({ error: expect.stringMatching(/^helper: /) });
    const { d } = delegating();
    expect(await d.call({ helper: HELPER.role, message: "" })).toEqual({ error: expect.stringMatching(/^message: /) });
    expect(await d.call({ helper: HELPER.role, message: "now a real one" })).toEqual({ answer: "ok 1" });
  });

  it("gives a helper more turns when the stage's own were grown for its work, up to a bound, and tells it how many it has", async () => {
    const turnsFor = async (maxTurns: number) => {
      const { d, given } = delegating({ limits: { maxTurns, timeoutMs: 60 * 60_000 } });
      await d.call({ helper: HELPER.role, message: "m" });
      return given[0]!;
    };
    expect((await turnsFor(PACK.maxTurns)).input.limits.maxTurns).toBe(HELPER_LIMITS.maxTurns);
    expect((await turnsFor(Math.round(PACK.maxTurns / 2))).input.limits.maxTurns).toBe(HELPER_LIMITS.maxTurns);
    const doubled = await turnsFor(PACK.maxTurns * 2);
    expect(doubled.input.limits.maxTurns).toBe(HELPER_LIMITS.maxTurns * 2);
    expect(doubled.prompt).toContain(`You have ${HELPER_LIMITS.maxTurns * 2} turns`);
    expect((await turnsFor(PACK.maxTurns * 10)).input.limits.maxTurns).toBe(HELPER_LIMITS.maxScaledTurns);
    expect(doubled.closing).toMatch(/notCovered/);
  });

  it("marks an answer given from a part of the reading, and keeps what each helper did for the stage's result", async () => {
    const partial = delegating({ outcome: { partial: true, structured: { answer: "half", notCovered: ["src/b.ts"] } } });
    expect(await partial.d.call({ helper: HELPER.role, message: "m" })).toEqual({ answer: "half", notCovered: ["src/b.ts"], partial: true });
    expect(withChildren(EMPTY_RUN, partial.d).helpers).toEqual([{ role: HELPER.role, engine: HELPER.engine, status: "partial", notCovered: ["src/b.ts"] }]);
    const whole = delegating();
    await whole.d.call({ helper: HELPER.role, message: "m" });
    expect(withChildren(EMPTY_RUN, whole.d).helpers).toEqual([{ role: HELPER.role, engine: HELPER.engine, status: "answered" }]);
    // A run that could ask and did not says so; one with no helper to ask says nothing.
    expect(withChildren(EMPTY_RUN, delegating().d).helpers).toEqual([]);
    expect(withChildren(EMPTY_RUN, null).helpers).toBeUndefined();
    // What a helper says it did not read makes its answer a part, whichever way it ended.
    const said = delegating({ outcome: { structured: { answer: "most", notCovered: ["src/c.ts"] } } });
    expect(await said.d.call({ helper: HELPER.role, message: "m" })).toMatchObject({ partial: true });
  });

  it("answers a repeat of a request that failed with the same error, and starts no second helper for it", async () => {
    const { d, given } = delegating({ outcome: { ok: false, structured: null, error: "Reached maximum number of turns (25)" } });
    const first = await d.call({ helper: HELPER.role, message: "review it" });
    expect(first).toEqual({ error: expect.stringMatching(/gave no answer: Reached maximum/) });
    expect(await d.call({ helper: HELPER.role, message: "review it" })).toEqual(first);
    expect(given).toHaveLength(1);
    await d.call({ helper: HELPER.role, message: "another question" });
    expect(given).toHaveLength(2);
    expect(withChildren(EMPTY_RUN, d).helpers).toMatchObject([{ status: "failed", error: "Reached maximum number of turns (25)" }, { status: "failed" }]);
  });

  it("routes only `delegate` to the delegation", async () => {
    const calls: string[] = [];
    const luna = { call: async (tool: string) => calls.push(tool) };
    const { d } = delegating();
    const both = withDelegate(luna, d);
    await both.call("step", {});
    expect(await both.call("delegate", { helper: HELPER.role, message: "m" })).toEqual({ answer: "ok 1" });
    expect(calls).toEqual(["step"]);
    expect(withDelegate(luna, null)).toBe(luna);
  });
});

describe("the delegate tool's words", () => {
  it("are one set for every runtime: eve's tool reads the same input descriptions (PQ-042)", async () => {
    const { DELEGATE_INPUT } = await import("../delegate.ts");
    const { delegateInput } = await import("../../../runtimes/eve/agent/delegate.ts");
    const shape = delegateInput(["reply-drafter"]).shape;
    expect(shape.message.description).toBe(DELEGATE_INPUT.message);
    expect(shape.helper.description).toBe(DELEGATE_INPUT.helper);
    expect(DELEGATE_INPUT.message).toBe("Everything the helper needs: what to read and what to answer.");
  });
});
