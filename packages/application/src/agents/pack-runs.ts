// Packs on demand (`POST /runs`, RFC 0004): one context-only pack run on data a client sends,
// with no task and no worktree. It runs like the Slack inbox's triage: runPackOnce in the stage
// container over an empty /work, only the engine's credential, the answer validated against the
// pack's schema.
//
// What is kept: one pack_runs row per call that ran (pack, engine, model, client, ok, error,
// turns, duration, cost, times). What is not: the context the client sent and the answer. The
// run folder (`<stateDir>/pack-runs/<pack>-<uuid>`, which holds both in stage.json, result.json
// and the transcript; never the stage runs' `runs/`) is removed when the call ends, whether it
// answered or failed, and any left by a crash is removed at start-up: the notch never keeps
// message text on disk, so the machine does not either.
//
// Concurrency: calls have their own small cap (PACK_RUNS_MAX), not the stage pool's slots. The
// pool counts tasks the pipeline claims and drains; an on-demand call is short (a few turns on
// Haiku), someone is waiting on it, and it must not queue behind a 30-minute implementing stage,
// nor take a task's slot. Calls past the cap wait for one to finish, first come first served, up
// to PACK_RUNS_QUEUE of them; past that a call is refused at once. A call whose client leaves is
// dropped while it waits, and its container stopped while it runs.
//
// Lanes: a pack in LANE_PACKS (ticket_chat) has a place of its own, outside that cap, and the newest call wins: a call that
// arrives while one of its pack runs or waits stops it (RunAbortedError) and takes over once its container is gone. A person
// types the next turn without waiting for the last, and a client that gave up cannot stop its request, so an old turn
// would otherwise hold one of the shared places for its whole run.
//
// Usage limits: a call that hits one runs again at once on the pack's next fallback engine
// (`engines.fallback`) whose credential is here and whose window neither it nor the pipeline
// holds, in the same place; each run is its own pack_runs row, and the answer names the engine
// that gave it. Only once there is none left is the call refused with when the window resets.
//
// Spend: a call's cost is a pack_runs row the day's budget counts (spendSinceUsd), and a call
// while the day is at its ceiling is refused before it runs. There is no monthly ceiling here:
// that one is per repo (luna.yaml), and a call has no repo.
import type { EgressPolicy } from "@application/sandbox/egress-policy.ts";
import type { PolicyStore } from "@application/projects/policy.ts";
import { type CredentialOwner, type DecisionRecord, type EngineId, type FactoryConfig, PACKS, type PackId, type QaTarget, type RunInfo, type RunInput, type RunResult, credentialOwner, resolveEngine } from "@hardness/contracts";
import { randomUUID } from "node:crypto";
import { mkdir, rm } from "node:fs/promises";
import { join } from "node:path";

import { type Credentials, NoCredentialError } from "@application/shared/ports/credentials.ts";
import type { SandboxResult, SandboxRun } from "@application/shared/ports/sandbox.ts";
import { type ContextPackId, type PackContext, contextSchema, isContextPack } from "@hardness/domain/agents";
import { engineProblem, fallbackCandidates, limitCandidates } from "@hardness/domain/agents";
import type { EngineBudgetWatch } from "./engine-gates.ts";
import { recordContext } from "@hardness/domain/agents";
import { redact } from "@hardness/domain/shared";
import { redactDeep, secretRedactor } from "@hardness/domain/shared";
import { maskPii } from "@hardness/domain/shared";
import { contextHoldsSlack } from "@hardness/domain/slack";
import { buildContextPackInput } from "@hardness/domain/pipeline";
import { type RunFacts, runFacts } from "@hardness/domain/tasks";
import { applyPolicy } from "@hardness/contracts";
import type { DecisionAppender } from "./decision-log.ts";
import type { Mcp } from "./mcp.ts";
import type { SecretStore } from "@application/projects/secrets.ts";
import { type McpCallRow, bridgeFor } from "@application/e2e/stages/design-bridge.ts";
import { targetHosts } from "@application/build/stages/pack-runner.ts";
import { messageRunError, outputError, runPackOnce, type OneRun, type OneRunDeps } from "./stages/run-once.ts";
import { currentTask, readsSlackText } from "@application/pipeline/task-scope.ts";
import { type Telemetry, noTelemetry } from "./telemetry.ts";

/** How many `POST /runs` calls run at once; the rest wait. */
export const PACK_RUNS_MAX = 2;
/** How many calls may wait for a place; past it a call is refused (QueueFullError). */
export const PACK_RUNS_QUEUE = 8;
/** How long a decision pack with a fallback waits for a login another run holds before it moves to the fallback. */
export const LOGIN_BUSY_WAIT_MS = 10_000;
/** Packs that run in a lane of one place instead of the shared places; the newest call stops the one before it. */
const LANE_PACKS: ReadonlySet<PackId> = new Set<PackId>(["ticket_chat"]);
/** How long a call to a pack waits for a login another run holds, when it may not wait for the pack's whole timeout:
 *  the board's request ends before ticket_chat's own 8 minutes. */
const LOGIN_WAIT_MS: Partial<Record<PackId, number>> = { ticket_chat: 60_000 };
/** Where the run folders live under the state dir while a call runs: their own folder, never the
 *  stage runs' `runs/`, so clearing it at start-up touches nothing a stage left. */
export const PACK_RUNS_DIR = "pack-runs";

/** One row per call that ran: never its context nor its answer. */
export interface PackRunRecord extends RunFacts {
  pack: PackId;
  engine: EngineId;
  model: string;
  /** Who asked, from the `X-Luna-Client` header (`notch`); null when unnamed. */
  client: string | null;
  /** The card the call was made for; absent for a call with none (Slack triage, intake before a card exists). */
  taskId?: string | undefined;
  ok: boolean;
  error: string | null;
  turns: number;
  durationMs: number;
  costUsd: number | null;
  startedAt: string;
  endedAt: string;
}

export interface PackRunStore {
  record(run: PackRunRecord): Promise<void>;
}

/** The pack runs in a task state, or is kept from clients (eval_judge): 400. */
export class NotOnDemandError extends Error {}
/** The engine is not one the pack allows: 400. */
export class EngineNotAllowedError extends Error {}
/** This machine lacks the engine's credential: 409, nothing ran. */
export class RunNoCredentialError extends Error {}
/** The engine's runtime is turned off on this machine (MACHINE_DISABLE_RUNTIMES): 409, nothing ran. */
export class RunEngineDisabledError extends Error {}
/** The engine is at a monthly cap (MACHINE_ENGINE_BUDGETS): 409 `budget`, nothing ran. */
export class RunEngineBudgetError extends Error {}
/** The pack ran and gave no valid answer: 422 with the run's error. */
export class RunFailedError extends Error {}
/** The engine's login was held by another run (Codex: one run at a time) for the whole wait: nothing ran, a fallback engine may. */
export class RunCredentialBusyError extends RunFailedError {}
/** Every place is taken and the waiting list is full: 429, nothing ran. */
export class QueueFullError extends Error {}
/** The day's spend is at its ceiling: 429, nothing ran. */
export class RunOverBudgetError extends Error {}
/** The client left: dropped while it waited, or its container stopped while it ran. */
export class RunAbortedError extends Error {}
/** The engine's usage limit: 429 with when it resets (ISO), when the run said. */
export class RunRateLimitedError extends Error {
  constructor(
    message: string,
    readonly resetsAt: string | null,
  ) {
    super(message);
  }
}

/** A call as the host makes it: `RunInput` plus where in the pipeline it comes from. `taskId` and `stage`
 *  are never read from a request body (the route parses `RunInput`, which has neither); a call that
 *  names a `stage` is the pipeline's own, the only kind whose context and answer a span may carry. */
export type HostRunInput = RunInput & { taskId?: string; stage?: string };

/** Who is calling, as the process knows it. `own` is passed by the machine's in-process callers only; the HTTP route never passes it,
 *  so a decision record is the machine's own (`origin: "machine"`) whatever an `X-Luna-Client` header says. */
export interface RunOptions {
  own?: boolean;
  /** A repository the run reads: a throwaway copy of its tracked files (`PackRunsDeps.copyRepo`) is mounted read-only in place of the empty /work, never the folder itself. Only the machine's own routes set it (`POST /ticket-chat`, after checking the repo is one it knows); `POST /runs` cannot, and the pack must be an agent pack that may read. */
  readRepo?: string;
  /** Hands the run its pack's bridged design tools (RFC 0013). Only the machine's own design routes set it. The caller holds the machine's API token, so it is the operator: the grant rule treats it as trusted (D5). The sandbox and the prompt still treat every input and every bridged result as untrusted data. */
  bridge?: { repoPath: string };
  /** Runs a browser pack on one of the repository's declared QA targets: the QA image, the target's hosts on the egress list, and the credential its `env:` names, by value only in the container's environment. */
  qa?: { repoPath: string; target: QaTarget };
}

export interface PackRunsPort {
  /** `signal` is the request's: when it aborts, a waiting call is dropped and a running one stopped. */
  run(input: HostRunInput, client: string | null, signal?: AbortSignal, options?: RunOptions): Promise<RunResult>;
}

/** The port the machine's own code calls: every call is marked `own`, so its decision records read `origin: "machine"`. The HTTP route gets the
 *  runs themselves, never this wrapper. */
export function ownCalls(runs: PackRunsPort): PackRunsPort {
  // A call made while a card's stage runs names the card (`task-scope.ts`); a call that already names one keeps its own.
  return { run: (input, client, signal, options) => runs.run(input.taskId === undefined && currentTask() !== undefined ? { ...input, taskId: currentTask()! } : input, client, signal, { ...options, own: true }) };
}

export interface PackRunsDeps {
  /** The base stage image; the same one the packs run in. */
  image: string;
  credentials: Credentials;
  stateDir: string;
  store: PackRunStore;
  /** Replaces the docker sandbox; tests pass a fake. */
  sandbox: (run: SandboxRun) => Promise<SandboxResult>;
  /** The list a pack run may reach; absent, the run joins an ordinary bridge as before. */
  egress?: EgressPolicy;
  /** The machine's sandbox policy: each call's container is sized by it, as an untrusted input. */
  policies?: Pick<PolicyStore, "for">;
  /** The machine's judge for the factory's tool-call guard (RFC 0012, Track C), bound late. Absent, runs have no judge. */
  guardJudge?: OneRunDeps["guardJudge"];
  /** Reads the factory's guard calls from a run's out folder (`SandboxPort.readGuardCalls`). */
  readGuardCalls?: OneRunDeps["readGuardCalls"];
  now?: () => Date;
  /** Makes `dest` a copy of the tracked files of the repository `repo`, for a run's `readRepo`; absent, such a run fails (the live folder is never mounted). */
  copyRepo?: (repo: string, dest: string) => Promise<void>;
  /** The MCP client of a run with `bridge` (one per run, closed when it ends), and what the machine's `mcp.yaml` says of untrusted callers. */
  mcpFor?: () => Mcp;
  mcpUntrusted?: "allow" | "deny";
  /** The QA image a run with `qa` needs; absent, such a run fails. */
  qaImage?: string;
  /** Where a QA target's credential is read from; only a run with `qa` reads it. (`secrets` above is for redaction.) */
  qaSecrets?: Pick<SecretStore, "load">;
  /** Calls at once; defaults to PACK_RUNS_MAX. */
  max?: number;
  /** Calls that may wait; defaults to PACK_RUNS_QUEUE. */
  queue?: number;
  /** The machine's daily ceiling and the day's spend (stage runs and pack runs); none when absent. */
  budget?: { dailyUsd: number | null; spentTodayUsd: () => Promise<number> };
  /** The monthly caps per engine: told about every call with a cost, to raise their alerts. */
  engineBudgets?: Pick<EngineBudgetWatch, "afterRun">;
  /** The credentials whose usage window the pipeline holds right now: a fallback never goes to one. */
  latched?: () => CredentialOwner[];
  /** One line per call; defaults to console.log. Never the context nor the answer. */
  log?: (line: string) => void;
  /** Where each call is reported as a span; the no-op without a backend. */
  telemetry?: Telemetry;
  /** Where a decision pack's validated answer is kept with its context (RFC 0005 wave 7); none keeps nothing. */
  decisions?: DecisionAppender;
  /** Secret values to redact from the context a record stores (the shapes of tokens are always redacted); none by default. */
  secrets?: () => Readonly<Record<string, string>>;
  /** What the call's repository lets the machine keep (its `learning` section) and the repository's folder name; absent, the defaults and no repository.
   *  It can only lower what the machine's own switches allow: `MACHINE_DECISIONS=off` (no `decisions`) and `MACHINE_TRACES` (the telemetry's mode) stay ceilings. */
  learning?: (taskId: string | undefined) => Promise<{ repo: string | null; learning: LearningPolicy }>;
}

/** The `learning` section of a repository's `luna.yaml`, as the machine reads it. */
export type LearningPolicy = FactoryConfig["learning"];
const KEEP_ALL: { repo: string | null; learning: LearningPolicy } = { repo: null, learning: { records: true, context: "full", truth: true, traces: "host" } };
const MODE_RANK = { off: 0, metadata: 1, host: 2, full: 3 } as const;

/** `resetsAt` as the run reported it (epoch seconds, or a string from an older runner), as ISO. */
function resetsIso(resetsAt: number | string | null): string | null {
  if (resetsAt === null) return null;
  const date = typeof resetsAt === "number" ? new Date(resetsAt * 1000) : new Date(resetsAt);
  return Number.isNaN(date.getTime()) ? null : date.toISOString();
}

const isPrivate = (context: PackContext): boolean => (context as { conversation?: { private?: unknown } }).conversation?.private === true;
/** A guard judge call holds the arguments of a tool call and a ticket's text, so no transcript of it leaves the machine. */
const isGuard = (context: PackContext): boolean => (context as { check?: { kind?: unknown } }).check?.kind === "guard";

const usd = (value: number) => `$${value.toFixed(2)}`;

/** Why an engine cannot run a call, as the error the route answers. */
function unavailable(engine: EngineId, found: { reason: string; code?: "disabled" | "budget" }): Error {
  const message = `${engine}: ${found.reason}`;
  if (found.code === "disabled") return new RunEngineDisabledError(message);
  return found.code === "budget" ? new RunEngineBudgetError(message) : new RunNoCredentialError(message);
}

/** Of two usage limits, the one whose window opens first: what a client waits for to try again. */
function sooner(a: RunRateLimitedError | null, b: RunRateLimitedError): RunRateLimitedError {
  if (!a?.resetsAt) return b;
  return b.resetsAt && b.resetsAt < a.resetsAt ? b : a;
}

export class PackRuns implements PackRunsPort {
  private active = 0;
  /** The latest call of each laned pack: its stop, and when it has ended. */
  private readonly lanes = new Map<PackId, { stop: AbortController; done: Promise<void> }>();
  private readonly waiting: Array<{ grant: () => void }> = [];
  private readonly now: () => Date;
  private readonly log: (line: string) => void;
  private readonly telemetry: Telemetry;

  constructor(private readonly deps: PackRunsDeps) {
    this.now = deps.now ?? (() => new Date());
    this.log = deps.log ?? ((line) => console.log(line));
    this.telemetry = deps.telemetry ?? noTelemetry();
  }

  /** Removes run folders a crash left behind: they hold a client's context. */
  async clearLeftovers(): Promise<void> {
    await rm(join(this.deps.stateDir, PACK_RUNS_DIR), { recursive: true, force: true });
  }

  async run(request: HostRunInput, client: string | null, signal?: AbortSignal, options: RunOptions = {}): Promise<RunResult> {
    const { pack } = request;
    if (!isContextPack(pack)) throw new NotOnDemandError(`${pack} is not run on demand: only ${Object.keys(PACKS).filter((id) => isContextPack(id as PackId)).join(", ")} are`);
    let engine = request.engine ?? PACKS[pack].engines.default;
    const problem = engineProblem(pack, engine);
    if (problem) throw new EngineNotAllowedError(problem);
    // A programming error, not a client's: the route that sets `readRepo` names a pack that reads.
    if (options.readRepo !== undefined && !(PACKS[pack].kind === "agent" && PACKS[pack].access.read === true)) throw new Error(`${pack} has no read access: it cannot be given a repository to read`);
    // A context that does not fit the pack is a ZodError: the route's 400.
    const context = contextSchema(pack).parse(request.context);
    // A decision pack's default engine that cannot run (no credential, runtime off) gives way to
    // the pack's next fallback that can (RFC 0005 rule 1); an engine the caller named never does.
    const found = await this.deps.credentials.check(engine);
    if (!found.available) {
      if (request.engine !== undefined || PACKS[pack].kind !== "decision") throw unavailable(engine, found);
      const next = await this.available(pack, engine, found);
      this.log(`run: ${pack} moves to ${next} for want of ${engine}: ${found.reason}`);
      engine = next;
    }
    await this.checkBudget();

    const attempt = async (stop: AbortSignal | undefined, waited: boolean): Promise<RunResult> => {
      // Calls ahead in the queue may have spent the day's ceiling meanwhile.
      if (waited) await this.checkBudget();
      // A usage limit moves the call to the pack's next fallback engine, in the same place; the
      // client hears rate_limited only once there is none left to try.
      const tried: EngineId[] = [];
      let movedFrom: EngineId | null = null;
      let limit: RunRateLimitedError | null = null;
      for (;;) {
        // A decision pack whose engine the caller left to it does not sit out a long agent run that holds the login (Codex: one run
        // at a time): it waits a little, then moves to its fallback like after a usage limit, instead of failing as skipped.
        const mayMove = request.engine === undefined && PACKS[pack].kind === "decision" && fallbackCandidates(PACKS[pack], [...tried, engine]).length > 0;
        const loginWaitMs = mayMove ? LOGIN_BUSY_WAIT_MS : LOGIN_WAIT_MS[pack];
        try {
          return await this.once(pack, context, engine, client, stop, movedFrom, { taskId: request.taskId, stage: request.stage, own: options.own === true, ...(options.readRepo !== undefined ? { readRepo: options.readRepo } : {}), ...(options.bridge ? { bridge: options.bridge } : {}), ...(options.qa ? { qa: options.qa } : {}), ...(loginWaitMs !== undefined ? { credentialWaitMs: loginWaitMs } : {}) });
        } catch (thrown) {
          if (thrown instanceof RunCredentialBusyError && mayMove) {
            tried.push(engine);
            const next = stop?.aborted ? null : await this.fallback(pack, tried, false);
            if (!next) throw thrown;
            this.log(`run: ${pack} moves to ${next}: ${engine}'s login is held by another run`);
            movedFrom = engine;
            engine = next;
            continue;
          }
          if (!(thrown instanceof RunRateLimitedError)) throw thrown;
          tried.push(engine);
          limit = sooner(limit, thrown);
          const next = stop?.aborted ? null : await this.fallback(pack, tried, true);
          if (!next) throw limit;
          this.log(`run: ${pack} moves to ${next} after ${engine} rate limit`);
          movedFrom = engine;
          engine = next;
        }
      }
    };

    if (LANE_PACKS.has(pack)) return this.inLane(pack, signal, (stop) => attempt(stop, false));
    const waited = await this.acquire(signal);
    try {
      return await attempt(signal, waited);
    } finally {
      this.release();
    }
  }

  /** Runs `work` as the only call of `pack`'s lane: the call before it, running or waiting, is stopped, and `work` starts once that call has ended
   *  (its container gone). `work` gets the caller's signal joined with the lane's own. */
  private async inLane<T>(pack: PackId, signal: AbortSignal | undefined, work: (stop: AbortSignal) => Promise<T>): Promise<T> {
    const before = this.lanes.get(pack);
    before?.stop.abort();
    const stop = new AbortController();
    let end!: () => void;
    const done = new Promise<void>((resolve) => (end = resolve));
    this.lanes.set(pack, { stop, done });
    try {
      await before?.done;
      const joined = signal ? AbortSignal.any([signal, stop.signal]) : stop.signal;
      if (joined.aborted) throw new RunAbortedError(signal?.aborted ? "the client left before the run started" : `a newer ${pack} call replaced this one`);
      return await work(joined);
    } finally {
      end();
      if (this.lanes.get(pack)?.stop === stop) this.lanes.delete(pack);
    }
  }

  /** The first of the pack's fallback engines that can run, when its default cannot (`found` says why).
   *  With none, throws naming every engine tried and what each lacks. */
  private async available(pack: ContextPackId, first: EngineId, found: { reason: string; code?: "disabled" | "budget" }): Promise<EngineId> {
    const problems: Array<[EngineId, { reason: string; code?: "disabled" | "budget" }]> = [[first, found]];
    for (const candidate of fallbackCandidates(PACKS[pack], [first])) {
      const check = await this.deps.credentials.check(candidate);
      if (check.available) return candidate;
      problems.push([candidate, check]);
    }
    if (problems.length === 1) throw unavailable(first, found);
    const codes = new Set(problems.map(([, p]) => p.code));
    const message = `no engine can run ${pack}: ${problems.map(([e, p]) => `${e}: ${p.reason}`).join("; ")}`;
    const only = codes.size === 1 ? [...codes][0] : undefined;
    if (only === "disabled") throw new RunEngineDisabledError(message);
    throw only === "budget" ? new RunEngineBudgetError(message) : new RunNoCredentialError(message);
  }

  /** The pack's next fallback after `tried` hit a usage limit or a held login: one whose window neither a
   *  tried engine nor the pipeline holds, and whose credential this machine has; else null. Only a usage
   *  limit (`limit`) adds the other family's stand-in: a held login keeps the pack's own fallback list. */
  private async fallback(pack: ContextPackId, tried: EngineId[], limit: boolean): Promise<EngineId | null> {
    const held = new Set<CredentialOwner>([...tried.map(credentialOwner), ...(this.deps.latched?.() ?? [])]);
    for (const candidate of limit ? limitCandidates(PACKS[pack], tried) : fallbackCandidates(PACKS[pack], tried)) {
      if (held.has(credentialOwner(candidate))) continue;
      if ((await this.deps.credentials.check(candidate)).available) return candidate;
    }
    return null;
  }

  /** One run of the pack on one engine, in a place already taken: its answer, or the error that ended it. */
  private async once(pack: ContextPackId, context: PackContext, engine: EngineId, client: string | null, signal?: AbortSignal, movedFrom: EngineId | null = null, origin: { taskId?: string; stage?: string; own?: boolean; readRepo?: string; bridge?: { repoPath: string }; qa?: { repoPath: string; target: QaTarget }; credentialWaitMs?: number } = {}): Promise<RunResult> {
    const startedAt = this.now();
    const t0 = Date.now();
    const policy = await this.learningOf(origin.taskId);
    // A repository can lower the trace mode of its own runs, never raise it above the machine's. Its default, `host`, is no cap:
    // a repository that says nothing leaves the machine's own mode (`full` included) alone.
    const mode = policy.learning.traces === "host" ? this.telemetry.mode : (["off", "metadata", "host", "full"] as const)[Math.min(MODE_RANK[this.telemetry.mode], MODE_RANK[policy.learning.traces])]!;
    const span = mode === "off" ? noTelemetry().run({ kind: "pack", pack, engine, client }) : this.telemetry.run({ kind: "pack", pack, engine, client });
    // Slack text never reaches a trace by default, public or private: the span is told before a container starts.
    if (contextHoldsSlack(context) || readsSlackText()) span.holdsSlackText();
    const keepsMore = mode === "host" || mode === "full";
    if (movedFrom) span.event("engine", { engine, reason: `fallback after ${movedFrom} rate limit` });
    const runDir = join(this.deps.stateDir, PACK_RUNS_DIR, `${pack}-${randomUUID()}`);
    const work = join(runDir, "work");
    let usage: RunResult["usage"] = { model: "", engine, turns: 0, durationMs: 0, costUsd: null };
    let answer: Record<string, unknown> | null = null;
    let failure: Error | null = null;
    let facts: RunFacts = {};
    let info: RunInfo | null = null;
    let decided: ReturnType<typeof applyPolicy> | null = null;
    try {
      if (origin.readRepo === undefined) await mkdir(work, { recursive: true });
      else {
        // The model reads a throwaway copy of the tracked files (no .env, keys or remote URLs from the checkout), never the folder itself.
        if (!this.deps.copyRepo) throw new Error("this machine cannot copy a repository for a run to read");
        await this.deps.copyRepo(origin.readRepo, work);
      }
      const input = buildContextPackInput(pack, context, engine);
      const extras = await this.designExtras(pack, origin, runDir);
      const run = await runPackOnce(
        { ...extras, name: `hardness-run-${pack.replace(/_/g, "-")}-${runDir.slice(-12)}`, image: extras.image ?? this.deps.image, runDir, worktree: work, input, engine, labels: { luna: "run" }, extraEnv: mode === "full" ? span.childEnv() : {}, ...(origin.credentialWaitMs !== undefined ? { credentialWaitMs: origin.credentialWaitMs } : {}), signal },
        { credentials: this.deps.credentials, sandbox: this.deps.sandbox, ...(this.deps.policies ? { policies: this.deps.policies } : {}), ...(this.deps.egress ? { egress: this.deps.egress } : {}), ...(this.deps.guardJudge ? { guardJudge: this.deps.guardJudge } : {}), ...(this.deps.readGuardCalls ? { readGuardCalls: this.deps.readGuardCalls } : {}) },
      );
      // The factory's guard calls: one line in fixed words, never a call's text.
      if (run.guard?.length) this.log(`run: ${pack} guard: ${run.guard.length} call(s) logged, ${run.guard.filter((entry) => entry.verdict === "blocked").length} blocked`);
      if (run.error !== null) failure = signal?.aborted ? new RunAbortedError("the client left: the run was stopped") : run.credentialBusy ? new RunCredentialBusyError(run.error) : new RunFailedError(run.error);
      else {
        const out = run.output;
        const errorOf = "conversation" in context || "slack" in context || "chat" in context ? messageRunError : outputError;
        usage = { model: out.usage.model, engine, turns: out.usage.turns, durationMs: out.usage.durationMs, costUsd: out.usage.costUsd, ...(out.usage.tokens ? { tokens: { ...out.usage.tokens, cached: out.usage.tokens.cached ?? 0 } } : {}) };
        facts = runFacts(out.run);
        info = out.run ?? null;
        if (!out.ok) failure = out.rateLimited ? new RunRateLimitedError(errorOf(out), resetsIso(out.resetsAt)) : new RunFailedError(errorOf(out));
        else {
          const parsed = PACKS[pack].answer.safeParse(out.answer);
          if (parsed.success) {
            answer = parsed.data as Record<string, unknown>;
            const found = PACKS[pack];
            if (found.kind === "decision") decided = applyPolicy(found, answer);
          } else failure = new RunFailedError(`the answer did not match the schema: ${parsed.error.issues.map((i) => `${i.path.join(".")}: ${i.message}`).join("; ")}`);
        }
      }
    } catch (thrown) {
      // The credential went between the check and the run: nothing ran, so nothing is recorded.
      if (thrown instanceof NoCredentialError) failure = new RunNoCredentialError(`${engine}: ${thrown.message}`);
      else failure = new RunFailedError(thrown instanceof Error ? thrown.message : String(thrown));
    } finally {
      // The span ends first: in `full` mode it reads the transcript the folder still holds.
      // What the run is recorded as when the result names no model: the pinned ID it was started on.
      if (!usage.model) usage.model = resolveEngine(engine).modelId;
      if (usage.durationMs === 0) usage.durationMs = Date.now() - t0;
      if (failure instanceof RunRateLimitedError) span.event("rate_limited", { resetsAt: failure.resetsAt });
      // What the span carries from the call is worked out first, and a failure there is only a span without it: the span still ends and the run folder still goes.
      let carried: { input: Record<string, unknown>; output: Record<string, unknown> } | null = null;
      if (keepsMore && decided && origin.own === true) {
        try {
          carried = { input: this.spanInput(context) as Record<string, unknown>, output: redactDeep({ answer: answer!, verdicts: decided.verdicts, overall: decided.overall }, this.scrubber()) as Record<string, unknown> };
        } catch (thrown) {
          console.warn(`run: could not prepare the span's input: ${thrown instanceof Error ? thrown.message : String(thrown)}`);
        }
      }
      await span.end({
        outcome: failure === null ? "pass" : failure instanceof RunRateLimitedError ? "rate_limited" : "fail",
        engine,
        error: failure?.message ?? null,
        model: usage.model,
        turns: usage.turns,
        costUsd: usage.costUsd,
        tokens: usage.tokens ?? null,
        durationMs: usage.durationMs,
        info,
        // A transcript holds the model's own text (the draft reply to a DM) and a client's context: only the machine's own call, and
        // never a private conversation's, may send it, and what leaves passes the stored copy's redaction and the personal-data masking.
        ...(keepsMore && origin.own === true && !isPrivate(context) && !isGuard(context) ? { transcriptPath: join(runDir, "transcript.log"), scrub: this.scrubber() } : {}),
        ...(carried ?? {}),
      });
      await rm(runDir, { recursive: true, force: true }).catch(() => {});
    }
    const recordId = decided && answer ? await this.keep({ pack, engine, model: usage.model, client, taskId: origin.taskId, stage: origin.stage, own: origin.own === true, policy, context, answer, decided, usage, movedFrom, traceId: span.traceId() }) : undefined;
    if (!(failure instanceof RunNoCredentialError)) await this.record({ pack, engine, model: usage.model, client, taskId: origin.taskId, ok: failure === null, error: failure?.message ?? null, turns: usage.turns, durationMs: usage.durationMs, costUsd: usage.costUsd, startedAt: startedAt.toISOString(), endedAt: this.now().toISOString(), ...facts });
    if (usage.costUsd) await this.deps.engineBudgets?.afterRun(engine, { taskId: null, repo: null }).catch((thrown: unknown) => console.warn(`run: could not check the engine's cap: ${thrown instanceof Error ? thrown.message : String(thrown)}`));
    const cost = usage.costUsd === null ? "" : ` · $${usage.costUsd.toFixed(4)}`;
    this.log(failure ? `run: ${pack} on ${engine}${client ? ` for ${client}` : ""} failed: ${failure.message}` : `run: ${pack} on ${engine}${client ? ` for ${client}` : ""}, ${usage.turns} turn(s)${cost}`);
    if (failure) throw failure;
    return { answer: answer!, usage, ...(recordId ? { recordId } : {}) };
  }

  /** The run's bridged tools and its QA target, for a call that asks for them (the design routes); nothing for any other. Never throws past its own failures: they are the run's. */
  private async designExtras(pack: ContextPackId, origin: { bridge?: { repoPath: string }; qa?: { repoPath: string; target: QaTarget } }, runDir: string): Promise<Partial<OneRun>> {
    const extras: Partial<OneRun> = {};
    if (origin.qa) {
      const { repoPath, target } = origin.qa;
      if (!this.deps.qaImage) throw new Error("this machine has no QA image (pnpm runner-qa:build): the audit cannot run");
      const names = target.credential?.startsWith("env:") ? [target.credential.slice(4)] : [];
      if (names.length > 0) {
        if (!this.deps.qaSecrets) throw new Error(`${names[0]} is not set for this repository: this machine has no secrets store`);
        const loaded = await this.deps.qaSecrets.load(repoPath, names);
        if (loaded.missing.length > 0) throw new Error(`${loaded.missing.map((m) => m.name).join(", ")} is not set for this repository`);
        extras.secrets = loaded.values;
      }
      extras.image = this.deps.qaImage;
      extras.egressTargets = targetHosts([target]);
    }
    const grants = PACKS[pack].kind === "agent" ? PACKS[pack].access.bridge : [];
    if (origin.bridge && grants.length > 0 && this.deps.mcpFor) {
      const mcp = this.deps.mcpFor();
      try {
        const repoDesign = (await this.deps.policies?.for(origin.bridge.repoPath))?.design;
        // An on-demand call comes from the operator's own board or notch, so the grant rule sees it as trusted (D5); nothing else about the run is.
        const { tools } = await bridgeFor({ mcp, pack: grants, repo: repoDesign && repoDesign !== "off" ? repoDesign.servers ?? {} : {}, trust: "trusted", untrusted: this.deps.mcpUntrusted ?? "deny" });
        if (tools.length > 0) {
          // The rows are for cards; an on-demand run has none.
          extras.bridge = { tools, mcp, designDir: join(runDir, "design"), log: (_row: McpCallRow) => {} };
          return extras;
        }
      } catch (error) {
        await mcp.close().catch(() => {});
        throw error;
      }
      await mcp.close().catch(() => {});
    }
    return extras;
  }

  /** What a span of the machine's own decision call carries as input: the stored copy of the context (secrets redacted, a private
   *  conversation's text gone) with email addresses and phone numbers masked. A private conversation's span says only that it was one. */
  /** The machine's secret values, then the token shapes, then email addresses and phone numbers: what any text bound for the trace tool passes. */
  private scrubber(): (text: string) => string {
    const secret = secretRedactor(this.deps.secrets?.() ?? {});
    return (text) => maskPii(redact(secret(text)));
  }

  private spanInput(context: PackContext): { context: Record<string, unknown> } | { private: true } {
    const stored = recordContext(context as Record<string, unknown>, { secrets: this.deps.secrets?.() ?? {} });
    if (isPrivate(context)) return { private: true };
    return { context: redactDeep(stored.context, this.scrubber()) as Record<string, unknown> };
  }

  /** Keeps a decision pack's validated answer with its context; the record's id, or undefined when none was kept.
   *  A log that cannot write never fails the call. */
  private async learningOf(taskId: string | undefined): Promise<{ repo: string | null; learning: LearningPolicy }> {
    try {
      return (await this.deps.learning?.(taskId)) ?? KEEP_ALL;
    } catch (thrown) {
      console.warn(`run: could not read the repository's learning section, using the defaults: ${thrown instanceof Error ? thrown.message : String(thrown)}`);
      return KEEP_ALL;
    }
  }

  private async keep(call: { policy: { repo: string | null; learning: LearningPolicy }; pack: PackId; engine: EngineId; model: string; client: string | null; taskId?: string; stage?: string; own: boolean; context: PackContext; answer: Record<string, unknown>; decided: ReturnType<typeof applyPolicy>; usage: RunResult["usage"]; movedFrom: EngineId | null; traceId: string | null }): Promise<string | undefined> {
    if (!this.deps.decisions || !call.policy.learning.records) return undefined;
    // The stored copy is redacted, and a private conversation's text is gone; the model was given the real context.
    const stored = recordContext(call.context as Record<string, unknown>, { secrets: this.deps.secrets?.() ?? {} });
    const record: DecisionRecord = {
      schema: 1,
      id: randomUUID(),
      pack: call.pack,
      engine: call.engine,
      model: call.model,
      at: this.now().toISOString(),
      client: call.client,
      ...(call.taskId !== undefined ? { taskId: call.taskId } : {}),
      ...(call.stage !== undefined ? { stage: call.stage } : {}),
      // `context: "answers"` keeps the answer and nothing the model read: the record can still take a truth, it cannot become a case.
      // A client's record keeps its answer and not its context (as the log's header says): the machine's own calls keep the context, unless the repository asks for answers only.
      context: call.policy.learning.context === "answers" || !call.own ? {} : stored.context,
      ...(call.policy.repo ? { repo: call.policy.repo } : {}),
      answer: call.answer,
      verdicts: call.decided.verdicts,
      overall: call.decided.overall,
      traceId: call.traceId,
      origin: call.own ? "machine" : "client",
      ...((call.context as { conversation?: { private?: unknown } }).conversation?.private === true ? { private: true } : {}),
      // No repository is known to a pack call yet: what the machine did is the verdict under the pack's own bars.
      acted: { overall: call.decided.overall, below: call.decided.below, overrides: false },
      usage: { costUsd: call.usage.costUsd, durationMs: call.usage.durationMs, ...(call.movedFrom ? { movedFrom: call.movedFrom } : {}) },
      redacted: call.policy.learning.context === "answers" || !call.own ? 0 : stored.redacted,
    };
    try {
      await this.deps.decisions.append(record);
      return record.id;
    } catch (thrown) {
      console.warn(`run: could not keep the decision record: ${thrown instanceof Error ? thrown.message : String(thrown)}`);
      return undefined;
    }
  }

  private async record(run: PackRunRecord): Promise<void> {
    try {
      await this.deps.store.record(run);
    } catch (thrown) {
      console.warn(`run: could not record the run: ${thrown instanceof Error ? thrown.message : String(thrown)}`);
    }
  }

  private async checkBudget(): Promise<void> {
    const budget = this.deps.budget;
    if (!budget || budget.dailyUsd === null) return;
    const spent = await budget.spentTodayUsd();
    if (spent >= budget.dailyUsd) throw new RunOverBudgetError(`budget: ${usd(spent)} spent today of ${usd(budget.dailyUsd)}`);
  }

  /** Takes a place, waiting for one when all are taken; true when it waited. Rejects with
   *  QueueFullError when the waiting list is full, RunAbortedError when the client left first. */
  private async acquire(signal?: AbortSignal): Promise<boolean> {
    if (signal?.aborted) throw new RunAbortedError("the client left before the run started");
    if (this.active < (this.deps.max ?? PACK_RUNS_MAX)) {
      this.active++;
      return false;
    }
    const queue = this.deps.queue ?? PACK_RUNS_QUEUE;
    if (this.waiting.length >= queue) throw new QueueFullError(`${this.active} call(s) running and ${this.waiting.length} waiting: try again shortly`);
    // A finishing call hands its place straight to the next one waiting.
    await new Promise<void>((resolve, reject) => {
      const entry = {
        grant: () => {
          signal?.removeEventListener("abort", onAbort);
          resolve();
        },
      };
      const onAbort = () => {
        const at = this.waiting.indexOf(entry);
        if (at >= 0) this.waiting.splice(at, 1);
        reject(new RunAbortedError("the client left before the run started"));
      };
      signal?.addEventListener("abort", onAbort, { once: true });
      this.waiting.push(entry);
    });
    return true;
  }

  private release(): void {
    const next = this.waiting.shift();
    if (next) next.grant();
    else this.active--;
  }
}
