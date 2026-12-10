// One pack run in the stage container outside the task pipeline: only the engine's credential,
// prepared under the run folder and released once the container is gone; the input written to
// /in, the container run by the docker sandbox like every stage, /out/result.json read back and
// validated. The Slack triage runner, Jira intake and the replay evals (evals/run.ts) run a pack this way.
import { type EngineId, type GuardMode, GUARD_RUN_ENDED, PACKS, type StageInput, StageOutput, credentialOwner, helpersOn, resolveEngine, STAGE_FILE } from "@hardness/contracts";
import { mkdir, readFile, rm } from "node:fs/promises";
import { join } from "node:path";

import { CredentialWaitError, type Credentials } from "@application/shared/ports/credentials.ts";
import { GUARD_ANSWERS_MOUNT, type GuardEntry, type GuardJournal, type RunGuardJudge, type SandboxResult, type SandboxRun } from "@application/shared/ports/sandbox.ts";
import type { BridgedTool } from "@hardness/contracts";
import type { Trust } from "@hardness/domain/shared";
import { DEFAULT_GUARD_BOUNDS, sandboxSizeOf, stageGuardPolicy } from "@hardness/domain/shared";
import type { EgressPolicy } from "@application/sandbox/egress-policy.ts";
import type { Mcp } from "../mcp.ts";
import type { PolicyStore } from "@application/projects/policy.ts";
import { buildWatch } from "@application/build/stages/build-watch.ts";
import { prepareStageCredentials } from "@application/build/stages/stage-credentials.ts";
import { bridgeGuard } from "@application/sandbox/bridge-guard.ts";
import { DESIGN_MOUNT, type McpCallRow, cappedRow, mcpAnswers } from "@application/e2e/stages/design-bridge.ts";

const MINUTE = 60_000;

export interface OneRun {
  /** The container's name. */
  name: string;
  image: string;
  /** The run folder: in/, out/, the transcript and the credential's per-run copy go here. */
  runDir: string;
  /** Mounted at /work: an empty folder, or a checkout the pack may read; read-only unless `writable`. */
  worktree: string;
  /** Mount /work writable, for a pack that edits and commits (an eval of implementing, verifying, ...). The folder must be one the
   *  host never runs git in afterwards (its `.git` is the agent's): commits come back only as bundles in /out/bundles. No git dir is ever mounted. */
  writable?: boolean;
  /** Who a writable run commits as: the container has no gitconfig of its own. */
  gitIdentity?: { name: string; email: string } | null;
  /** Also prepare the credential of each of the pack's helpers on another engine (verifying's second opinion on Codex), as the pack runner does
   *  (`prepareStageCredentials`), and add each helper's owner to the egress list. A helper's credential that is missing is left out with a note. */
  helperCredentials?: boolean;
  input: StageInput;
  /** The engine whose credential the run gets; the input names the same one. */
  engine: EngineId;
  labels: Record<string, string>;
  /** Extra container env: the run's trace context (RunSpan.childEnv()). */
  extraEnv?: Record<string, string>;
  /** Which list the run gets: the pack list (default, no repository) or the list a real run of an agent pack gets (an eval measures what runs). */
  egressKind?: "pack" | "github" | "agent";
  /** How long to wait for a login another run holds (the Codex one is one run at a time); absent, the run's own time limit. */
  credentialWaitMs?: number;
  /** Whose input the pack reads: `untrusted` (the default) for text from Slack, Jira, a client or a GitHub source with no trusted association; it picks the runtime and the cache. */
  trust?: Trust;
  /** The tool-call guard's mode for this run, in place of the machine policy's for its trust. Evals pass it (`--guard`). */
  guard?: GuardMode;
  signal?: AbortSignal;
  /** Host folders mounted read-only in the container (the parity reviewer's captures at /evidence/parity; an eval case's `mounts/`). Absent or empty adds nothing. */
  mounts?: Array<{ host: string; container: string; readOnly: true }>;
  /** The bridged tools of the run (RFC 0013): `input.bridge` is set to `tools`, `designDir` is mounted read-only at /design, and the machine answers the container's calls through `mcp` while it runs. The client is closed when the run ends. */
  bridge?: { tools: BridgedTool[]; mcp: Mcp; designDir: string; log: (row: McpCallRow) => void | Promise<void> };
  /** A browser pack's run: the hosts of its QA target for the egress list, the secret values it is handed (its target's credential), the app's network, the names it reaches directly, and values its output is cleaned of. */
  egressTargets?: string[];
  secrets?: Record<string, string>;
  alsoJoin?: string[];
  noProxy?: string[];
  redactValues?: Record<string, string>;
}

export interface OneRunDeps {
  /** `check` is needed only for a run with `helperCredentials`. */
  credentials: Pick<Credentials, "prepare"> & Partial<Pick<Credentials, "check">>;
  /** Runs the container: the docker sandbox's `runSandbox`; tests pass a fake. */
  sandbox: (run: SandboxRun) => Promise<SandboxResult>;
  /** The list a pack run with no repository may reach (its engine's hosts); absent, the run joins an ordinary bridge as before. */
  egress?: EgressPolicy;
  /** The machine's sandbox policy, as the policy store bounds it: the run's container size comes from it. Absent (tests), docker's defaults. */
  policies?: Pick<PolicyStore, "for">;
  /** The machine's judge for the factory's tool-call guard (RFC 0012, Track C). Absent (evals), the guard has no judge. */
  guardJudge?: { availableFor(layer: "factory"): Promise<boolean>; openRun(runId: string, taskId: string, trust: Trust): RunGuardJudge };
  /** Reads the factory's guard calls from a run's out folder (`SandboxPort.readGuardCalls`). Absent, the run reports none. */
  readGuardCalls?: (outDir: string) => Promise<GuardJournal>;
}

/** The run's result when the container left a readable one; `error` says why when it did not. */
export type OneRunResult =
  | { output: StageOutput; error: null; /** The factory's guard calls, when the run had a guard that logged some. */ guard?: GuardEntry[] }
  | { output: null; error: string; /** The login was held by another run for the whole wait: nothing ran. */ credentialBusy?: true; /** The stage guard blocked a call of an untrusted run in block mode: its output is not used. */ guardBlocked?: true; guard?: GuardEntry[] };

/** What the judge may read of a run: the input's own task and context, never the container's copy. The judge keeps the last 4000 characters. */
function taskTextOf(input: StageInput): string {
  const { guard: _guard, ...context } = input.context;
  return `${input.task.title}\n${input.task.description}\n${JSON.stringify(context)}`;
}

/** Runs `run.input` once. A missing credential rejects (NoCredentialError); every other failure,
 *  a credential another run held past the timeout included, is in `error`. */
export async function runPackOnce(run: OneRun, deps: OneRunDeps): Promise<OneRunResult> {
  // The bridge's client (and a stdio server's child) is closed however the run ends, a rejection before the container starts included.
  try {
    return await runOnce(run, deps);
  } finally {
    await run.bridge?.mcp.close().catch(() => {});
  }
}

/** The credential owners whose hosts the run's egress list opens: the engine's, and with `helperCredentials` each helper's on another engine. */
function ownersOf(run: OneRun): Array<ReturnType<typeof credentialOwner>> {
  const own = credentialOwner(run.engine);
  const pack = PACKS[run.input.pack];
  if (!run.helperCredentials || pack.kind === "decision") return [own];
  return [...new Set([own, ...helpersOn(pack, resolveEngine(run.engine).runtime).map((h) => credentialOwner(h.engine))])];
}

/** The credentials port with its `check`, which helper credentials need. */
function withCheck(credentials: OneRunDeps["credentials"]): Credentials {
  if (!credentials.check) throw new Error("runPackOnce: helperCredentials needs a credentials port with check");
  return credentials as Credentials;
}

async function runOnce(run: OneRun, deps: OneRunDeps): Promise<OneRunResult> {
  let credential;
  try {
    const wait = { signal: run.signal, timeoutMs: run.credentialWaitMs ?? run.input.limits.timeoutMs };
    credential = run.helperCredentials ? await prepareStageCredentials(withCheck(deps.credentials), PACKS[run.input.pack], run.engine, run.runDir, wait) : await deps.credentials.prepare(run.engine, run.runDir, wait);
  } catch (error) {
    if (error instanceof CredentialWaitError) return { output: null, error: error.message, ...(run.signal?.aborted ? {} : { credentialBusy: true as const }) };
    throw error;
  }
  const egress = deps.egress ? await deps.egress.for({ repoPath: null, kind: run.egressKind ?? "pack", owners: ownersOf(run), ...(credential.relay ? { relayed: ["claude" as const] } : {}), ...(run.egressTargets?.length ? { targets: run.egressTargets } : {}) }).catch((error) => credential.release().then(() => Promise.reject(error))) : undefined;
  // The container is sized by the machine's sandbox policy (cpu, memory, process limit, seccomp, runtime, which also run the daemon's start checks); the input is text a stranger may have written.
  const size = deps.policies ? sandboxSizeOf(await deps.policies.for(null).catch((error) => credential.release().then(() => Promise.reject(error))), run.trust ?? "untrusted") : undefined;
  const bridge = run.bridge;
  // The tool-call guard (RFC 0012, Track C): an agent pack gets the policy for the run's trust. The run's own mode wins (evals).
  const trust = run.trust ?? "untrusted";
  const machine = deps.policies ? (await deps.policies.for(null).catch((error) => credential.release().then(() => Promise.reject(error)))).bounds ?? DEFAULT_GUARD_BOUNDS : DEFAULT_GUARD_BOUNDS;
  const bounds = run.guard ? { guard: { trusted: run.guard, untrusted: run.guard, blockSeverity: machine.guard.blockSeverity } } : machine;
  const judged = PACKS[run.input.pack].kind === "agent" && deps.guardJudge !== undefined && (await deps.guardJudge.availableFor("factory").catch(() => false));
  const policy = PACKS[run.input.pack].kind === "agent" ? stageGuardPolicy(bounds, trust, judged) : null;
  // The hosts the repo's sandbox allows are no lure when a ticket names them.
  const guard = policy && egress?.allow?.length ? { ...policy, knownHosts: egress.allow.slice(0, 100) } : policy;
  const guardAnswers = join(run.runDir, "guard-answers");
  const guardBox = guard?.judge && deps.guardJudge ? deps.guardJudge.openRun(run.name, run.input.task.id, trust) : null;
  // A block notice stops an untrusted run in block mode, and nothing else: it can only make the outcome stricter.
  const holdsOnNotice = guard !== null && guard.mode === "block" && trust === "untrusted";
  let noticed = false;
  const stop = new AbortController();
  // The machine's own scan of bridged calls: agent code can write the mailbox without the factory's gate.
  const bridgeScan = bridgeGuard(guard, run.input);
  const stageInput: StageInput = guard ? { ...run.input, context: { ...run.input.context, guard: guard.judge ? { ...guard, answers: GUARD_ANSWERS_MOUNT } : guard } } : run.input;
  const spec: SandboxRun = {
    ...(egress ? { egress } : {}),
    ...(size ? { limits: size } : {}),
    name: run.name,
    image: run.image,
    runDir: run.runDir,
    worktree: run.worktree,
    writable: run.writable === true,
    gitDir: null,
    ...(run.gitIdentity ? { gitIdentity: run.gitIdentity } : {}),
    input: (bridge ? { ...stageInput, bridge: bridge.tools } : stageInput) as unknown as Record<string, unknown>,
    ...(guardBox ? { guardAnswers } : {}),
    timeoutMs: run.input.limits.timeoutMs,
    credential: { env: credential.env, mounts: credential.mounts, ...(credential.relay ? { relay: credential.relay } : {}) },
    labels: run.labels,
    extraEnv: run.extraEnv ?? {},
    signal: holdsOnNotice ? (run.signal ? AbortSignal.any([run.signal, stop.signal]) : stop.signal) : run.signal,
    ...(bridge || run.mounts?.length ? { mounts: [...(bridge ? [{ host: bridge.designDir, container: DESIGN_MOUNT, readOnly: true as const }] : []), ...(run.mounts ?? [])] } : {}),
    ...(run.secrets ? { secrets: run.secrets } : {}),
    ...(run.redactValues ? { redactValues: run.redactValues } : {}),
    ...(run.alsoJoin?.length ? { alsoJoin: run.alsoJoin } : {}),
    ...(run.noProxy?.length ? { noProxy: run.noProxy } : {}),
  };
  // The bridged tools are answered while the container runs, from its own mailbox; nothing else is watched.
  let watch: ReturnType<typeof buildWatch> | null = null;
  let boxClosed = false;
  const result = await Promise.resolve()
    .then(async () => {
      if (guardBox) await mkdir(guardAnswers, { recursive: true });
      if (bridge) await mkdir(bridge.designDir, { recursive: true });
      if (bridge || guardBox || holdsOnNotice) {
        watch = buildWatch({
          outDir: join(run.runDir, "out"),
          every: 500,
          log: () => {},
          onCommitted: async () => {},
          ...(bridge ? { onMcpRequest: mcpAnswers({ mcp: bridge.mcp, bridge: bridge.tools, designDir: bridge.designDir, log: bridge.log, ...(bridgeScan ? { screen: (request) => { const refusal = bridgeScan.screen(request); if (refusal !== null && holdsOnNotice) stop.abort(); return refusal; } } : {}) }), onMcpCapped: (request: Parameters<typeof cappedRow>[0]) => void Promise.resolve(bridge.log(cappedRow(request))).catch(() => {}) } : {}),
          ...(guardBox ? { onGuardRequest: (request: Parameters<RunGuardJudge["review"]>[0]) => guardBox.review(request, taskTextOf(run.input)), guardAnswers } : {}),
          ...(holdsOnNotice ? { onGuardBlock: () => { noticed = true; stop.abort(); } } : {}),
        });
      }
      return deps.sandbox(spec);
    })
    .finally(async () => {
      await (watch as ReturnType<typeof buildWatch> | null)?.stop();
      // The judge's folder goes with the run, after the container and the watch.
      if (!boxClosed) guardBox?.close();
      boxClosed = true;
      if (guardBox) await rm(guardAnswers, { recursive: true, force: true }).catch(() => {});
      await credential.release();
    });
  // The factory's own gate wrote its calls to events.jsonl. An untrusted run in block mode that has a blocked call, or a notice, is held: its output is not used.
  const journal = guard && guard.mode !== "off" && deps.readGuardCalls ? await deps.readGuardCalls(join(run.runDir, "out")).catch(() => null) : null;
  const merged = [...(journal?.entries ?? []), ...(bridgeScan?.entries ?? [])];
  const calls = merged.length > 0 ? merged : null;
  const guardKept = calls ? { guard: calls } : {};
  // The agent's code can delete the notice and write to the factory's files. So a cut or unreadable journal also holds the run, and so does a result that says the guard ended it.
  const strict = trust === "untrusted" && guard?.mode === "block";
  const journalUnsure = strict && journal !== null && (journal.truncated || journal.skipped > 0);
  const resultEnded = strict && (await readFile(join(run.runDir, "out", STAGE_FILE.result), "utf8").then((text) => text.includes(GUARD_RUN_ENDED), () => false));
  if (strict && (noticed || journalUnsure || resultEnded || calls?.some((entry) => entry.verdict === "blocked"))) return { output: null, error: "the stage guard blocked a tool call", guardBlocked: true, ...guardKept };
  if (result.aborted) return { output: null, error: "aborted", ...guardKept };
  if (result.timedOut) return { output: null, error: `timed out after ${run.input.limits.timeoutMs / MINUTE} minutes`, ...guardKept };
  const raw = await readFile(join(run.runDir, "out", STAGE_FILE.result), "utf8").catch(() => null);
  if (raw === null) return { output: null, error: `the container left no result (exit code ${result.exitCode})`, ...guardKept };
  let json: unknown;
  try {
    json = JSON.parse(raw);
  } catch {
    return { output: null, error: "unreadable result: not JSON" };
  }
  const output = StageOutput.safeParse(json);
  if (!output.success) return { output: null, error: `unreadable result: ${output.error.issues.map((i) => i.message).join("; ")}` };
  return { output: output.data, error: null, ...guardKept };
}

/** Why a run over someone's messages failed: never its summary, which may quote them, since the line is logged and kept. */
export const messageRunError = (output: StageOutput): string => (output.error ? outputError(output) : "the run gave no answer");

/** Why a readable result did not answer: its error, else its summary. */
export function outputError(output: StageOutput): string {
  return typeof output.error === "string" ? output.error : output.error ? JSON.stringify(output.error) : output.summary || "the stage failed";
}
