// The `delegate` tool (RFC 0002, phase 7): how a stage's agent asks a helper its own runtime cannot
// run. A call runs the helper as a child of the stage, in the same container: its own pack
// (helperPack: the helper's role on its engine, the parent's access narrowed to reading, a reply
// and findings as its answer), through the same runtimes, into /out/children/<n>/ (prompt.md,
// result.json, events.jsonl). Its validated answer is the tool's result; a child that could not
// answer is a tool error the agent goes on without. Delegation has depth 1 (a child has no
// helpers, so no tool), children run one at a time, and each gets its own turns (`HELPER_LIMITS`,
// at most `maxCount` per stage) and what is left of the parent's time. A refusal for time or count is
// final: later requests get it at once. The parent's stream gets a `child` event as each starts and as it ends,
// and the parent's usage the children's cost (`withChildren`).
import { type AgentPack, type AgentRole, type EngineId, HELPER_LIMITS, type Helper, type HelperRun, type Pack, type ResolvedEngine, type RunEvent, type RuntimeId, type StageInput, credentialOwner, helperPack, helperTurns, helpersOn, resolveEngine, STAGE_FILE } from "@hardness/contracts";
import { existsSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { homedir, tmpdir } from "node:os";
import { join } from "node:path";
import { z } from "zod";

import { type Emit, stamped } from "../events/events.ts";
import { runInfo } from "./fingerprint.ts";
import { lunaHandlers } from "../tools/luna-tools.ts";
import { EMPTY_RUN, type RunOutcome, finish, settle } from "./output.ts";
import { readRole } from "./roles.ts";
import { readTemplate } from "../render/fragments.ts";
import type { ToolCallGuard } from "../guards/tool-guard.ts";
import { type RunContext, type Runtime, deadlineMs } from "./runtime.ts";
import { transcript } from "../events/transcript.ts";

/** The tool's name, as a luna tool beside the others. */
export const DELEGATE = "delegate";

/** A child needs at least this much of the parent's time and turns to be worth starting. */
const MIN_CHILD_MS = 30_000;
const MIN_CHILD_TURNS = 2;

/** The helpers a run on `runtime` reaches through the runner's `delegate`: the ones on another
 *  runtime. The rest are that runtime's own subagents (the SDK's on Claude, eve's native ones on
 *  eve). Elsewhere all of them: no other runtime maps a subagent. */
export function delegatedHelpers(pack: Pack, runtime: RuntimeId): Helper[] {
  const helpers = helpersOn(pack, runtime);
  return runtime === "claude" || runtime === "eve" ? helpers.filter((h) => resolveEngine(h.engine).runtime !== runtime) : helpers;
}

/** What the model reads about the tool and the input it gives. */
export interface DelegateTool {
  description: string;
  input: { helper: z.ZodType<AgentRole>; message: z.ZodString };
}

/** The two input descriptions of `delegate`, on every runtime (eve's tool imports them). */
export const DELEGATE_INPUT = { helper: "The helper's role", message: "Everything the helper needs: what to read and what to answer." } as const;

export function delegateTool(helpers: Helper[], rolesDir: string): DelegateTool {
  const roles = helpers.map((h) => h.role) as [AgentRole, ...AgentRole[]];
  const list = helpers.map((h) => `- ${h.role} (${h.engine}): ${readRole(rolesDir, h.role).description}`);
  return {
    description: [
      "Ask a helper for an independent answer. It runs on its own engine, reads /work and changes nothing. The helper does not see this conversation.",
      "Helpers:",
      ...list,
      "Returns { answer, findings? }, or an error when the helper could not answer: go on without it then. `partial` means it read only a part; `notCovered` says what it did not read.",
    ].join("\n"),
    input: { helper: z.enum(roles).describe(DELEGATE_INPUT.helper), message: z.string().min(1).describe(DELEGATE_INPUT.message) },
  };
}

/** Why `engine`'s credential is not in this container, or null when it is. The machine passes a
 *  helper's credential beside the stage's own when it has one. */
export function missingCredential(engine: EngineId, env: NodeJS.ProcessEnv = process.env): string | null {
  switch (credentialOwner(engine)) {
    case "claude":
      return env.CLAUDE_CODE_OAUTH_TOKEN || env.ANTHROPIC_API_KEY ? null : "no Claude credential in this stage";
    case "codex": {
      const file = join(env.CODEX_HOME || join(env.HOME || homedir(), ".codex"), "auth.json");
      return existsSync(file) ? null : "no Codex login in this stage";
    }
    case "openai":
      return env.OPENAI_API_KEY ? null : "no OpenAI key in this stage";
    case "typesafe":
      return "a decision engine cannot be a helper";
  }
}

export interface DelegationOptions {
  pack: AgentPack;
  helpers: Helper[];
  /** The parent's input: the child's starts from it. */
  input: StageInput;
  /** The parent's paths; a child writes under <out>/children/ and gets its own scratch. */
  paths: Omit<RunContext["paths"], "scratch">;
  runtimes: Partial<Record<RuntimeId, Runtime>>;
  /** The parent's stream: the `child` events go here, the child's own to its folder. */
  emit: Emit;
  /** Where the child's transcript lines go, indented under the parent's. */
  print?: (line: string) => void;
  env?: NodeJS.ProcessEnv;
  /** When the parent's run started: its deadline counts from here. */
  startedAt: number;
  /** The parent's turns so far. */
  turnsUsed: () => number;
  /** The parent's tool-call gate, shared with every child. */
  toolGuard?: ToolCallGuard;
}

export interface Delegation {
  tool: DelegateTool;
  call(args: unknown): Promise<unknown>;
  /** What the children have spent: the parent's usage adds the cost. */
  spent: { costUsd: number | null; turns: number };
  /** What each helper that was asked did, in order. */
  helpers: HelperRun[];
}

/** The run's delegation when its pack hands work to a helper `runtime` does not run itself; null otherwise. */
export function delegationFor(runtime: RuntimeId, { pack, ...options }: Omit<DelegationOptions, "helpers" | "pack"> & { pack: Pack }): Delegation | null {
  const helpers = delegatedHelpers(pack, runtime);
  return pack.kind !== "decision" && helpers.length > 0 ? delegation({ ...options, pack, helpers }) : null;
}

export function delegation(o: DelegationOptions): Delegation {
  const tool = delegateTool(o.helpers, join(o.paths.factoryRoot, "roles"));
  const spent: Delegation["spent"] = { costUsd: null, turns: 0 };
  let children = 0;
  /** Helpers that really started: a refused request is not one. */
  let started = 0;
  /** Why no helper can start in this run, once a request was refused for the stage's time or its count: every later request gets it at once, with no child folder, no event and no model call. */
  let stopped: string | null = null;
  let queue: Promise<unknown> = Promise.resolve();
  const helpers: HelperRun[] = [];
  /** Requests that failed, by helper and message: the same one again gets the same error. A runtime that repeats a failed call (eve repeats a failed step three
   *  times) must not start a helper from nothing each time, with the stage's whole allowance of helpers spent on one request. */
  const failures = new Map<string, { error: string }>();

  const one = async (args: unknown): Promise<unknown> => {
    const parsed = z.object(tool.input).safeParse(args ?? {});
    if (!parsed.success) return { error: parsed.error.issues.map((i) => `${i.path.join(".") || "(input)"}: ${i.message}`).join("; ") };
    if (stopped) return { error: stopped };
    const key = JSON.stringify([parsed.data.helper, parsed.data.message]);
    const before = failures.get(key);
    if (before) return before;
    const helper = o.helpers.find((h) => h.role === parsed.data.helper)!;
    const n = ++children;
    const ids = { runId: `child-${n}`, pack: o.pack.id, role: helper.role, engine: helper.engine };
    o.emit({ kind: "child", payload: { phase: "start", ...ids } });
    const run = await runChild(o, helper, parsed.data.message, n, { started, onStart: () => void started++ });
    spent.turns += run.turns;
    if (run.costUsd !== null) spent.costUsd = (spent.costUsd ?? 0) + run.costUsd;
    const said = run.structured?.notCovered;
    const notCovered = Array.isArray(said) ? said.filter((x): x is string => typeof x === "string") : [];
    const partial = run.ok && (run.partial === true || notCovered.length > 0);
    o.emit({ kind: "child", payload: { phase: "end", ...ids, ok: run.ok, ...(partial && { partial }), ...(run.error !== null && { error: run.error }), costUsd: run.costUsd } });
    helpers.push({ role: helper.role, engine: helper.engine, status: !run.ok ? "failed" : partial ? "partial" : "answered", ...(partial && notCovered.length > 0 && { notCovered }), ...(!run.ok && { error: run.error ?? "no answer" }) });
    if (run.ok) return { ...run.structured, ...(partial && { partial }) };
    const error = `${helper.role} on ${helper.engine} gave no answer: ${run.error ?? "no answer"}. Go on without it.`;
    if (run.error?.includes(GO_ON)) stopped = error;
    failures.set(key, { error });
    return { error };
  };

  return {
    tool,
    spent,
    helpers,
    // One child at a time: each takes what the last left of the budget, and a Codex login is used by one run at once.
    call: (args) => {
      const next = queue.then(() => one(args));
      queue = next.catch(() => {});
      return next;
    },
  };
}

/** What a child's limits and prompt are made from: the parent's pack, input, paths, clock and turns. */
export type ChildOptions = Pick<DelegationOptions, "pack" | "input" | "paths" | "env" | "startedAt" | "turnsUsed"> & {
  /** The helper has turns of its own (`HELPER_LIMITS`), none taken from what the parent has left, and at most `HELPER_LIMITS.maxCount` start in a stage. Set where the
   *  parent's turns cannot be counted exactly: the bridge counts the parent's tool calls, which outnumber its turns (calls run side by side), so by the time a
   *  reviewer that has read 100 files asks for a helper the count says it has no turns left. Absent, the helper takes what the parent has left (eve counts its turns). */
  ownBudget?: boolean;
  /** How many helpers this stage has started so far (with `ownBudget`). */
  startedHelpers?: number;
};

/** What a refusal says to the model that asked: it cannot be answered by asking again. */
const GO_ON = "Go on without a helper and do not ask again: none can start in this run.";

/** The child's limits, or why it cannot start. */
export function childLimits(o: Pick<ChildOptions, "pack" | "input" | "startedAt" | "turnsUsed" | "ownBudget" | "startedHelpers">, childTurns: number): StageInput["limits"] | { error: string } {
  const { maxTurns, timeoutMs } = o.input.limits;
  const left = o.startedAt + deadlineMs(timeoutMs) - Date.now();
  // The parent keeps a margin to read the answer and give its own.
  const time = Math.min(HELPER_LIMITS.timeoutMs, left - Math.min(60_000, Math.round(timeoutMs / 10)));
  if (time < MIN_CHILD_MS) return { error: `the stage has ${Math.max(0, Math.round(left / 1000))} s left, not enough for a helper. ${GO_ON}` };
  if (o.ownBudget) {
    if ((o.startedHelpers ?? 0) >= HELPER_LIMITS.maxCount) return { error: `this stage has already started ${HELPER_LIMITS.maxCount} helpers, the most one stage may. ${GO_ON}` };
    return { maxTurns: helperTurns(maxTurns, o.pack.maxTurns), timeoutMs: time };
  }
  const turnsLeft = maxTurns - o.turnsUsed() - childTurns;
  const turns = Math.min(HELPER_LIMITS.maxTurns, turnsLeft - 1);
  if (turns < MIN_CHILD_TURNS) return { error: `the stage has ${Math.max(0, turnsLeft)} turns left, not enough for a helper. ${GO_ON}` };
  return { maxTurns: turns, timeoutMs: time };
}

/** A child that can run: its pack and engine, its folder, its prompt (the `helper.md` template
 *  with the helper and the message in it) and the limits it gets. Nothing is written. */
export interface PreparedChild {
  pack: AgentPack;
  engine: ResolvedEngine;
  out: string;
  template: string;
  prompt: string;
  limits: StageInput["limits"];
}

/** Everything both ways of running a child (the bridge's `delegate` and eve's native subagent) check
 *  before one starts, in one place so they cannot drift: the helper's credential, the limits out
 *  of what the parent has left, then the child's prompt. Returns why it cannot run instead. */
export function prepareChild(o: ChildOptions, helper: Helper, message: string, n: number, childTurns: number): PreparedChild | { error: string } {
  const missing = missingCredential(helper.engine, o.env);
  if (missing) return { error: missing };
  const limits = childLimits(o, childTurns);
  if ("error" in limits) return limits;
  const pack = helperPack(o.pack, helper);
  const template = readTemplate(o.paths.factoryRoot, pack.template);
  const prompt = template.replaceAll("{{agent}}", helper.role).replaceAll("{{parent}}", o.pack.id).replaceAll("{{turns}}", String(limits.maxTurns)).replaceAll("{{message}}", () => message);
  return { pack, engine: resolveEngine(helper.engine), out: join(o.paths.out, "children", String(n)), template, prompt, limits };
}

/** What a helper at its turn cap is asked once more. */
const CLOSING =
  "You have used your turns: you cannot read anything more. Answer now, from what you have already read. Report only what you saw in the code, and list in `notCovered` every file or area you were asked about and did not read. Do not say that what you did not read is right.";

/** Runs one child to its settled outcome and writes its folder, however it ended. */
async function runChild(o: DelegationOptions, helper: Helper, message: string, n: number, bridge: { started: number; onStart: () => void }): Promise<RunOutcome> {
  const pack = helperPack(o.pack, helper);
  const engine = resolveEngine(helper.engine);
  // A helper runs at the parent's effort: the run's, else the pack's own (what helperPack copies).
  const effort = o.input.effort ?? pack.effort;
  const out = join(o.paths.out, "children", String(n));
  mkdirSync(out, { recursive: true });
  const events: RunEvent[] = [];
  const print = o.print ? transcript((line) => o.print!(`  ↳ ${line}`)) : () => {};
  const emit: Emit = (event) => {
    const at = stamped(event);
    events.push(at);
    print(at);
  };
  const luna = lunaHandlers({ ledgerPath: join(out, STAGE_FILE.ledger), decisions: o.input.decisions, emit });
  const refused = (error: string): RunOutcome => ({ ...EMPTY_RUN, error });
  const runtime = o.runtimes[engine.runtime];
  let info = null;
  let run: RunOutcome;
  if (!runtime) run = refused(`${engine.id} runs on ${engine.runtime}, which this factory does not carry`);
  else {
    const scratch = mkdtempSync(join(tmpdir(), "luna-scratch-"));
    try {
      // The helper has its own turns here: the bridge cannot count the parent's turns exactly (see `ChildOptions.ownBudget`).
      const prepared = prepareChild({ ...o, ownBudget: true, startedHelpers: bridge.started }, helper, message, n, 0);
      if ("error" in prepared) run = refused(prepared.error);
      else {
        bridge.onStart();
        writeFileSync(join(out, "prompt.md"), prepared.prompt);
        info = runInfo(runtime, engine, pack, prepared.template, o.paths.factoryRoot, undefined, effort);
        // A helper has its own pack: the parent's guard envelope, mask and facts are not its own, and it has no judge. The tool-call policy (`context.guard`) stays: the helper's calls pass the parent's gate.
        const { economy: _parents, ...context } = o.input.context;
        const input: StageInput = { ...o.input, context, engine: helper.engine, limits: prepared.limits };
        run = settle(await runtime.run({ pack, engine, input, effort, prompt: prepared.prompt, paths: { ...o.paths, out, scratch }, luna, dry: false, emit, delegate: null, closing: CLOSING, ...(o.toolGuard && { toolGuard: o.toolGuard }) }), pack);
      }
    } catch (e) {
      run = refused(`the helper's run failed: ${e instanceof Error ? e.message : String(e)}`);
    } finally {
      rmSync(scratch, { recursive: true, force: true });
    }
  }
  if (run.rateLimited) emit({ kind: "rate_limit", payload: { resetsAt: run.resetsAt } });
  finish(out, pack, run, { ledger: luna.state.ledger, events, run: info });
  return run;
}

/** The luna tools with `delegate` among them when the run delegates. */
export const withDelegate = (luna: RunContext["luna"], d: Delegation | null): RunContext["luna"] =>
  d ? { call: (tool, args) => (tool === DELEGATE ? d.call(args) : luna.call(tool, args)) } : luna;

/** The parent's outcome with its children's cost added, and what each did. */
export function withChildren(run: RunOutcome, d: Delegation | null): RunOutcome {
  if (!d) return run;
  return { ...run, helpers: d.helpers, ...(d.spent.costUsd !== null && { costUsd: (run.costUsd ?? 0) + d.spent.costUsd }) };
}
