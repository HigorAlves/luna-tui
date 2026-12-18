// The regression sweep: a repo's own checks, run by script in the stage's container. Build runs it after the implementer's last slice is green
// (the checks whose paths cover the changed files and the files the graph names for them, the cheap whole-suite checks, lint, typecheck and format);
// Verify runs the same commands through `runChecks`. A failing check is a fact with a name and the tail of its output; the machine never asks a model.
import type { CheckSpec, ServiceSpec } from "@hardness/contracts";
import picomatch from "picomatch";

import type { BlockedRow } from "@application/shared/ports/sandbox.ts";
import type { ExecResult } from "@application/shared/ports/process.ts";
import { type CheckCommand, baseShaEnv, checkBudgetMs, checkCommand, checksBudget, reachOf } from "@hardness/domain/verify";
import { envBrokenDetail, noIdentityDetail } from "../env-broken.ts";
import type { Trust } from "@hardness/domain/shared";
import { type SessionExec, openChecksSession } from "./checks-session.ts";
import { rerunFailingFiles } from "./flaky-rerun.ts";

const TAIL_LINES = 60;
const GATE_NAME = /lint|type-?check|tsc|format|fmt|prettier|eslint|biome/i;

/** A line that says what failed, in the common runners (vitest, jest, mocha, pytest, cargo, go, turbo, biome/eslint, tsc), and a run that failed
 *  with no failing test: vitest's unhandled errors and pool timeouts, a worker that died, a heap out of memory (DISC-53: Build was handed only
 *  turbo's "Failed: @discover/api#test:unit"). */
export const FAILING_LINE = /\bFAIL\b|\bFAILED\b|✗|×|✖|AssertionError|error TS\d+|\bpanicked\b|--- FAIL|exited \(\d+\)|\bFailed: \S+#|Tests? +\d+ failed|Test Files +\d+ failed|\(\d+ tests? \| \d+ failed\)|❯ \S+:\d+:\d+|⎯+ (?:Unhandled (?:Errors?|Rejections?)|Uncaught (?:Exceptions?|Errors?)) ⎯|Vitest caught \d+ unhandled|\[vitest-(?:pool|worker)\]|\bErrors +\d+ errors?\b|JavaScript heap out of memory|FATAL ERROR:|Worker exited unexpectedly|Worker terminated due to reaching memory limit|\bdoes not meet\b.{0,80}\bthreshold|\bthresholds? (?:not met|exceeded)\b|\bbelow (?:the )?(?:minimum|threshold)\b/;
/** A line a passing test logs on purpose (vitest's `stderr |` header, a caught error it prints): not a failure, however it reads. */
export const LOGGED_LINE = /\bstderr \|/;
/** A file and a line: `src/a.ts:8:1`, `packages/x/y.tsx:12`. */
export const LOCATION = /\S+\.[A-Za-z]{1,5}:\d+/;
/** A linter's diagnostic header with no line number: Biome's `apps/x/a.test.ts format ━━━━`, a file, a rule, a rule of box characters. */
const DIAGNOSTIC_HEADER = /^\s*\S+\.[A-Za-z]{1,5}\s+\S.*━{3,}\s*$/;

/** Where the failing line at `i` happened: the nearest line above it, past up to two blank lines (Biome puts one between its header and its `×`),
 *  when that line names a file (`path:8:1 rule`, or Biome's `path format ━━━`) and is not itself a failure; null for anything else above. */
export function placeOf(lines: readonly string[], i: number): number | null {
  for (let j = i - 1, blanks = 0; j >= 0; j--) {
    const line = lines[j]!;
    if (line.trim() === "") {
      if (++blanks > 2) return null;
      continue;
    }
    return !FAILING_LINE.test(line) && (LOCATION.test(line) || DIAGNOSTIC_HEADER.test(line)) ? j : null;
  }
  return null;
}
const FAILING_MAX = 40;
/** How many lines after a failing line are kept with it, and what ends them early: a passing test's line. */
const EXPLAIN_LINES = 3;
const PASSED_LINE = /(^|\s)✓\s/;
/** GitHub Actions' timestamp at the start of each log line. */
const STAMP = /^\d{4}-\d\d-\d\dT[\d:.]+Z\s?/;
/** A runner's own notices, never what explains a failure: turbo's warnings and its telemetry note. */
const NOTICE_LINE = /\bWARNING\s+no output files|Attention: Turborepo|telemetry|Remote caching/;

/** The last lines of a check's output; a longer one that has failing lines ends with them, from wherever they are (DISC-53: turbo's last 60 lines were
 *  all warnings, and the implementer never saw which test failed). The failing lines come last, as the input to Build keeps the end of the text. */
/** Terminal colour and cursor codes: a coloured `FAIL` reads `\u001b[41mFAIL`, which no word boundary finds (DISC-53's vitest output). */
// biome-ignore lint/suspicious/noControlCharactersInRegex: the escape character is what is being removed.
export const ANSI = /\u001b\[[0-9;?]*[A-Za-z]/g;

/** The last lines kept before the failing lines, when there are any. */
const KEPT_END = 20;

export const tailOf = (text: string): string => {
  const lines = text.replace(ANSI, "").trimEnd().split("\n");
  const last = lines.slice(-TAIL_LINES);
  if (lines.length <= TAIL_LINES) return last.join("\n");
  // Each failing line with the one before it, where a linter or a runner names the file (Biome prints the path above its `×`).
  // Up to the end that is kept below: a failing line between the two was in neither.
  const head = lines.slice(0, -KEPT_END);
  const keep = new Set<number>();
  head.forEach((line, i) => {
    if (!FAILING_LINE.test(line) || LOGGED_LINE.test(line)) return;
    // The line that names the file (Biome's `path:8:1 rule` or `path format ━━━`, a blank line above its `×`): anything else above is a log, not the failure's place.
    const place = placeOf(head, i);
    if (place !== null) keep.add(place);
    keep.add(i);
    // The lines right after it say what failed and where: the assertion, the error, "This error originated in <file>" (DISC-53: an unhandled-errors
    // banner reached the investigator without its "window is not defined"). Up to EXPLAIN_LINES, until a passing test's log or the next failure.
    for (let j = i + 1, taken = 0; j < head.length && taken < EXPLAIN_LINES; j++) {
      const next = head[j]!;
      if (LOGGED_LINE.test(next) || PASSED_LINE.test(next) || NOTICE_LINE.test(next) || FAILING_LINE.test(next)) break;
      // A CI log stamps every line; one with only its stamp is blank.
      if (next.replace(STAMP, "").trim() === "") continue;
      keep.add(j);
      taken++;
    }
  });
  const failing = [...keep].sort((a, b) => a - b).map((i) => head[i]!).slice(-FAILING_MAX * 3);
  if (failing.length === 0) return last.join("\n");
  return [...last.slice(-KEPT_END), "--- failing lines, from the whole output ---", ...failing].join("\n");
};

/** The checks the sweep runs, in the repo's order: those whose `paths` cover a changed or impacted file (every one with paths when the change is unknown),
 *  the whole-suite checks (no `paths`) whose `minutes` hint is within `wholeSuiteMinutes`, and the lint, typecheck and format checks.
 *  A change that is only documentation brings no impact: its checks are those whose `paths` cover the documentation itself. */
export function selectSweep(checks: readonly CheckSpec[], changed: readonly string[] | null, impact: readonly string[], wholeSuiteMinutes: number): CheckSpec[] {
  const reach = reachOf(changed, impact);
  return checks.filter((check) => {
    if (check.paths && check.paths.length > 0) {
      if (reach === null) return true;
      const matches = picomatch(check.paths, { dot: true });
      return reach.some((path) => matches(path));
    }
    return GATE_NAME.test(check.name) || (check.minutes !== undefined && check.minutes <= wholeSuiteMinutes);
  });
}

export interface CheckReport {
  name: string;
  cmd: string;
  ok: boolean;
  tail: string;
  /** Wall time of the check's command, in milliseconds. Absent on a report from before it was timed. */
  ms?: number;
}

/** "12.3 s": a check's wall time as the logs say it. */
export const seconds = (ms: number): string => `${(ms / 1000).toFixed(1)} s`;

export interface CheckRun {
  reports: CheckReport[];
  /** One transcript block per command that ran. */
  log: string[];
  aborted: boolean;
  /** Exit 127: the runner image lacks the tool; no implementing attempt can fix that. */
  missingTool?: { cmd: string; tail: string };
  /** How each command that ran ended (by check name): its exit, whether it hit the budget's limit, and its whole output. Read to tell the environment's failure from the code's. */
  ended?: Record<string, { code: number; timedOut: boolean; text: string; ms?: number }>;
}

/** Exit codes of a process the environment ended: hung up, killed, terminated. */
const ENV_EXIT: Record<number, string> = { 129: "was hung up (SIGHUP)", 137: "was killed (SIGKILL), most likely out of memory", 143: "was terminated (SIGTERM)" };
const DISK_FULL = /ENOSPC|No space left on device|disk quota exceeded|not enough space on the disk/i;
const SANDBOX_FAILED = /Cannot connect to the Docker daemon|docker: Error response from daemon|OCI runtime (?:create|exec) failed|cannot start (?:a )?container|container \S{0,80} is not running/i;
const TOOL_MISSING = /command not found|executable file not found|: not found\s*$/im;

/** A runner such as turbo exits 1 when one of its tasks dies; the task's own exit is only in its text (`… exited (129)`). The exit of a task a signal
 *  ended (128 + the signal), when every task the text names ended that way; null when one failed on its own (exit 1) or none is named. */
function killedTaskExit(text: string): number | null {
  const codes = [...text.matchAll(/exited \((\d+)\)/g)].map((m) => Number(m[1]));
  return codes.length > 0 && codes.every((c) => c > 128 && c <= 143) ? codes[0]! : null;
}

/** What says a failed check died of the environment and not of the code, or null: a signal (exit 129, 137, 143), a command or tool that was not found
 *  (127), the check's time limit, a full disk or temp space, the sandbox itself failing. A run that printed failing tests is the code's, unless its exit
 *  or its output says one of the others. */
export function environmentalSignature(code: number, text: string, timedOut: boolean): string | null {
  if (code === 0) return null;
  if (timedOut) return "the check hit its time limit";
  if (ENV_EXIT[code]) return `the process ${ENV_EXIT[code]}, exit ${code}`;
  if (code === 127) return "the command or a tool was not found (exit 127)";
  const killed = killedTaskExit(text);
  if (killed !== null) return `a task was killed by a signal (exit ${killed})`;
  if (DISK_FULL.test(text)) return "the disk or temp space is full";
  if (SANDBOX_FAILED.test(text)) return "the sandbox itself failed";
  if (TOOL_MISSING.test(text) && !FAILING_LINE.test(text)) return "a tool was not found";
  return null;
}

/** The most telling line of a failing check's output: its first failing line, else its last line, cut. */
function tellingLine(tail: string): string {
  const lines = tail.split(/[\r\n]+/).map((l) => l.trim()).filter(Boolean);
  const line = lines.find((l) => FAILING_LINE.test(l) && !LOGGED_LINE.test(l)) ?? lines.at(-1) ?? "";
  return line.slice(0, 300);
}

/** The escalation detail when a check died of the environment after a second try: the contract's fault, a suggestion the next run can act on by itself, and what was tried. */
export function environmentDetail(check: { name: string; signature: string; tail: string; tries: number }, missingTool = false): Record<string, unknown> {
  const name = check.name.replace(/[`\n\r]/g, " ").slice(0, 80);
  return {
    escalation: "env_broken",
    envBroken: true,
    fault: "environment",
    step: "checks",
    reason: `The check \`${name}\` could not finish because of the environment, not the change: ${check.signature}.`,
    options: [missingTool ? `run the regression sweep again once the runner image has the tool; \`${name}\` could not find it` : `run the regression sweep again: \`${name}\` failed for the environment (${check.signature}), not for the code`],
    failing: tellingLine(check.tail),
    tried: [`ran \`${name}\` ${check.tries >= 2 ? "twice" : "once"}, and it failed the same way`],
  };
}

/** What the sweep remembers per card: the outcome of a sweep on a commit, by `sweepKey`. */
export interface SweepMemory {
  recall(key: string, run?: string): SweepOutcome | undefined;
  remember(key: string, outcome: SweepOutcome, run?: string): void;
}

/** The commit and the checks the sweep ran: the same pair is the same sweep. */
export const sweepKey = (head: string, checks: readonly string[]): string => `${head}\u0000${checks.join("\u0000")}`;

/** One memory per card, in this process (a restart forgets, and the next sweep simply runs). Bounded to the last cards. */
export function sweepMemoriesOf(): { for(taskId: string): SweepMemory } {
  const byTask = new Map<string, SweepMemory>();
  return {
    for(taskId) {
      let memory = byTask.get(taskId);
      if (!memory) {
        memory = sweepMemoryFor();
        byTask.set(taskId, memory);
        if (byTask.size > 50) byTask.delete(byTask.keys().next().value as string);
      }
      return memory;
    },
  };
}

/** Memory for the sweeps of one card, in this process: the last few outcomes. */
export function sweepMemoryFor(): SweepMemory {
  const seen = new Map<string, { outcome: SweepOutcome; run?: string }>();
  return {
    // A green sweep holds for the commit whenever it is asked; a failed one only within the run that found it: a failure that is a flake gets one fresh sweep in the next run.
    recall: (key, run) => {
      const entry = seen.get(key);
      return entry && (entry.outcome.status !== "failed" || (run !== undefined && entry.run === run)) ? entry.outcome : undefined;
    },
    remember: (key, outcome, run) => {
      seen.set(key, { outcome, ...(run !== undefined ? { run } : {}) });
      if (seen.size > 20) seen.delete(seen.keys().next().value as string);
    },
  };
}

type Exec = SessionExec<(command: string, args: string[], options: { share?: { cpu: number; memory: number }; cwd?: string; signal?: AbortSignal; timeoutMs?: number; idleTimeoutMs?: number; env?: NodeJS.ProcessEnv; services?: Record<string, ServiceSpec>; repoPath?: string; secrets?: string[]; trust?: Trust }) => Promise<ExecResult & { blocked?: BlockedRow[] }>>;

/** How much more memory the one retry of a check that died of memory gets (the docker adapter holds it to what the host has). */
export const MEMORY_RETRY_FACTOR = 2;
const OUT_OF_MEMORY = /heap out of memory|JavaScript heap|Reached heap limit|Cannot allocate memory|OOMKilled|std::bad_alloc|out of memory/i;
/** Whether a failed check died for lack of memory: killed (exit 137), or its output says it ran out. */
// A task a signal killed is treated as a memory death too: in a container at its memory limit the kill comes as SIGKILL or SIGHUP alike.
export const diedOfMemory = (code: number, text: string): boolean => code !== 0 && (code === 137 || OUT_OF_MEMORY.test(text) || killedTaskExit(text) !== null);

type RunChecksOptions = { /** Names of checks that run with `MEMORY_RETRY_FACTOR` times the memory. */ moreMemory?: ReadonlySet<string>; commands: readonly CheckCommand[]; exec: Exec; cwd: string; signal?: AbortSignal; env: NodeJS.ProcessEnv; services?: Record<string, ServiceSpec>; repoPath?: string; trust?: Trust; stage: string; timeoutMs: number; /** A check that prints nothing for this long is stopped as hung (an environment stop). */ idleTimeoutMs?: number; onBlocked?: (check: string, rows: BlockedRow[]) => void };

/** Runs the commands in order inside one budget of `timeoutMs`; a command that finds the budget spent is reported as failed and skipped.
 *  The repository's services start once for the whole pass (when the exec can open a session) and are removed when it ends, however it ends. */
export async function runChecks(opts: RunChecksOptions): Promise<CheckRun> {
  const pass = await openChecksSession(opts.exec, { cwd: opts.cwd, ...(opts.trust ? { trust: opts.trust } : {}), ...(opts.repoPath ? { repoPath: opts.repoPath } : {}), ...(opts.services && opts.commands.length > 0 ? { services: opts.services } : {}) });
  try {
    return await runCommands({ ...opts, exec: pass.exec });
  } finally {
    await pass.close();
  }
}

async function runCommands(opts: RunChecksOptions): Promise<CheckRun> {
  const reports: CheckReport[] = [];
  const log: string[] = [];
  const ended: NonNullable<CheckRun["ended"]> = {};
  const deadline = Date.now() + opts.timeoutMs;
  let missingTool: CheckRun["missingTool"];
  for (const { name, cmd, argv, secrets } of opts.commands) {
    const remaining = deadline - Date.now();
    let result: ExecResult & { blocked?: BlockedRow[] };
    let timedOut = false;
    const began = Date.now();
    if (remaining <= 0) {
      result = { code: 1, stdout: "", stderr: "skipped: the checks budget ran out" };
      timedOut = true;
    } else {
      result = await opts.exec(argv[0]!, argv.slice(1), { cwd: opts.cwd, ...(opts.signal ? { signal: opts.signal } : {}), timeoutMs: remaining, ...(opts.idleTimeoutMs ? { idleTimeoutMs: opts.idleTimeoutMs } : {}), ...(opts.moreMemory?.has(name) ? { share: { cpu: 1, memory: MEMORY_RETRY_FACTOR } } : {}), env: { ...opts.env, HARDNESS_STAGE: opts.stage }, ...(opts.services ? { services: opts.services } : {}), ...(opts.repoPath ? { repoPath: opts.repoPath } : {}), ...(opts.trust ? { trust: opts.trust } : {}), ...(secrets && secrets.length > 0 ? { secrets } : {}) });
      timedOut = result.idle === true || (result.code !== 0 && Date.now() >= deadline);
    }
    const ms = Math.max(0, Date.now() - began);
    if (result.blocked?.length) opts.onBlocked?.(name, result.blocked);
    if (opts.signal?.aborted) return { reports, log, aborted: true };
    const text = [result.stdout, result.stderr].filter((part) => part !== "").join("\n");
    ended[name] = { code: result.code, timedOut, text, ms };
    if (result.code === 127) {
      missingTool = { cmd, tail: tailOf(result.stderr || result.stdout).trim() || "command not found" };
      reports.push({ name, cmd, ok: false, tail: tailOf(text), ms });
      log.push(`$ ${cmd}\n(exit ${result.code})\n${text}\n(took ${seconds(ms)})\n`);
      return { reports, log, aborted: false, missingTool, ended };
    }
    log.push(`$ ${cmd}\n(exit ${result.code})\n${text}\n(took ${seconds(ms)})\n`);
    // A check that failed having printed nothing still says how it ended (DISC-53: three unit-test checks failed with empty tails).
    const said = text || (result.code === 0 ? "" : `(the check printed nothing and exited ${result.code}${EXIT_MEANING[result.code] ? `: ${EXIT_MEANING[result.code]}` : ""})`);
    const stopNote = result.idle ? `stopped: no output for ${Math.round((opts.idleTimeoutMs ?? 0) / 60_000)} minutes, taken as hung` : "timed out: the checks budget ran out";
    reports.push({ name, cmd, ok: result.code === 0, tail: tailOf(timedOut ? `${said}\n${stopNote}` : said), ms });
  }
  return { reports, log, aborted: false, ended, ...(missingTool ? { missingTool } : {}) };
}

export interface SweepDeps {
  exec: Exec;
  changedPaths: (worktree: string, repoPath: string) => Promise<string[] | null>;
  /** The files the code graph names for a change to `files`: importers, dependents and tests; empty without a graph. */
  impact: (repoPath: string, files: string[]) => Promise<string[]>;
  policy: (repoPath: string) => Promise<{ checks: CheckSpec[] | null; services: Record<string, ServiceSpec>; wholeSuiteMinutes: number }>;
  /** The identity git resolves for the repository. A suite that commits needs one and the check container has no gitconfig: it gets this one, and with none the sweep escalates (as Verify does) rather than run as nobody. */
  gitIdentity?: (repoPath: string) => Promise<{ name: string; email: string } | null>;
  timeoutMs?: number;
  /** How long a sweep check may print nothing before it is stopped as hung (default 10 minutes). */
  silenceMs?: number;
  /** The commit the card's change starts from; each check gets it as `LUNA_BASE_SHA`, and none gets it when this is absent or answers null. */
  base?: (worktree: string, repoPath: string) => Promise<string | null>;
  /** What the Docker host has; a retry after a memory death gets more memory only when it is known. */
  host?: () => { cpus: number; memoryGb: number } | null;
}

export interface SweepOutcome {
  status: "passed" | "failed" | "skipped";
  ran: string[];
  /** `own` and `base` are set for a check that also fails on the base: the failing lines only the change has, and the base commit (8 characters). */
  failed: Array<{ name: string; tail: string; own?: string[]; base?: string }>;
  /** Each failed check's whole output, for the comparison with the base (`confirmOnBase`), which takes it off: `tail` is shortened. */
  outputs?: Record<string, string>;
  note?: string;
  /** The tests that fail on the base and on the change: set aside for this change, listed once for a person (`confirmOnBase`). */
  quarantined?: Array<{ check: string; tests: string[] }>;
  missingTool?: { cmd: string; tail: string };
  aborted?: boolean;
  /** The environment, not the change, stopped a check (an install that failed, a declared secret that is missing, no isolated network): the stage escalates with this detail. */
  escalated?: Record<string, unknown>;
  /** Every command the sweep ran, with its exit and output, for the stage's record. */
  log?: string[];
  /** Checks that failed the environment's way twice (`environmentalSignature`): never the implementer's findings. `tries` is how often each ran. */
  environmental?: Array<{ name: string; cmd: string; signature: string; tail: string; tries: number }>;
  /** The commit and the checks this sweep was for (`sweepKey`), so the caller can remember its outcome. */
  key?: string;
  /** Each check's wall time in milliseconds, in the order they ran; absent on an outcome from before they were timed. */
  timings?: Array<{ name: string; ms: number }>;
  /** Checks that died of memory and were run again with this many times the memory (held to the host's). */
  memoryRetry?: Array<{ name: string; factor: number }>;
  /** The outcome is the one already found for this commit and these checks: nothing ran. */
  reused?: boolean;
  /** Failing test files that passed when run again alone (`rerunFailingFiles`, the rule Verify follows): a flake, not the change's. */
  flaky?: Array<{ name: string; tests: string[]; reruns: number; outsideChange: boolean }>;
}

const SWEEP_TIMEOUT_MS = 30 * 60_000;
/** How long a sweep check may print nothing before it is stopped as hung (verify.silence_minutes' default). */
const SWEEP_SILENCE_MS = 10 * 60_000;
/** The sweep's checks get at least 30 minutes, and the time the repository declares for them (check-budget.ts), never past the 180-minute ceiling. */
const sweepBudgetMs = (checks: readonly CheckSpec[]): number =>
  checksBudget({ perCheckMs: checks.map((c) => checkBudgetMs({ declaredMinutes: c.minutes ?? null })), sizeFloorMs: SWEEP_TIMEOUT_MS, ceilingMs: 180 * 60_000 }).budgetMs;
/** What an exit code says when a check printed nothing. */
const EXIT_MEANING: Record<number, string> = { 129: "hung up (SIGHUP)", 137: "killed (SIGKILL), most likely out of memory", 143: "terminated (SIGTERM)", 139: "crashed (SIGSEGV)", 134: "aborted (SIGABRT)" };

export async function runSweep(deps: SweepDeps, input: { worktree: string; repoPath: string; trust?: Trust; signal?: AbortSignal; env: NodeJS.ProcessEnv; onBlocked?: (check: string, rows: BlockedRow[]) => void; /** The commit being swept and the card's memory of sweeps: a sweep already done for this commit and these checks is answered from it. */ reuse?: { head: string; memory: SweepMemory; /** The stage run asking: a failed outcome is reused only inside the run that found it. */ run?: string } }): Promise<SweepOutcome> {
  const { checks, services, wholeSuiteMinutes } = await deps.policy(input.repoPath);
  if (!checks || checks.length === 0) return { status: "skipped", ran: [], failed: [], note: "the repository declares no checks, so there was no regression sweep" };
  const changed = await deps.changedPaths(input.worktree, input.repoPath).catch(() => null);
  const impact = changed && changed.length > 0 ? await deps.impact(input.repoPath, changed).catch(() => []) : [];
  const selected = selectSweep(checks, changed, impact, wholeSuiteMinutes);
  if (selected.length === 0) return { status: "skipped", ran: [], failed: [], note: "no check covers the change, so the regression sweep had nothing to run" };
  // The same commit swept with the same checks has the same answer: it is not run again (a round that changed nothing swept three times).
  const key = input.reuse ? sweepKey(input.reuse.head, selected.map((c) => c.name)) : undefined;
  const remembered = key ? input.reuse!.memory.recall(key, input.reuse!.run) : undefined;
  if (remembered) return { ...remembered, reused: true, ...(key ? { key } : {}) };
  const identity = deps.gitIdentity ? await deps.gitIdentity(input.repoPath) : undefined;
  if (identity === null) return { status: "failed", ran: [], failed: [], escalated: noIdentityDetail(input.repoPath) };
  const withBase = { ...input.env, ...baseShaEnv(deps.base ? await deps.base(input.worktree, input.repoPath).catch(() => null) : null) };
  const env = identity ? { ...withBase, GIT_AUTHOR_NAME: identity.name, GIT_AUTHOR_EMAIL: identity.email, GIT_COMMITTER_NAME: identity.name, GIT_COMMITTER_EMAIL: identity.email } : withBase;
  const commands = selected.map(checkCommand);
  const pass = (list: typeof commands, moreMemory?: ReadonlySet<string>) => runChecks({ ...(moreMemory?.size ? { moreMemory } : {}), commands: list, exec: deps.exec, cwd: input.worktree, ...(input.signal ? { signal: input.signal } : {}), env, services, repoPath: input.repoPath, ...(input.trust ? { trust: input.trust } : {}), stage: "implementing", timeoutMs: deps.timeoutMs ?? sweepBudgetMs(selected), idleTimeoutMs: deps.silenceMs ?? SWEEP_SILENCE_MS, ...(input.onBlocked ? { onBlocked: input.onBlocked } : {}) });
  const signatureOf = (run: CheckRun, name: string): string | null => {
    const end = run.ended?.[name];
    return end ? environmentalSignature(end.code, end.text, end.timedOut) : null;
  };
  let run: CheckRun;
  let again: CheckRun | null = null;
  let memoryRetry: NonNullable<SweepOutcome["memoryRetry"]> = [];
  try {
    run = await pass(commands);
    // A check the environment ended is run once more: a signal, a full disk or a busy daemon is often gone by then. Whatever it says the second time stands.
    const envNames = run.aborted ? [] : run.reports.filter((r) => !r.ok && signatureOf(run, r.name) !== null).map((r) => r.name);
    if (envNames.length > 0) {
      // A check that died of memory gets more of it on this one retry, when the host is known; the docker adapter holds it to what the host has.
      const oom = deps.host?.() ? new Set(envNames.filter((name) => diedOfMemory(run.ended?.[name]?.code ?? 0, run.ended?.[name]?.text ?? ""))) : new Set<string>();
      memoryRetry = [...oom].map((name) => ({ name, factor: MEMORY_RETRY_FACTOR }));
      again = await pass(commands.filter((c) => envNames.includes(c.name)), oom);
      // A missing tool stops a pass where it is: the checks after it never ran. When it is found the second time, the whole sweep runs once more.
      if (run.missingTool && !again.missingTool && !again.aborted) {
        run = await pass(commands);
        again = null;
      }
    }
  } catch (error) {
    const escalated = envBrokenDetail(error);
    if (!escalated) throw error;
    return { status: "failed", ran: [], failed: [], escalated };
  }
  if (again?.aborted) return { status: "failed", ran: [], failed: [], aborted: true, log: [...run.log, ...again.log] };
  const retried = new Map((again?.reports ?? []).map((r) => [r.name, r]));
  const reports = run.reports.map((r) => retried.get(r.name) ?? r);
  const final = again ?? run;
  const environmental: NonNullable<SweepOutcome["environmental"]> = [];
  const failed: SweepOutcome["failed"] = [];
  const outputs: Record<string, string> = {};
  for (const r of reports) {
    if (r.ok) continue;
    const signature = signatureOf(retried.has(r.name) ? final : run, r.name);
    if (signature !== null) environmental.push({ name: r.name, cmd: r.cmd, signature, tail: r.tail, tries: retried.has(r.name) ? 2 : 1 });
    else {
      failed.push({ name: r.name, tail: r.tail });
      const whole = (retried.has(r.name) ? final : run).ended?.[r.name]?.text;
      if (whole) outputs[r.name] = whole;
    }
  }
  // A red test check's failing files run again on their own before the change is blamed, as Verify does (`flaky-rerun.ts`).
  const flaky: NonNullable<SweepOutcome["flaky"]> = [];
  const rerunLog: string[] = [];
  const reach = changed ? [...changed, ...impact] : null;
  for (const f of [...failed]) {
    const command = commands.find((c) => c.name === f.name);
    const end = (retried.has(f.name) ? final : run).ended?.[f.name];
    if (!command || !end || end.timedOut) continue;
    const rerun = await rerunFailingFiles({
      text: end.text,
      argv: command.argv,
      reach,
      folder: selected.find((c) => c.name === f.name)?.cwd,
      run: async (argv) => {
        const alone = await pass([{ ...command, argv, cmd: argv[argv.length - 1]! }]).catch(() => null);
        if (!alone || alone.aborted) return null;
        rerunLog.push(...alone.log);
        return alone.ended?.[command.name]?.code ?? null;
      },
    });
    if (!rerun || rerun.passedOn === 0) continue;
    flaky.push({ name: f.name, tests: rerun.files, reruns: rerun.passedOn, outsideChange: rerun.outsideChange });
    failed.splice(failed.indexOf(f), 1);
    delete outputs[f.name];
  }
  const missingTool = again ? again.missingTool : run.missingTool;
  const log = [...run.log, ...(again?.log ?? []), ...rerunLog];
  const flakyNote = flaky.length > 0 ? `${flaky.map((f) => `${f.name}: ${f.tests.join(", ")}`).join("; ")} passed when run again alone, so not the change's` : undefined;
  return { status: failed.length > 0 || environmental.length > 0 ? "failed" : "passed", ran: reports.map((r) => r.name), failed, ...(Object.keys(outputs).length > 0 ? { outputs } : {}), log, ...(flaky.length > 0 ? { flaky, note: flakyNote } : {}), timings: reports.flatMap((r) => (r.ms === undefined ? [] : [{ name: r.name, ms: r.ms }])), ...(memoryRetry.length ? { memoryRetry } : {}), ...(environmental.length ? { environmental } : {}), ...(missingTool ? { missingTool } : {}), ...(run.aborted ? { aborted: true } : {}), ...(key ? { key } : {}) };
}
