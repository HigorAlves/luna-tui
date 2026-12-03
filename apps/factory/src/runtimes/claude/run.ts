// The Claude runtime: one stage through the Claude Agent SDK. The pack becomes the SDK options
// (its role as `agent`, its helpers as `agents`, the plugin's skills, its access as tool lists, the
// guards as PreToolUse hooks, the luna tools as an in-process MCP server) and `query()` is
// followed to its result, its messages and the hooks' decisions turned into run events as it goes.
import { claudeTokens, sumTokens } from "../../core/telemetry/usage.ts";
import type { Options, Query } from "@anthropic-ai/claude-agent-sdk";
import { type Pack, answerJsonSchema, lowestBar, CHECKS_DIR } from "@hardness/contracts";
import { appendFileSync } from "node:fs";
import { join } from "node:path";

import { decisionSummary, renderDecision, stateOf } from "../../core/render/decide.ts";
import { DELEGATE } from "../../core/run/delegate.ts";
import { maskedPack } from "../../core/economy/mask.ts";
import { economySession } from "../../core/economy/session.ts";
import { CallJoin } from "../../core/events/events.ts";
import type { GuardContext } from "../../core/guards/guards.ts";
import { GRAPH_ROOT } from "../../core/guards/roots.ts";

import { EMPTY_RUN, type RunOutcome, timeRanOut } from "../../core/run/output.ts";
import { bridgeNames } from "../../core/tools/luna-tools.ts";
import { FACTORY_RULES, bridgeRule } from "../../core/render/render.ts";
import { NO_TELEMETRY } from "../../core/telemetry/telemetry.ts";
import { type Instructions, NO_INSTRUCTIONS, type RunContext, type Runtime, deadlineMs } from "../../core/run/runtime.ts";
import { claudeTools } from "./access.ts";
import { PLUGIN_NAME, agentDefinitions } from "./agents.ts";
import { slotClient } from "../../core/economy/slot-mailbox.ts";
import { answerOnly, branchPrefixFor, isGuarded, postToolUseEconomy, postToolUseSlots, preToolUseGuards } from "./guards.ts";
import { lunaServer } from "./luna.ts";

const env = process.env;

// What the SDK's native binary does with these two:
// - CLAUDE_CODE_SUBPROCESS_ENV_SCRUB=1 is NOT set. It removes credentials from the environment of what the agent
//   spawns (Bash, hooks, MCP stdio servers), and from claude 2.1.314 on it also makes the binary refuse to start on Linux
//   without bubblewrap ("bubblewrap is required for subprocess env scrubbing and isolation"; checked on 2.1.314 to 2.1.331,
//   2.1.311 and 2.1.312 start). Bubblewrap cannot run in the stage container under Luna's flags without a looser seccomp
//   profile, which RFC 0009 turned down. The docs describe only the value 1 and name the scrub "one layer", and what it
//   protects here is small: the stage holds a placeholder, never the Claude credential (the egress proxy's relay holds it),
//   and the scrub keeps GitHub tokens and proxy settings anyway. Set it again only where bubblewrap works.
//   Side effect of leaving it off: the SDK honours `dontAsk` (with the scrub it forced `default`); allowedTools stays the allow-list.
// - CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1 turns off telemetry, updates and other background calls.
const SDK_ENV = { CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC: "1" } as const;

/** The SDK's `query()`, or a stand-in with its signature (the conformance table's scripted fake). */
export type Transport = (params: { prompt: string; options?: Options }) => Query;

/** The Claude runtime on `transport`; without one, on the SDK's own `query()`. */
export function claudeRuntime(transport?: Transport): Runtime {
  return { id: "claude", sdk: "@anthropic-ai/claude-agent-sdk", instructions, run: (ctx) => run(ctx, transport) };
}

/** The role and its helpers as their definitions carry them, the rules the system prompt appends,
 *  and every skill a definition names. */
function instructions(pack: Pack, factoryRoot: string): Instructions {
  if (pack.kind !== "agent" || pack.agent === null) return NO_INSTRUCTIONS;
  const definitions = Object.entries(agentDefinitions(pack, join(factoryRoot, "roles"), ""));
  return {
    role: definitions.map(([name, d]) => `${name}\n${d.prompt}`).join("\n\n"),
    rules: FACTORY_RULES,
    skills: definitions.flatMap(([, d]) => d.skills ?? []).map((skill) => skill.replace(`${PLUGIN_NAME}:`, "")),
  };
}

export const claude: Runtime = claudeRuntime();

/** Where the SDK saves an output too large to show inline (`<config dir>/projects/<cwd>/<session>/tool-results/`) and tells
 *  the model to read it. Only that folder, never the config dir, which holds the SDK's own state; the session mount is per
 *  task, so it also holds the card's earlier runs' results, which a stage may read. Not set outside a container. */
function sessionResults(): string[] {
  return env.CLAUDE_CONFIG_DIR ? [join(env.CLAUDE_CONFIG_DIR, "projects", "*", "*", "tool-results")] : [];
}

/** The stage's guard policy: the pack's write access and branch, and the roots every path a tool
 *  names must lie in. The skills' own files are read-only roots, as is the stage input. */
export function guardPolicy({ pack, input, paths }: Pick<RunContext, "pack" | "input" | "paths">): GuardContext {
  return {
    writable: pack.writable,
    branch: input.task.branch || null,
    // A PR task commits on the PR's own branch, not a task/ branch.
    branchPrefix: branchPrefixFor(input.task),
    workRoot: paths.work,
    outRoot: paths.out,
    roots: { scratch: paths.scratch, read: [paths.input, join(paths.factoryRoot, "plugin"), GRAPH_ROOT, ...sessionResults(), ...(paths.images ?? [])] },
    web: pack.kind === "agent" && pack.access.web,
    // e2e signs in with the credentials its targets name (`env:QA_PASSWORD`), inline as "$QA_PASSWORD".
    expandable: (input.context.qaTargets ?? []).flatMap((t) => (t.credential?.startsWith("env:") ? [t.credential.slice(4)] : [])),
  };
}

async function run(ctx: RunContext, transport?: Transport): Promise<RunOutcome> {
  const { engine, input, prompt, paths, luna, dry, emit } = ctx;
  if (ctx.pack.kind === "decision") return decide(ctx, transport);
  // What a person approved removing (RFC 0007 §4) is gone before the tool lists, the subagents and the skills are built, so none of it is loaded.
  const mask = input.context.economy?.mask;
  const pack = maskedPack(ctx.pack, mask);
  if (pack.kind !== "agent" || pack.agent === null) return { ...EMPTY_RUN, error: `pack ${pack.id} has no agent to run` };
  // A call's event joins the stream's tool_use and the hook's decision, whichever comes first.
  const calls = new CallJoin(emit, isGuarded);
  // The token economy (RFC 0007), when the machine sent its input: each finished call is read and folded
  // into the loop guard, which may redirect the run once through the hook or, on a stop, end it here.
  const session = economySession({ economy: input.context.economy, work: paths.work, emit, judge: ctx.judge });
  const end: Ending = { reason: null };
  const economy = session
    ? postToolUseEconomy(session, (id, observation, step) => {
        calls.observed(id, observation);
        if (step.kind === "stop" && end.reason === null) {
          end.reason = step.reason;
          // Not from inside the hook: it answers first, and the abort then ends the query from outside it, as the deadline's does.
          setImmediate(() => end.abort?.());
        }
      })
    : {};
  // Run slots (RFC 0014): when the machine answers, a shell command that tests, builds or installs waits for a slot first (bounded) and gives it back when the call ends.
  const slots = input.context.runSlots ? slotClient({ checksDir: join(paths.out, CHECKS_DIR), work: paths.work }) : null;
  const slotPost = slots ? postToolUseSlots(slots) : { PostToolUse: [], PostToolUseFailure: [] };
  // `delegate` rides on the luna server when the pack hands work to a helper on another runtime.
  const { tools, allowedTools } = claudeTools(pack.access, paths.work, bridgeNames(input.bridge));
  const delegating = ctx.delegate ? [`mcp__luna__${DELEGATE}`] : [];
  const options = {
    cwd: paths.work,
    // The folders a stage reads or writes beside /work: without them the SDK refuses a shell read of /in/stage.json that the guard's roots allow.
    additionalDirectories: [paths.input, paths.out, paths.scratch, ...(paths.images ?? [])],
    agent: pack.agent,
    agents: agentDefinitions(pack, join(paths.factoryRoot, "roles"), engine.modelId, ctx.effort ?? pack.effort),
    systemPrompt: { type: "preset" as const, preset: "claude_code" as const, append: [FACTORY_RULES, ...bridgeRule(bridgeNames(input.bridge)), ...commandsLine(pack.access.commands)].join("\n") },
    plugins: [{ type: "local" as const, path: join(paths.factoryRoot, "plugin") }],
    // With skills masked the SDK offers only the rest (it hides the others from the model and rejects their calls); with no mask the key is absent.
    ...(pack !== ctx.pack && ctx.pack.kind === "agent" && pack.skills.length !== ctx.pack.skills.length ? { skills: pack.skills.map((skill) => `${PLUGIN_NAME}:${skill}`) } : {}),
    settingSources: [] as [],
    // Commits and PRs are the person's: the SDK adds no Co-Authored-By trailer and no "Generated with" line (the guard still refuses one).
    settings: NO_ATTRIBUTION,
    tools: [...tools, ...delegating],
    allowedTools: [...allowedTools, ...delegating],
    permissionMode: "dontAsk" as const,
    maxTurns: input.limits.maxTurns,
    outputFormat: { type: "json_schema" as const, schema: answerJsonSchema(pack) },
    mcpServers: { luna: lunaServer(luna.call, ctx.delegate ?? null, pack.access.luna, { tools: input.bridge, note: (message) => emit({ kind: "note", payload: { phase: "design.schema", message } }) }) },
    hooks: {
      PreToolUse: preToolUseGuards(guardPolicy({ ...ctx, pack }), (id, tool, toolInput, decision) => calls.decided(id, tool, toolInput, decision), slots),
      ...economy,
      ...(slots ? { PostToolUse: [...((economy as Partial<typeof slotPost>).PostToolUse ?? []), ...slotPost.PostToolUse], PostToolUseFailure: [...((economy as Partial<typeof slotPost>).PostToolUseFailure ?? []), ...slotPost.PostToolUseFailure] } : {}),
    },
    // The pinned ID, never an alias: the model does not change under the stage between runs.
    model: engine.modelId,
    effort: ctx.effort ?? pack.effort,
    // The scratch folder is the model's TMPDIR: the one place outside /work and /out it may write.
    env: { ...env, ...SDK_ENV, LUNA_FACTORY: "1", TMPDIR: paths.scratch },
  };

  if (dry) {
    const { mcpServers: _m, hooks, env: _e, agents, ...printable } = options;
    // The env is not printed (it holds the credential); only what this file sets.
    return dryRun(ctx, JSON.stringify({ ...printable, env: SDK_ENV, agents: Object.keys(agents), hooks: Object.keys(hooks), mcpServers: ["luna"] }, null, 2));
  }

  // Whatever ends the run (a finished call, an interrupted one, an abort), no slot stays held.
  const began = Date.now();
  const first = await drive(ctx, transport, prompt, options, calls, end).finally(() => slots?.close());
  if (ctx.closing === undefined || !end.turnsSpent || first.ok || !first.sessionId) return first;
  return answerFromRead(ctx, ctx.closing, transport, options, first, input.limits.timeoutMs - (Date.now() - began));
}

/** The turns a run at its cap gets to answer: the answer's own, and one more for an answer off the schema. */
const CLOSING_TURNS = 3;
/** Less time than this left is not worth resuming for. */
const MIN_CLOSING_MS = 20_000;

/** A run that reached its turn cap, resumed once to answer from what it has read (`RunContext.closing`): its session as it was, a few turns, every call
 *  refused but the answer. With no answer again it ends as it did. What it cost is in both: the SDK's cost of a resumed session counts the turns before it,
 *  its usage and its turns do not. */
async function answerFromRead(ctx: RunContext, closing: string, transport: Transport | undefined, options: Options, first: RunOutcome, leftMs: number): Promise<RunOutcome> {
  if (leftMs < MIN_CLOSING_MS) return first;
  const limits = { ...ctx.input.limits, maxTurns: CLOSING_TURNS, timeoutMs: leftMs };
  const closed = await drive({ ...ctx, input: { ...ctx.input, limits } }, transport, closing, { ...options, resume: first.sessionId!, maxTurns: CLOSING_TURNS, hooks: { PreToolUse: answerOnly("the turns are used: answer now, from what you have read") } }, new CallJoin(ctx.emit, isGuarded));
  const spent = { turns: first.turns + closed.turns, costUsd: closed.costUsd ?? first.costUsd, tokens: sumTokens(first.tokens, closed.tokens), durationMs: first.durationMs + closed.durationMs };
  return closed.ok ? { ...closed, ...spent, partial: true } : { ...first, ...spent, rateLimited: first.rateLimited || closed.rateLimited, resetsAt: closed.resetsAt ?? first.resetsAt };
}

/** The shell's command list as one more rule line. The SDK refuses an unlisted command with a generic message that names
 *  no command (a model once read it as "Bash is broken" and escalated), and eve's guard names the list but this runtime's
 *  rules did not. A pack with no commands has no shell, so no line. */
function commandsLine(commands: string[]): string[] {
  return commands.length === 0 ? [] : [`Commands this stage's Bash may run: ${commands.join(", ")}. A command outside them is refused with a message that names no command; that means the command is not listed, not that Bash is broken.`];
}

/** No attribution on a commit or a PR, from any run: they are the person's work. */
const NO_ATTRIBUTION = { attribution: false, includeCoAuthoredBy: false };

/** Turns a decision may take on Claude. The answer is one model call, but the SDK delivers a
 *  structured output through its own tool turn, so a cap of one ends the run before the JSON
 *  arrives (seen on the triage_signals evals: "Reached maximum number of turns (1)"); the third
 *  turn is slack for one retry after a schema error. The pack's own limit stays 1: its turns are
 *  model calls, and the eval scorecard counts those. */
const DECIDE_TURNS = 3;

/** A decision pack on Claude: one answer, no tools, no agent, the questions as the prompt and the
 *  answer schema as the structured output. Confidence is self-reported; calibration is the eval's job. */
async function decide(ctx: RunContext, transport?: Transport): Promise<RunOutcome> {
  const { pack, engine, input, dry, emit } = ctx;
  if (pack.kind !== "decision") throw new Error(`decide() called for ${pack.id}`);
  const options: Options = {
    systemPrompt: "You answer typed questions about a software ticket for an automated pipeline. Be calibrated and terse.",
    tools: [],
    allowedTools: [],
    permissionMode: "dontAsk",
    maxTurns: DECIDE_TURNS,
    outputFormat: { type: "json_schema", schema: answerJsonSchema(pack) },
    model: engine.modelId,
    effort: "low",
    settingSources: [],
    settings: NO_ATTRIBUTION,
    env: { ...env, LUNA_FACTORY: "1" },
  };
  if (dry) return dryRun(ctx, JSON.stringify({ ...options, env: undefined }, null, 2));
  const prompt = renderDecision(pack.questions, stateOf(input));
  const run = await drive(ctx, transport, prompt, options, new CallJoin(emit, isGuarded));
  if (run.structured) emit({ kind: "text", payload: { text: decisionSummary(pack.questions, run.structured, lowestBar(pack.policy)) } });
  return run;
}

/** A dry run: what would be sent, printed, and the answer the test seam gives, if it gives one. */
function dryRun({ engine, emit }: RunContext, printed: string): RunOutcome {
  emit({ kind: "session", payload: { model: engine.modelId, text: printed } });
  let structured: Record<string, unknown> | null = null;
  try {
    structured = env.LUNA_STAGE_DRY_STRUCTURED ? (JSON.parse(env.LUNA_STAGE_DRY_STRUCTURED) as Record<string, unknown>) : null; // test seam
  } catch {}
  return { ...EMPTY_RUN, ok: true, structured, text: "dry-run" };
}

/** The loop guard's stop: why the run is to end, and how (set by `drive`, which owns the abort). */
interface Ending {
  reason: string | null;
  abort?: () => void;
  /** The run ended because it used its turns (set by `drive`). */
  turnsSpent?: boolean;
}

/** Follows `query()` to its result: the messages become run events, and the deadline, or the loop
 *  guard's stop, ends the run cleanly. */
async function drive(ctx: RunContext, transport: Transport | undefined, prompt: string, options: Options, calls: CallJoin, end: Ending = { reason: null }): Promise<RunOutcome> {
  const { engine, input, paths, emit } = ctx;
  const t0 = Date.now();
  const run: RunOutcome = { ...EMPTY_RUN };
  // The stage ends itself at its deadline, before the machine kills the container.
  const abortController = new AbortController();
  end.abort = () => abortController.abort();
  const deadline = deadlineMs(input.limits.timeoutMs);
  let timedOut = false;
  const timer = setTimeout(() => {
    timedOut = true;
    abortController.abort();
  }, deadline);
  try {
    // Laminar's Claude Agent SDK integration: every turn, tool call and subagent as a span, when on.
    const query = (ctx.telemetry ?? NO_TELEMETRY).wrapQuery(transport ?? (await import("@anthropic-ai/claude-agent-sdk")).query);
    const raw = env.LUNA_STAGE_DEBUG === "1" ? join(paths.out, "raw.jsonl") : null;
    for await (const msg of query({ prompt, options: { ...options, abortController } })) {
      if (raw) appendFileSync(raw, `${JSON.stringify(msg)}\n`);
      if ("session_id" in msg && typeof msg.session_id === "string" && !run.sessionId) run.sessionId = msg.session_id;
      if (msg.type === "system" && msg.subtype === "init") {
        run.model = msg.model;
        const text = `session ${msg.session_id} · model ${msg.model} · skills ${msg.skills.length} · plugins ${msg.plugins.map((p) => p.name).join(",") || "none"}`;
        emit({ kind: "session", payload: { id: msg.session_id, model: msg.model, text } });
      } else if (msg.type === "assistant") {
        for (const block of msg.message?.content ?? []) {
          if (block.type === "text" && block.text) emit({ kind: "text", payload: { text: block.text } });
          else if (block.type === "tool_use") calls.requested(block.id, block.name, block.input);
        }
      } else if (msg.type === "user" && Array.isArray(msg.message?.content)) {
        // A call's result, without its output: the transcript has never shown it, and events stay free of what a command printed (it can hold secrets). Only a denial's reason, below, is kept.
        for (const block of msg.message.content) if (block.type === "tool_result") calls.settled(block.tool_use_id, block.is_error !== true);
      } else if (msg.type === "system" && msg.subtype === "permission_denied") {
        // The SDK's own rules (dontAsk) refused a call the guard let through: say so, with the SDK's reason.
        calls.denied(msg.tool_use_id, msg.message || msg.decision_reason || `permission to use ${msg.tool_name} was denied by the SDK's rules (${msg.decision_reason_type ?? "no reason given"})`);
      } else if (msg.type === "rate_limit_event") {
        const info = msg.rate_limit_info;
        if (info.status === "rejected") {
          run.rateLimited = true;
          run.resetsAt = info.resetsAt ?? null;
        }
      } else if (msg.type === "result") {
        run.ok = msg.subtype === "success" && !msg.is_error;
        end.turnsSpent = msg.subtype === "error_max_turns";
        run.structured = msg.subtype === "success" && msg.structured_output && typeof msg.structured_output === "object" ? (msg.structured_output as Record<string, unknown>) : null;
        run.text = msg.subtype === "success" && typeof msg.result === "string" ? msg.result : "";
        run.turns = msg.num_turns ?? 0;
        run.costUsd = msg.total_cost_usd ?? null;
        run.durationMs = msg.duration_ms ?? 0;
        // The result's usage is the API's: its cache writes come whole and, when the API says, split by lifetime (5 minutes, 1 hour), which are priced apart.
        const usage = msg.usage as
          | { input_tokens?: number; output_tokens?: number; cache_creation_input_tokens?: number; cache_read_input_tokens?: number; cache_creation?: { ephemeral_5m_input_tokens?: number; ephemeral_1h_input_tokens?: number } | null }
          | undefined;
        run.tokens = claudeTokens(usage);
        emit({
          kind: "usage",
          payload: { model: run.model || engine.modelId, ...(usage?.input_tokens !== undefined && { inputTokens: usage.input_tokens }), ...(usage?.output_tokens !== undefined && { outputTokens: usage.output_tokens }), ...(run.costUsd !== null && { costUsd: run.costUsd }) },
        });
        if (!run.ok) {
          const errors = "errors" in msg && Array.isArray(msg.errors) ? msg.errors.join("; ") : "";
          run.error = errors || (msg.subtype === "success" ? msg.result : msg.subtype) || "error";
        }
      }
    }
  } catch (e) {
    run.ok = false;
    run.error = e instanceof Error ? e.message : String(e);
  } finally {
    clearTimeout(timer);
    calls.flush();
  }
  // An abort ends the query by a result, by an AbortError or by nothing; the stop's reason is the error in each.
  if (end.reason !== null && !run.ok) Object.assign(run, { structured: null, rateLimited: false, error: end.reason });
  else if (timedOut && !run.ok) Object.assign(run, { structured: null, rateLimited: false, error: timeRanOut(deadline) });
  if (!run.durationMs) run.durationMs = Date.now() - t0;
  return run;
}
