// The verifying stage, in the diagram's order: the review pack reads the change first, and only when no
// blocker stands do the project's own checks run in the task worktree. A blocker fails the stage with the
// findings and no suite run; a red check fails it with its output as a finding of category `tests`.
import { FACTORY_DEFAULTS, type CheckSpec, type FactoryConfig, type CoverageSummary, type DecisionOverrides, type Finding, type ServiceSpec, mergeDuplicateFindings, normaliseFinding, severityOf, sizeScale } from "@hardness/contracts";
import { approvedPlan, approvedScenarios, sizeLinesOf } from "@hardness/domain/pipeline";
import { appendFile, mkdir, readFile, realpath, stat, writeFile } from "node:fs/promises";
import { basename, join, resolve, sep } from "node:path";
import { caseTitleOf, secondOpinionNote, secondOpinionOf } from "@hardness/domain/verify";
import { alsoOnBase, failingLinesOnlyIn } from "./sweep-baseline.ts";
import { rerunFailingFiles } from "./flaky-rerun.ts";
import { MEMORY_RETRY_FACTOR, diedOfMemory, seconds } from "./sweep.ts";
import type { FsPort } from "@application/shared/ports/fs.ts";
import { cardBaseOf } from "@application/shared/card-base.ts";
import type { GitPort } from "@application/shared/ports/git.ts";
import { BASE_OUTPUT_CAP, type BaseAnswer, type BaseAnswerCache, FINDING_CONFIDENCE_BAR, baseAnswerKey, holdBackUnsure, isSteadyCheck, sourceFilesChanged, stillFresh } from "@hardness/domain/verify";

import { BESIDE_TEST_SHARE, type Early, STEADY_GRACE_MS, type SteadyRun, startSteady } from "./verify-steady.ts";
import { RepoImageError } from "@application/sandbox/repo-images.ts";
import { EgressUnsupportedError } from "@application/shared/ports/sandbox.ts";
import { SeccompUnavailableError } from "@application/shared/ports/sandbox.ts";
import { envBrokenDetail, seccompDetail } from "../env-broken.ts";
import { RuntimeUnavailableError } from "@application/shared/ports/sandbox.ts";
import { blockedPayloads } from "@application/sandbox/egress-policy.ts";
import { InstallFailedError } from "@application/sandbox/install.ts";
import { SecretsMissingError } from "@application/shared/ports/sandbox.ts";
import type { ExecResult } from "@application/shared/ports/process.ts";
import { type GraphJson, blastRadius } from "@hardness/domain/graph";
import { failingTestFiles, narrowedArgv, reusedCheck, reviewerTestFiles, touchesChange } from "@hardness/domain/verify";
import { type CheckResults, fileCheckResults } from "./check-results.ts";
import { checkCommand, reachOf, selectChecks, skippedReason } from "@hardness/domain/verify";
import { type Trust, trustOf } from "@hardness/domain/shared";
import { addedLineNumbers, coverageFinding, mutationFinding, parseLcov, parseMutationScore, patchCoverage } from "@hardness/domain/verify";
import { baseShaEnv, checkEnv } from "@hardness/domain/verify";
import { type EnvRecord, compareEnv } from "@hardness/domain/shared";
import { type ComplianceDeps, runCompliance } from "@application/review/stages/compliance-review.ts";
import { type DocsDriftDeps, runDocsDrift } from "./docs-drift.ts";
import { verifySteps } from "@hardness/domain/verify";
import { type CheckStatus, tieToChecks } from "@hardness/domain/verify";
import { checkBudgetMs, checksBudget } from "@hardness/domain/verify";
import { type CheckDurations, fileCheckDurations } from "./check-durations.ts";
import { type DetectedChecks } from "@hardness/domain/build";
import { detectChecksOnDisk } from "@application/shared/detect-disk.ts";
import { noIdentityDetail } from "../env-broken.ts";
import type { StageContext, StageResult, StageRunner } from "@application/shared/ports.ts";
import type { Decide } from "./check-decide.ts";
import { classifyFindings } from "./classify-findings.ts";
import { type SessionExec, openChecksSession } from "./checks-session.ts";
import { addUsage } from "@application/build/stages/usage.ts";

const MINUTE = 60_000;
export const CHECKS_TIMEOUT_MS = 30 * MINUTE;
const TAIL_LINES = 60;
const CHECK_NAMES = ["test", "lint", "typecheck"] as const;

export interface VerifyDeps {
  /** Host git: the branch's base, diff and changed files, the repo's identity, the head. */
  git: Pick<GitPort, "branchBase" | "branchDiffStat" | "changedPaths" | "diffNameStatus" | "diffText" | "gitIdentity" | "headCommit" | "scopeStartOf">;
  /** The machine's disk: where the base answers are kept. */
  fs: Pick<FsPort, "baseAnswerStore">;
  /** Runs a check command in the runner image; null when there is no sandbox, and then no check runs: the repository's commands never run on the host. */
  exec: SessionExec<(
    command: string,
    args: string[],
    options: { verifyCache?: { names: readonly string[]; card: string; role: "change" | "base" }; env?: NodeJS.ProcessEnv; cwd?: string; signal?: AbortSignal; timeoutMs?: number; idleTimeoutMs?: number; services?: Record<string, ServiceSpec>; repoPath?: string; image?: string; trust?: Trust; share?: { cpu: number; memory: number } },
  ) => Promise<ExecResult>> | null;
  /** The commit a clone is at now; default: git's. Read after the review, to tell whether the reviewer committed. */
  headOf?: (path: string) => Promise<string>;
  /** Runs the verifying review pack; null when agents are off, which skips the review. */
  runPack: ((context: StageContext, extra?: { blastRadius?: string[]; coverage?: CoverageSummary; image?: string; detectedChecks?: CheckSpec[] }) => Promise<StageResult>) | null;
  /** The compliance review beside the review pack, when the repo declares regimes (`slugOf` names the repo's GitHub slug for its wiki); its findings join the review's. */
  compliance?: ComplianceDeps & { slugOf: (repoPath: string) => Promise<string | null> };
  /** The docs-drift note beside the review pack, when the repo has docs (`slugOf` names the repo for the pack); its sections join the report as nits and never change the verdict. */
  docsDrift?: DocsDriftDeps & { slugOf: (repoPath: string) => Promise<string | null> };
  stateDir: string;
  /** Each check's last successful run times (default: a file per repository under stateDir). */
  durations?: CheckDurations;
  /** What each of a card's checks last answered (default: a file per card under stateDir), so a later Verify keeps a pass the fix could not change. */
  checkResults?: CheckResults;
  /** The files changed between two commits of the card, repository-relative; null when unknown. Default: git's name-status. */
  changedBetween?: (path: string, from: string, to: string) => Promise<string[] | null>;
  detect?: (worktreePath: string) => Promise<DetectedChecks>;
  /** A fresh clone of the card's clone at its head commit, where the checks and the review run; absent, they run in the card's own folder. */
  fresh?: {
    make: (cardPath: string, branch: string, runId: string, options?: { reuse?: boolean }) => Promise<{ path: string; commit: string }>;
    bringBack: (cardPath: string, freshPath: string, branch: string, from: string) => Promise<{ ok: boolean; reason?: string }>;
    remove: (path: string) => Promise<void>;
    /** Registers a folder kept after an escalation, to be removed when the keep ends. */
    keep?: (path: string, taskId: string, runId: string) => Promise<void>;
  };
  /** The environment Build recorded for the task (its passing run's `env`); null when none. */
  buildEnv?: (taskId: string) => Promise<EnvRecord | null>;
  /** The environment as it is in `path` at `commit`: the image id and the lockfiles. */
  envOf?: (path: string, commit: string, repoPath?: string, image?: string) => Promise<EnvRecord>;
  /** The repository's image as the stages run in it now. Read once per run: the comparison, the checks and the review all use that one answer, never a second resolution. */
  imageOf?: (repoPath: string, signal?: AbortSignal) => Promise<string>;
  /** Who a check commits as: the identity git resolves for the repo. Null escalates. */
  gitIdentity?: (repoPath: string) => Promise<{ name: string; email: string } | null>;
  /** The repo's luna.yaml: its own checks (null means detect them from the tree) and the
   *  services to run beside each one. */
  policy?: (repoPath: string | null) => Promise<{ checks: CheckSpec[] | null; services: Record<string, ServiceSpec>; decisions?: Record<string, DecisionOverrides>; /** The repository's `size` section (the hard limit). */ size?: FactoryConfig["size"]; /** The repository's `verify` section: the coverage bar and the mutation hook; the defaults of `FACTORY_DEFAULTS.verify` when absent. */ verify?: { coverage_drop_max?: number; cache_env?: string[]; mutation?: { command: string | null; min_score: number }; silence_minutes?: number; checks_ceiling_minutes?: number; /** The test checks' share beside the review, or `off`; `BESIDE_TEST_SHARE` when absent. */ beside_tests?: "off" | { cpu?: number; memory?: number } } }>;
  /** The files the branch changed, worktree-relative; null when unknown (then every check runs). */
  changedPaths?: (worktreePath: string, repoPath: string) => Promise<string[] | null>;
  /** The machine's code graphs: when the repo has one, the files that depend on the change widen the checks and steer the review. */
  graph?: { currentDir(repoPath: string): string | null };
  /** The card's diff since `start` (its first run's input commit), else since where its branch forked, for the coverage of its added lines; null when unknown. */
  diffSince?: (worktreePath: string, repoPath: string, start?: string | null) => Promise<string | null>;
  /** The counted diff of the card's own change (lines added and removed since `start`, else since where its branch forked); null when unknown. Absent, the size is not counted. */
  diffStat?: (worktreePath: string, repoPath: string | null, start?: string | null) => Promise<{ added: number; removed: number } | null>;
  /** Where a failing check is asked again, on the commit the card's change is measured from, so that a failure the environment causes is not blamed on the change.
   *  Absent, a red check is the card's. */
  baseline?: {
    /** The commit the change is measured from; null when unknown. Default: where the branch left the repository's HEAD (or its parent's branch, for a stacked card). */
    base?: (worktreePath: string, repoPath: string) => Promise<string | null>;
    /** A second commit a failing check is asked on when the base alone does not account for it: a failing line or test file found on either is
     *  not the change's. A merge round names the card's head from before the merge, so what the branch already failed on is not the merge's. */
    also?: () => Promise<string | null>;
    /** A throwaway clone of the card's repository at `sha`, on `branch`: made like the fresh clone Verify runs in, never the card's own folder. */
    clone: (cardPath: string, branch: string, runId: string, sha: string) => Promise<{ path: string }>;
    remove: (path: string) => Promise<void>;
    /** What was asked, by (base, image, check, command, files). Default: the machine's own store on disk (`<state>/base-answers`), shared with Build's
     *  comparison and kept across restarts, so a second round or a second card on the same base asks nothing. */
    cache?: BaseAnswerCache;
  };
  /** Runs finding_classify on a check context; null (or absent) leaves the review's severities unclassified. Read at call time. */
  decide?: Decide | null;
  /** The tests commit's files whose change since is formatting alone (the repo's formatter reflowed them): the review's findings on them are dropped. */
  reformattedTests?: (worktreePath: string, testsCommit: string) => Promise<string[]>;
  /** Hears of each check as it starts: on the change, or a failing one asked again on the base or on `baseline.also`, the i-th of n (a merge round's card line). */
  progress?: (step: { check: string; on: "change" | "base" | "also"; i: number; n: number }) => Promise<void>;
  /** How long the repository's checks may run in all, from the card's approvals; default: CHECKS_TIMEOUT_MS times the card's size factor. */
  checksBudgetMs?: (approvals: StageContext["approvals"]) => number;
}

/** The checks' budget grows with the card, as Build's limits do: a big plan's checks are a big repository's whole suite (DISC-53's client and
 *  admin checks were skipped when the backend's used the 30 minutes). */
export function checksBudgetOf(approvals: StageContext["approvals"], checks?: ReadonlyArray<Partial<CheckSpec>> | null): number {
  const plan = approvedPlan(approvals as never);
  const bySize = CHECKS_TIMEOUT_MS * sizeScale(sizeLinesOf(plan?.slices, approvals as never));
  // A repository says how long its own checks take (`minutes`): the budget never cuts a suite that is longer than the size rule allows
  // (gatherapi's pytest takes 31 minutes in CI), with half again as headroom for a slower sandbox.
  const declared = (checks ?? []).reduce((sum, c) => sum + (typeof c.minutes === "number" && c.minutes > 0 ? c.minutes : 0), 0);
  return Math.max(bySize, Math.round(declared * 1.5) * MINUTE);
}

interface CheckReport {
  check?: "none";
  name?: string;
  cmd?: string;
  ok?: boolean;
  tail?: string;
  /** Wall time of the check's command, in milliseconds. */
  ms?: number;
  note?: string;
  /** A luna.yaml check the change did not call for. */
  skipped?: string;
  /** A check kept from an earlier Verify of the card: why it did not run again. */
  reused?: string;
  /** How a check that ran was answered: beside the review, beside it and then for the reviewer's test files alone, or whole after the review. */
  answered?: "beside" | "narrowed" | "whole";
}

export type { BaseAnswer };
const SHA = /^[0-9a-f]{40,64}$/;
const BASE_CHECK_TIMEOUT_MS = 15 * MINUTE;
/** A test file without the turbo package `failingTestFiles` put before it. */
const unqualified = (file: string): string => file.replace(/^@?[\w.-]+(?:\/[\w.-]+)?:/, "");
/** How much code finding_classify gets around each finding. */
const EXCERPT_RADIUS = 8;
const EXCERPT_CAP = 2000;
/** The host reads nothing but a regular file of a sane size from the worktree: a FIFO or a huge file a stage left would stall the machine. */
const EXCERPT_FILE_CAP = 1_000_000;
const REPORT_FILE_CAP = 50_000_000;

/** The text of a regular file under the cap; null for anything else (missing, a directory, a FIFO, too big). */
async function readBounded(path: string, maxBytes: number): Promise<string | null> {
  const info = await stat(path).catch(() => null);
  if (!info?.isFile() || info.size > maxBytes) return null;
  return readFile(path, "utf8").catch(() => null);
}

/** The default diff: the card's changes since its start, else since its branch forked from the repo's HEAD. */
const branchDiff = (host: Pick<GitPort, "branchBase" | "diffText" | "scopeStartOf">) => async (worktreePath: string, repoPath: string, start?: string | null): Promise<string | null> => {
  const base = await cardBaseOf(host, worktreePath, repoPath, start);
  return base ? host.diffText(worktreePath, base, "HEAD") : null;
};

/** The default size count: the card's lines since its start, else since its branch forked. */
const cardDiffStat = (host: Pick<GitPort, "branchBase" | "branchDiffStat" | "scopeStartOf">) => async (worktreePath: string, repoPath: string | null, start?: string | null) => {
  if (!repoPath) return null;
  const base = await cardBaseOf(host, worktreePath, repoPath, start);
  return base ? host.branchDiffStat(worktreePath, repoPath, base) : null;
};

/** A path under the worktree, or null when it climbs out of it (by `..` or by a symlink), or cannot be resolved: closed, never lexical. */
async function pathUnder(worktree: string, relative: string): Promise<string | null> {
  const path = resolve(worktree, relative);
  if (path !== worktree && !path.startsWith(worktree + sep)) return null;
  try {
    const [real, root] = await Promise.all([realpath(path), realpath(worktree)]);
    return real.startsWith(root + sep) ? real : null;
  } catch {
    return null;
  }
}

const tailOf = (text: string): string => text.trimEnd().split("\n").slice(-TAIL_LINES).join("\n");

/** The mechanical fail rule: a confident finding at the blocker level (`blocker`, or the older `bug` and `security`). Only a blocker fails the stage. */
export const verdictOf = (findings: Finding[]): "pass" | "fail" =>
  findings.some((f) => f.confidence >= FINDING_CONFIDENCE_BAR && severityOf(f.severity) === "blocker") ? "fail" : "pass";

/** The review's findings under the confidence bar become notes (`holdBackUnsure`), in the result's list and in the answer's. */
const heldAtBar = (pack: StageResult): StageResult => {
  const answer = answerOf(pack.detail);
  return {
    ...pack,
    ...(Array.isArray(pack.findings) ? { findings: holdBackUnsure(pack.findings as Finding[]) } : {}),
    ...(answer && Array.isArray(answer.findings) ? { detail: { ...pack.detail, answer: { ...answer, findings: holdBackUnsure(answer.findings as Finding[]) } } } : {}),
  };
};

const answerOf = (detail: Record<string, unknown> | undefined): Record<string, unknown> | undefined => {
  const answer = detail?.answer;
  return answer && typeof answer === "object" ? (answer as Record<string, unknown>) : undefined;
};

/** The file around a finding's line, as it is in the worktree; empty when the path is not under it or has no line. */
export async function excerptOf(worktree: string, finding: Finding): Promise<string> {
  if (!finding.path || finding.line < 1) return "";
  const path = await pathUnder(worktree, finding.path);
  const text = path ? await readBounded(path, EXCERPT_FILE_CAP) : null;
  if (text === null) return "";
  return text
    .split("\n")
    .slice(Math.max(0, finding.line - 1 - EXCERPT_RADIUS), finding.line + EXCERPT_RADIUS)
    .join("\n")
    .slice(0, EXCERPT_CAP);
}

/** A check that could not start because of the environment is an escalation with the step named, not a crashed stage; null for any other error. */
function escalationOf(error: unknown): StageResult | null {
  // The install failed, or a declared secret is missing: the step's own detail.
  if (error instanceof InstallFailedError || error instanceof SecretsMissingError) return { outcome: "escalated", detail: error.detail };
  if (error instanceof SeccompUnavailableError) return { outcome: "escalated", detail: seccompDetail(error) };
  if (error instanceof RuntimeUnavailableError) return { outcome: "escalated", detail: envBrokenDetail(error)! };
  if (error instanceof EgressUnsupportedError) return { outcome: "escalated", detail: { escalation: "env_broken", envBroken: true, step: "network", reason: error.message, options: ["install Docker Engine 28.0 or newer, or set MACHINE_EGRESS=off on the machine to run without the allow-list, then resume"] } };
  // The repository's image could not be built: an environment problem with the reason.
  if (error instanceof RepoImageError) return { outcome: "escalated", detail: { escalation: "env_broken", envBroken: true, step: "checks", reason: `the repository's image could not be built: ${error.reason}`, options: ["fix sandbox.image.base in luna.yaml, or remove it to use the machine's image, then resume"] } };
  return null;
}

/** What the reviewer committed in its clone beyond test files since `from`; null when it committed nothing or only tests, `files: []` when the change cannot be read. */
const sourceEditsOf = (deps: Pick<VerifyDeps, "git" | "headOf">) => async (path: string, from: string): Promise<{ files: string[] } | null> => {
  try {
    const tip = await (deps.headOf ?? deps.git.headCommit)(path);
    if (!tip || tip === from) return null;
    const files = sourceFilesChanged(await deps.git.diffNameStatus(path, from, tip));
    return files.length > 0 ? { files } : null;
  } catch {
    return { files: [] };
  }
};
const editNote = (files: string[]): string => `The reviewer changed ${files.length > 0 ? `files that are not tests (${files.slice(0, 10).join(", ")})` : "files, and the change could not be read"}. Its commits were not brought back to the branch.`;

export function verifyRunner(deps: VerifyDeps): StageRunner {
  const detect = deps.detect ?? detectChecksOnDisk;
  const resolveIdentity = deps.gitIdentity ?? deps.git.gitIdentity;
  const repoPolicy: NonNullable<VerifyDeps["policy"]> = deps.policy ?? (async () => ({ checks: null, services: {} }));
  const changed = deps.changedPaths ?? deps.git.changedPaths;
  const reviewerSourceEdits = sourceEditsOf(deps);
  const diffSince = deps.diffSince ?? branchDiff(deps.git);
  const diffStat = deps.diffStat ?? cardDiffStat(deps.git);
  /** The files the graph says depend on the change; empty without a graph or a readable one. */
  const radiusOf = async (repoPath: string, changedFiles: string[] | null): Promise<string[]> => {
    const dir = changedFiles && deps.graph?.currentDir(repoPath);
    if (!dir || !changedFiles) return [];
    try {
      return blastRadius(JSON.parse(await readFile(join(dir, "graphify-out", "graph.json"), "utf8")) as GraphJson, changedFiles);
    } catch {
      return [];
    }
  };
  const verify = async (context: StageContext, state: { radius: string[]; image?: string; /** The commit the review's clone was made at. */ freshCommit?: string; /** The card's own folder, when the stage runs in a clone of it. */ card?: string; /** Set when steady checks run beside the review: removes their clone and stops them, whatever way the stage ends. */ cleanup?: () => Promise<void> }): Promise<StageResult> => {
    const { task, signal } = context;
    // No worktree means implementing was stubbed (agents off): behave like the stub, not an escalation.
    if (!task.worktreePath) return { outcome: "pass", detail: { note: "no worktree; implementer was stubbed" } };
    const cwd = task.worktreePath;
    const aborted = (): StageResult => ({ outcome: "fail", detail: { error: "aborted" } });
    if (signal.aborted) return aborted();

    // A suite that commits in a scratch repo (this repo's worktree tests do) needs an author,
    // and the check container has no gitconfig: it gets yours, the one git resolves for the repo.
    const identity = await resolveIdentity(task.repoPath ?? cwd);
    if (!identity) {
      return { outcome: "escalated", detail: noIdentityDetail(task.repoPath ?? cwd) };
    }
    const checkExec = deps.exec;
    if (!checkExec) {
      return { outcome: "escalated", detail: { escalation: "env_broken", step: "checks", reason: "no sandbox is available to run the repository's checks; they never run on the host", options: ["start Docker and the runner image (pnpm images), then resume"] } };
    }
    const identityEnv = {
      GIT_AUTHOR_NAME: identity.name,
      GIT_AUTHOR_EMAIL: identity.email,
      GIT_COMMITTER_NAME: identity.name,
      GIT_COMMITTER_EMAIL: identity.email,
    };
    // The commit the card's change starts from, for every check that runs on the card's code (not the base's clone, where the answer must be the whole one):
    // a repository scopes its own command by it. Unknown, and the variable is not set.
    const startSha = task.repoPath ? await (deps.baseline?.base ?? deps.git.branchBase)(cwd, task.repoPath).catch(() => null) : null;
    const changeEnv = checkEnv(process.env, { ...identityEnv, ...baseShaEnv(startSha), HARDNESS_STAGE: "verifying" });
    // Step A: the project's own checks: the luna.yaml list when the repo has one (those the
    // change calls for), else what the tree says.
    const { checks: declared, services, decisions = {}, verify: verifyConfig } = await repoPolicy(task.repoPath ?? null);
    const coverageDropMax = verifyConfig?.coverage_drop_max ?? FACTORY_DEFAULTS.verify.coverage_drop_max;
    const mutationConfig = verifyConfig?.mutation ?? FACTORY_DEFAULTS.verify.mutation;
    const reports: CheckReport[] = [];
    let commands: Array<{ name: string; cmd: string; argv: string[]; secrets?: string[] }>;
    let selectedChecks: CheckSpec[] = [];
    let noTests: boolean;
    const skipped: CheckReport[] = [];
    /** The files the change touched, repository-relative; null when unknown. */
    let changedFiles: string[] | null = null;
    if (declared) {
      changedFiles = task.repoPath ? await changed(cwd, task.repoPath) : null;
      state.radius = task.repoPath ? await radiusOf(task.repoPath, changedFiles) : [];
      const selected = selectChecks(declared, reachOf(changedFiles, state.radius));
      selectedChecks = selected;
      commands = selected.map(checkCommand);
      for (const check of declared) if (!selected.includes(check)) skipped.push({ name: check.name, skipped: skippedReason(check) });
      noTests = declared.length === 0;
    } else {
      if (task.repoPath) {
        changedFiles = await changed(cwd, task.repoPath);
        state.radius = await radiusOf(task.repoPath, changedFiles);
      }
      const found = await detect(cwd);
      commands = CHECK_NAMES.flatMap((name) => (found[name] ? [{ name, cmd: found[name]!.join(" "), argv: found[name]! }] : []));
      noTests = !found.test;
    }
    // Each check gets the time the repository declares for it, or twice its slowest recent run (check-budget.ts); a check that prints nothing for
    // silence_minutes is stopped as hung, and one ceiling holds the whole run. A fixed budget cut healthy suites (gatherapi's pytest: 31 minutes in CI).
    const durations = deps.durations ?? fileCheckDurations(deps.stateDir);
    const silenceMinutes = verifyConfig?.silence_minutes ?? FACTORY_DEFAULTS.verify.silence_minutes;
    const ceilingMinutes = verifyConfig?.checks_ceiling_minutes ?? FACTORY_DEFAULTS.verify.checks_ceiling_minutes;
    const book = task.repoPath ? await durations.read(task.repoPath).catch(() => ({}) as Record<string, readonly number[]>) : {};
    const declaredMinutes = new Map((declared ?? []).map((c) => [c.name, c.minutes ?? null] as const));
    const planned = deps.checksBudgetMs
      ? { budgetMs: deps.checksBudgetMs(context.approvals), capped: false }
      : checksBudget({ perCheckMs: commands.map((c) => checkBudgetMs({ declaredMinutes: declaredMinutes.get(c.name) ?? null, recentMs: book[c.name] ?? [] })), sizeFloorMs: checksBudgetOf(context.approvals), ceilingMs: ceilingMinutes * MINUTE });
    // The review's result as the stage returns it: its verdict, results and cases, with whatever else the stage found.
    const assemble = (pack: StageResult, findings: Finding[], extra: Record<string, unknown>): StageResult => {
      const answer = answerOf(pack.detail);
      const results = Array.isArray(answer?.results) ? answer.results : [];
      // One verdict per case, by the title the pack copied from the approved case. A title that opens with the case's id (`S3 <title>`,
      // as the prompt prints the case) is that case's; a reworded title is an unproven case, as the prompt says, and the project's own
      // test names are not mapped to cases at all.
      const scenarios = approvedScenarios(context.approvals as never);
      const cases = results.flatMap((r) => {
        const row = r as { title?: unknown; outcome?: unknown };
        return typeof row.title === "string" ? [{ title: caseTitleOf(row.title, scenarios), ok: row.outcome === "pass" }] : [];
      });
      const asked = pack.outcome === "needs_input";
      const resultsFailed = results.some((r) => (r as { outcome?: string }).outcome === "fail");
      // The verifier's own verdict can only tighten what the findings say: a confident blocker fails the stage whatever it answers, and a question is not a pass.
      const verdict = verdictOf(findings) === "fail" || (!asked && answer?.verdict === "fail") ? "fail" : "pass";
      const summary = typeof answer?.summary === "string" ? answer.summary : String(pack.detail?.summary ?? "");
      return {
        ...pack,
        outcome: verdict === "pass" && !resultsFailed ? "pass" : "fail",
        detail: {
          step: "review",
          verdict: resultsFailed ? "fail" : verdict,
          summary,
          findings,
          results,
          ...(cases.length > 0 ? { cases } : {}),
          ...extra,
          ...(asked ? { note: "the reviewer asked a question; a reviewer should not, so the review counts as a pass" } : {}),
        },
        findings,
      };
    };

    /** finding_classify over the review's most confident findings: recorded beside the verifier's severities, never a verdict. */
    const classify = async (reviewed: Finding[]): Promise<Record<string, unknown>> => {
      if (!deps.decide || reviewed.length === 0) return {};
      return classifyFindings({ decide: deps.decide, repoPath: task.repoPath ?? null, decisions, excerpt: (finding) => excerptOf(cwd, finding) }, reviewed);
    };

    // Step A: the review, before anything of the suite runs (when agents are on).
    let pack: StageResult | null = null;
    let reviewed: Finding[] = [];
    let opinionFinding: Finding[] = [];
    let classification: Record<string, unknown> = {};
    // The checks start in a clean clone and a container of their own once the reviewer's container runs: the ones that read only the code (lint, types,
    // format), then the test checks (verify-steady.ts). Their answers are used when the review ends with the clone's head where it was; after a review that
    // committed (test files only), the test checks run again for the reviewer's files alone. A check that writes a coverage report runs after the review,
    // where the report is read.
    // Verify's own cache for its checks: the variable names luna.yaml lists, a volume of this card and this role. Only the checks below carry it; the review pack never does.
    const cacheNames = state.card && task.repoPath ? ((await repoPolicy(task.repoPath).catch(() => null))?.verify?.cache_env ?? []) : [];
    const cacheFor = (role: "change" | "base"): { verifyCache?: { names: readonly string[]; card: string; role: "change" | "base" } } => (state.card && cacheNames.length > 0 ? { verifyCache: { names: cacheNames, card: state.card, role } } : {});
    const steadyCommands = commands.filter((c) => isSteadyCheck(c.name, c.argv));
    // `verify.beside_tests: off` keeps the test checks for after the review; the others still run beside it.
    const besideConfig = verifyConfig?.beside_tests ?? FACTORY_DEFAULTS.verify.beside_tests;
    const testShare = besideConfig === "off" ? null : { cpu: besideConfig.cpu ?? BESIDE_TEST_SHARE.cpu, memory: besideConfig.memory ?? BESIDE_TEST_SHARE.memory };
    const besideCommands = [...steadyCommands, ...(testShare ? commands : []).filter((c) => !isSteadyCheck(c.name, c.argv) && !selectedChecks.find((k) => k.name === c.name)?.coverage).map((c) => ({ ...c, tests: true }))];
    let steady: SteadyRun | null = null;
    let reviewContext = context;
    if (deps.runPack && deps.fresh && state.card && task.branch && besideCommands.length > 0) {
      const { fresh } = deps;
      const [card, branch] = [state.card, task.branch];
      const run = startSteady({
        commands: besideCommands,
        ...(testShare ? { testShare } : {}),
        services,
        idleTimeoutMs: silenceMinutes * MINUTE,
        exec: checkExec,
        make: () => fresh.make(card, branch, `${context.runId}-steady`),
        remove: fresh.remove,
        signal,
        budgetMs: planned.budgetMs,
        env: changeEnv,
        trust: trustOf(task),
        ...(cacheFor("change").verifyCache ? { verifyCache: cacheFor("change").verifyCache! } : {}),
        ...(task.repoPath ? { repoPath: task.repoPath } : {}),
        ...(state.image ? { image: state.image } : {}),
        blocked: async (rows) => {
          for (const payload of blockedPayloads(rows as Parameters<typeof blockedPayloads>[0], "check")) await Promise.resolve(context.emit?.("sandbox.egress_blocked", payload)).catch(() => {});
        },
      });
      steady = run;
      state.cleanup = () => run.dispose();
      reviewContext = { ...context, started: async (facts) => { run.go(); await context.started?.(facts); } };
    }
    /** What the checks beside the review had answered when it found a blocker, so the report still carries them; they get a short grace to finish. */
    const steadyReport = async (): Promise<Record<string, unknown>> => {
      if (!steady?.began) return {};
      const done = await steady.result(STEADY_GRACE_MS);
      const rows = besideCommands.flatMap((c) => {
        const e = done?.early.get(c.name);
        if (!e) return [];
        const text = `${e.result.stdout}${e.result.stderr ? `\n${e.result.stderr}` : ""}`;
        return [{ name: c.name, cmd: c.cmd, ok: e.result.code === 0, tail: tailOf(text), answered: "beside" }];
      });
      return { checks: rows, ...(rows.length === besideCommands.length ? {} : { note: "the checks beside the review had not all finished when it found a blocker" }) };
    };
    if (deps.runPack) {
      // With no luna.yaml checks, the verifier is told the checks the machine detected, so it can name them in a finding's `check` (FV-008).
      const detectedChecks: CheckSpec[] = declared ? [] : commands.map((c) => ({ name: c.name, run: c.cmd }));
      pack = await deps.runPack(reviewContext, { ...(state.radius.length ? { blastRadius: state.radius } : {}), ...(state.image ? { image: state.image } : {}), ...(detectedChecks.length ? { detectedChecks } : {}) });
      if (signal.aborted) return aborted();
      pack = heldAtBar(pack);
      // Whether a second reviewer read the change, and how much of it: said on the report whichever way the stage ends.
      const opinion = secondOpinionOf(pack.detail?.helpers);
      if (opinion) classification = { secondOpinion: opinion };
      const note = secondOpinionNote(opinion);
      if (note) opinionFinding = [normaliseFinding({ path: "", line: 0, start_line: null, severity: "nit", category: "tests", title: note.title, body: note.body, suggestion_code: null, confidence: 1, review_note: true })];
      // A deliberate escalation is the pack's own answer, verbatim: it has no findings to compute a verdict from.
      if (pack.outcome === "escalated") return { ...pack, detail: { ...pack.detail, step: "review" } };
      const answer = answerOf(pack.detail);
      // Each finding gets its id; the same finding raised twice is one, at the highest level it was raised at. A finding from before v2.2 reads the same.
      reviewed = mergeDuplicateFindings(((Array.isArray(answer?.findings) ? answer.findings : pack.findings ?? []) as Finding[]).map(normaliseFinding));
      // The compliance lead reads the same change in the worktree; a blocker of its own fails the review like the verifier's, and its failure never does.
      if (deps.compliance && task.repoPath) {
        const slug = await deps.compliance.slugOf(task.repoPath).catch(() => null);
        const compliance = slug ? await runCompliance(deps.compliance, context, slug, null) : null;
        if (compliance) {
          pack = { ...pack, usage: addUsage(pack.usage, compliance.usage) };
          reviewed = mergeDuplicateFindings([...reviewed, ...compliance.findings.map(normaliseFinding)]);
          classification = { ...classification, compliance: { regimesRun: compliance.regimesRun, summary: compliance.summary, findings: compliance.findings.length, notes: compliance.notes } };
        }
      }
      // A locked test the repo's formatter reflowed says what it said, and lint requires the reflow: the review is no place to ask for it back
      // (DISC-53: "revert this formatting edit" sent Build to undo it, then to switch the formatter off for the file).
      const reflowed = context.testsCommit && deps.reformattedTests ? new Set(await deps.reformattedTests(cwd, context.testsCommit).catch(() => [] as string[])) : null;
      if (reflowed && reflowed.size > 0) reviewed = reviewed.filter((f) => !reflowed.has(f.path));
      classification = { ...classification, ...(await classify(reviewed)) };
      const edited = state.freshCommit ? await reviewerSourceEdits(cwd, state.freshCommit) : null;
      const withNote = (r: StageResult): StageResult => {
        if (!edited) return r;
        const noted = normaliseFinding({ path: "", line: 0, start_line: null, severity: "nit", category: "convention", title: "the reviewer's commits were left off the branch", body: editNote(edited.files), suggestion_code: null, confidence: 1, review_note: true });
        return { ...r, findings: [...(r.findings ?? []), noted], detail: { ...r.detail, reviewerSourceChange: { files: edited.files, note: editNote(edited.files) }, ...(Array.isArray(r.detail?.findings) ? { findings: [...(r.detail!.findings as unknown[]), noted] } : {}) } };
      };
      if (pack.outcome === "fail") return withNote({ ...pack, detail: { ...pack.detail, step: "review", ...classification, ...(await steadyReport()) } });
      // The docs-keeper names the doc sections the change made stale: nits after the classification, so no check or verdict reads them.
      if (deps.docsDrift && task.repoPath) {
        const slug = (await deps.docsDrift.slugOf(task.repoPath).catch(() => null)) ?? `local/${basename(task.repoPath).replace(/[^A-Za-z0-9_.-]/g, "-") || "repo"}`;
        const drift = await runDocsDrift(deps.docsDrift, context, slug, cwd, await changed(cwd, task.repoPath).catch(() => null));
        if (drift) {
          pack = { ...pack, usage: addUsage(pack.usage, drift.usage) };
          reviewed = mergeDuplicateFindings([...reviewed, ...drift.findings.map(normaliseFinding)]);
          classification = { ...classification, docsDrift: { findings: drift.findings.length, notes: drift.notes } };
        }
      }
      const standing = assemble(pack, reviewed, classification);
      const blockers = standing.outcome === "fail" ? 1 : 0;
      if (verifySteps({ env: "matched", review: "done", blockers, checks: null }) === "fail") return withNote({ ...standing, detail: { ...standing.detail, ...(await steadyReport()) } });
      // The checks would answer for code that holds the reviewer's source change: the run is the reviewer's fault, and Verify runs again (no finding for Build).
      if (edited) return { outcome: "fail", findings: [], detail: { step: "review", error: `verifying changed files that are not tests: ${edited.files.length > 0 ? edited.files.slice(0, 10).join(", ") : "its change could not be read"}`, runFailed: true, reviewerSourceChange: { files: edited.files, note: editNote(edited.files) } } };
    }
    // The steady checks' answers, when they finished and the review left its clone's head where the checks' clone was made: a reviewer that committed
    // tests has them linted too, in its own clone, as before.
    let reuse = new Map<string, Early>();
    /** The steady checks' answers on the card's own commit, when the reviewer committed on top of it: what the card's code answers without the reviewer's. */
    let cardsOwn = new Map<string, Early>();
    /** The test checks that passed beside the review on the card's code, when the reviewer committed on top of it: they hold for everything but its test files. */
    const leftOver = new Map<string, Early>();
    // Never started (the reviewer ran no container): a second clone made now would only repeat the install the review's clone has.
    if (steady?.began) {
      const done = await steady.result();
      if (signal.aborted) return aborted();
      const head = await (deps.headOf ?? deps.git.headCommit)(cwd).catch(() => null);
      if (done && head && head === done.commit) reuse = done.early;
      else if (done && head && done.commit === state.freshCommit) {
        for (const [name, answer] of done.early) {
          if (steadyCommands.some((c) => c.name === name)) cardsOwn.set(name, answer);
          else if (answer.result.code === 0) leftOver.set(name, answer);
        }
      }
    }

    const log: string[] = [];
    /** What each check ran and printed, for asking the base about the ones that fail. */
    const attempts = new Map<string, { argv: string[]; secrets: string[]; text: string; timedOut: boolean; ms: number; silenced?: boolean }>();
    const budgetMs = planned.budgetMs;
    const budgetSaid = `${Math.round(budgetMs / MINUTE)} minute`;
    const deadline = Date.now() + budgetMs;
    // The repo's services start once for every check, not once per check, and come down however the loop ends.
    let pass: Awaited<ReturnType<typeof openChecksSession<typeof checkExec>>>;
    try {
      pass = await openChecksSession(checkExec, { cwd, trust: trustOf(task), ...(task.repoPath ? { repoPath: task.repoPath } : {}), services: commands.length > 0 ? services : {} });
    } catch (error) {
      const escalated = escalationOf(error);
      if (escalated) return escalated;
      throw error;
    }
    // A check that passed on an earlier Verify of this card, on the same base, and that the fix since could not reach, keeps that pass instead of
    // running again (DISCOVER-300 ran Discover's whole hour-long suite on each of nine attempts for fix rounds of a few files). Only on the card's
    // own commit: when the reviewer committed in this clone, every check runs.
    const results = deps.checkResults ?? fileCheckResults(deps.stateDir);
    const ranOn = await (deps.headOf ?? deps.git.headCommit)(cwd).catch(() => null);
    const cardHead = state.freshCommit ?? ranOn;
    const cardBase = context.firstInputCommit ?? startSha ?? null;
    const kept = cardHead && ranOn === cardHead ? await results.read(task.id).catch(() => ({}) as Awaited<ReturnType<CheckResults["read"]>>) : {};
    const changedBetween = deps.changedBetween ?? (async (path: string, from: string, to: string) => {
      const out = await deps.git.diffNameStatus(path, from, to);
      return out.split("\n").filter((l) => l.trim()).map((l) => l.split("\t").at(-1) ?? "").filter(Boolean);
    });
    // A move onto a newer default branch replays the card, so the commit a pass was kept at may be only in the card's own worktree, not in
    // this clone: each diff is read from the first copy that has both commits.
    const copies = [...new Set([cwd, task.worktreePath].filter((p): p is string => typeof p === "string" && p.length > 0))];
    const changedIn = async (from: string, to: string): Promise<string[] | null> => {
      for (const path of copies) {
        const out = await changedBetween(path, from, to).catch(() => null);
        if (out) return out;
      }
      return null;
    };
    // What the reviewer's commit added or changed, for the test checks that passed beside the review.
    const reviewerDiff = leftOver.size > 0 && state.freshCommit && ranOn ? await deps.git.diffNameStatus(cwd, state.freshCommit, ranOn).catch(() => null) : null;
    const sinceKept = new Map<string, string[] | null>();
    const baseSince = new Map<string, string[] | null>();
    const reusedOf = new Map<string, string>();
    for (const { name } of commands) {
      const k = kept[name];
      if (!k || !cardHead) continue;
      if (!sinceKept.has(k.commit)) sinceKept.set(k.commit, k.commit === cardHead ? [] : await changedIn(k.commit, cardHead));
      // The card moved onto a newer default branch since that pass: what the branch itself changed between the two bases also decides
      // (a base that moves on every run must not rerun the whole suite on every run).
      if (k.base && cardBase && k.base !== cardBase && !baseSince.has(k.base)) baseSince.set(k.base, await changedIn(k.base, cardBase));
      const why = reusedCheck(selectedChecks.find((c) => c.name === name) ?? {}, k, cardBase, sinceKept.get(k.commit)!, k.base && cardBase && k.base !== cardBase ? baseSince.get(k.base) : undefined);
      if (why) reusedOf.set(name, why);
    }
    try {
      for (const [index, { name, cmd, argv, secrets: declaredSecrets }] of commands.entries()) {
        const kept = reusedOf.get(name);
        if (kept) {
          log.push(`$ ${cmd}\n(kept: ${kept})\n`);
          reports.push({ name, cmd, ok: true, tail: kept, ms: 0, reused: kept });
          continue;
        }
        const steady = reuse.get(name);
        // A check runs beside the reviewer on a share of the size (STEADY_SHARE, BESIDE_TEST_SHARE): one a signal killed there runs again here at full size.
        const survived = (answer: Early | undefined) => (answer && !diedOfMemory(answer.result.code, `${answer.result.stdout}\n${answer.result.stderr}`) ? answer : undefined);
        const own = survived(leftOver.get(name));
        const reviewerFiles = own && reviewerDiff !== null ? reviewerTestFiles(reviewerDiff, selectedChecks.find((c) => c.name === name)?.cwd, Object.keys(services).length > 0) : null;
        // The reviewer's commit holds no test file this check runs: the answer beside the review is the answer.
        const early = survived(steady) ?? (reviewerFiles?.length === 0 ? own : undefined);
        const narrowedTo = own && reviewerFiles && reviewerFiles.length > 0 ? narrowedArgv(argv, reviewerFiles) : null;
        let answered: NonNullable<CheckReport["answered"]> = early ? "beside" : "whole";
        // A check the beside run already answered takes the time it took (the answer is read as if it ran here).
        let began = Date.now() - (early?.ms ?? 0);
        const remaining = deadline - Date.now();
        let result: ExecResult;
        let timedOut = false;
        let silenced = false;
        if (early) {
          result = early.result;
        } else if (remaining <= 0) {
          result = { code: 1, stdout: "", stderr: `skipped: the ${budgetSaid} checks budget ran out` };
          timedOut = true;
        } else {
          await deps.progress?.({ check: name, on: "change", i: index + 1, n: commands.length }).catch(() => {});
          const runOnce = (share?: { cpu: number; memory: number }, command = argv) =>
            pass.exec(command[0]!, command.slice(1), {
              cwd,
              signal,
              timeoutMs: Math.max(1, deadline - Date.now()),
              idleTimeoutMs: silenceMinutes * MINUTE,
              env: changeEnv,
              services,
              trust: trustOf(task),
              ...cacheFor("change"),
              ...(task.repoPath ? { repoPath: task.repoPath } : {}),
              ...(declaredSecrets && declaredSecrets.length > 0 ? { secrets: declaredSecrets } : {}),
              ...(state.image ? { image: state.image } : {}),
              ...(share ? { share } : {}),
            });
          try {
            // The reviewer's test files alone, on top of the answer beside the review; a run that does not pass (a runner that finds none of them
            // among its tests answers like a failure) is no answer, and the check runs whole as it always did.
            const quick = narrowedTo ? await runOnce(undefined, narrowedTo) : null;
            if (quick && quick.code === 0 && !signal.aborted) {
              result = Object.assign({}, own!.result, { blocked: (quick as { blocked?: unknown }).blocked });
              began -= own!.ms;
              answered = "narrowed";
            } else result = await runOnce();
            // A check whose process or task a signal killed (exit 137, or a runner's task that exited 128 + signal) runs once more with twice the
            // memory, as Build's sweep does; the docker adapter holds it to what the host has. What it says the second time stands.
            if (answered === "whole" && !signal.aborted && !result.idle && Date.now() < deadline && diedOfMemory(result.code, `${result.stdout}\n${result.stderr}`)) {
              result = await runOnce({ cpu: 1, memory: MEMORY_RETRY_FACTOR });
            }
          } catch (error) {
            const escalated = escalationOf(error);
            if (escalated) return escalated;
            throw error;
          }
          silenced = result.idle === true;
          timedOut = silenced || (result.code !== 0 && Date.now() >= deadline);
          for (const payload of blockedPayloads((result as { blocked?: Parameters<typeof blockedPayloads>[0] }).blocked, "check")) await Promise.resolve(context.emit?.("sandbox.egress_blocked", payload)).catch(() => {});
        }
        if (signal.aborted) return aborted();
        // The shell's "command not found": the runner image lacks the tool. No implementing
        // attempt can fix that, so this escalates instead of burning the retry cap.
        if (result.code === 127) {
          return {
            outcome: "escalated",
            detail: {
              step: "checks",
              reason: `\`${cmd}\` cannot run: the runner image lacks the tool (exit 127: ${tailOf(result.stderr || result.stdout).trim() || "command not found"})`,
              options: ["add the tool to apps/machine/runner/Dockerfile and rebuild (pnpm images)", "change the repo's test command"],
            },
          };
        }
        const text = `${result.stdout}${result.stderr ? `\n${result.stderr}` : ""}`;
        const stopNote = silenced ? `stopped: no output for ${silenceMinutes} minutes, taken as hung` : planned.capped ? `stopped: over the ${ceilingMinutes}-minute ceiling` : `timed out: the ${budgetSaid} checks budget ran out`;
        const tail = tailOf(timedOut ? `${text}\n${stopNote}` : text);
        const ms = Math.max(0, Date.now() - began);
        log.push(`$ ${cmd}\n(exit ${result.code})\n${text}\n(took ${seconds(ms)})\n`);
        reports.push({ name, cmd, ok: result.code === 0, tail, ms, answered });
        attempts.set(name, { argv, secrets: declaredSecrets ?? [], text, timedOut, ms, ...(silenced ? { silenced: true } : {}) });
      }
    } finally {
      await pass.close();
    }
    // What passed is how long these checks take: the next run's budgets learn from it.
    if (task.repoPath) await durations.record(task.repoPath, reports.filter((r) => r.ok === true && r.name && attempts.has(r.name) && typeof r.ms === "number" && !attempts.get(r.name)?.timedOut).map((r) => ({ name: r.name!, ms: Math.max(1, r.ms!) }))).catch(() => {});
    // What ran on the card's own commit is kept for the next Verify: a pass with its commit and base, a failure forgotten (it always runs again).
    if (cardHead && ranOn === cardHead) {
      const ran = reports.filter((r) => r.name && attempts.has(r.name) && !attempts.get(r.name)?.timedOut);
      await results.record(task.id, { passed: ran.filter((r) => r.ok === true).map((r) => ({ name: r.name!, commit: cardHead, base: cardBase })), failed: ran.filter((r) => r.ok === false).map((r) => r.name!) }).catch(() => {});
    }
    reports.push(...skipped);
    // No test command (a docs, shell or markdown-only repo): the pack still proves each
    // scenario by direct check, so the stage goes on with a note instead of failing here.
    if (noTests) reports.push({ check: "none", note: "no test command detected; verifying proves the scenarios by direct check" });
    const runDir = join(deps.stateDir, "runs", context.runId);
    await mkdir(runDir, { recursive: true });
    const transcriptPath = join(runDir, "checks.log");
    await writeFile(transcriptPath, log.join("\n") || "no checks detected\n");

    // A steady check (lint, types, format) that fails only for what the reviewer committed is the reviewer's, not the change's: its file is not on the
    // branch, so Build could neither see nor fix it (a finished card went back to Build for a test the reviewer had left unformatted). The card's own
    // answer stands in its place, and the reviewer's commit stays off the branch. A test check is never read this way: a reviewer's failing test is a finding.
    const reviewersOwn: Array<{ name: string; lines: string[] }> = [];
    for (const r of reports) {
      const attempt = attempts.get(r.name ?? "");
      const own = cardsOwn.get(r.name ?? "");
      if (r.ok !== false || !attempt || attempt.timedOut || !own) continue;
      const text = `${own.result.stdout}${own.result.stderr ? `\n${own.result.stderr}` : ""}`;
      const lines = failingLinesOnlyIn(attempt.text, [text]);
      if (own.result.code !== 0 && lines.length === 0) continue;
      reviewersOwn.push({ name: r.name ?? "", lines });
      r.ok = own.result.code === 0;
      r.tail = tailOf(text);
      r.ms = own.ms;
      attempts.set(r.name ?? "", { ...attempt, text, ms: own.ms });
    }
    if (reviewersOwn.length > 0) await appendFile(transcriptPath, `\n--- the reviewer's own ---\n${reviewersOwn.map((o) => `${o.name}: failed on what the reviewer committed, so the card's own answer is used: ${o.lines.join("; ")}`).join("\n")}\n`).catch(() => {});
    const reviewersNote = reviewersOwn.length > 0 ? { reviewerTests: { leftOut: true, checks: reviewersOwn.map((o) => o.name), lines: reviewersOwn.flatMap((o) => o.lines) } } : {};
    // Said on a passing report only: a card that fails for its own code goes back to Build with what Build can fix.
    const reviewersFinding: Finding[] = reviewersOwn.length === 0 ? [] : [
        normaliseFinding({
          path: "",
          line: 0,
          start_line: null,
          severity: "nit",
          category: "tests",
          title: `the reviewer's own tests fail ${reviewersOwn.map((o) => o.name).join(", ")}, so they were left out of the branch`,
          body: reviewersOwn.flatMap((o) => o.lines).join("\n"),
          suggestion_code: null,
          confidence: 1,
        }),
      ];

    let failed = reports.filter((r) => r.ok === false);
    // A failing check is asked again on the base. What fails there too is not the change's: it is the environment's (a service the container
    // lacks, the user it runs as) or the base's own. Only what passes on the base and fails here goes back to Build.
    const redOnBase: Array<{ name: string; tests: string[] }> = [];
    /** What each base answer was, for the checks log: a check blamed on the change says why (DISC-53: no one could tell). */
    const baseLog: string[] = [];
    const baseline = deps.baseline;
    let baseSha: string | null = null;
    // A failing check whose failing test files can be named and narrowed runs once more on the change, for those files alone: one that passes the
    // second time is a flake, noted in `flaky` and never sent to Build (DISC-53: a mock-order flake in a develop test sent a finished card back).
    // When every failing file is one the change does not touch (nor anything that depends on it), they run again up to twice, alone: the change cannot have
    // caused a load-dependent failure there, and a rerun that passes is the answer. A file the change touches, or one that cannot be placed (the change's files
    // unknown), runs again once, as the change may have broken it.
    const flaky: Array<{ name: string; tests: string[]; reruns: number; outsideChange: boolean }> = [];
    const reach = changedFiles ? [...changedFiles, ...state.radius] : null;
    for (const r of failed) {
      const attempt = attempts.get(r.name ?? "");
      if (!attempt || attempt.timedOut) continue;
      const rerun = await rerunFailingFiles({
        text: attempt.text,
        argv: attempt.argv,
        reach,
        folder: selectedChecks.find((c) => c.name === r.name)?.cwd,
        run: async (narrowed) => {
          try {
            const again = await checkExec(narrowed[0]!, narrowed.slice(1), {
              cwd,
              signal,
              timeoutMs: Math.max(BASE_CHECK_TIMEOUT_MS, Math.round(attempt.ms * 1.5)),
              env: changeEnv,
              services,
              ...(task.repoPath ? { repoPath: task.repoPath } : {}),
              trust: trustOf(task),
              ...(attempt.secrets.length > 0 ? { secrets: attempt.secrets } : {}),
              ...(state.image ? { image: state.image } : {}),
            });
            return signal.aborted ? null : again.code;
          } catch {
            return null;
          }
        },
      });
      if (signal.aborted) return aborted();
      if (!rerun) continue;
      const { files, passedOn, ran, most, outsideChange } = rerun;
      if (passedOn > 0) {
        flaky.push({ name: r.name ?? "", tests: files, reruns: passedOn, outsideChange });
        baseLog.push(`${r.name}: ${files.join(", ")} passed on run ${passedOn} of ${most} when run again on the change${outsideChange ? " (files the change does not touch)" : ""}, so it is a flake, not the change's`);
      } else if (ran > 0) baseLog.push(`${r.name}: ${files.join(", ")} failed again when run again on the change (${ran} run${ran === 1 ? "" : "s"})${outsideChange ? ", in files the change does not touch" : ""}`);
    }
    failed = failed.filter((r) => !flaky.some((f) => f.name === r.name));
    if (failed.length > 0 && baseline && task.repoPath && task.branch) {
      // The card's own start, as Build's sweep asks it (`sweepBaseOf`): where the person's checkout branch left the repository is another commit (DISCOVER-301).
      const start = context.firstInputCommit;
      const atStart = start && SHA.test(start) ? (worktree: string, repo: string) => deps.git.scopeStartOf(worktree, repo, start) : null;
      // Read in the card's folder, the one the base clone is made from: a start merged with the parent's branch is a commit written where it is
      // read, and one written in this clone is in no store the base clone can read (DISCOVER-306 and -307 went round Verify and Build on it).
      const base = await (baseline.base ?? atStart ?? deps.git.branchBase)(state.card ?? cwd, task.repoPath).catch(() => null);
      if (base && SHA.test(base)) {
        baseSha = base;
        const cache: BaseAnswerCache = baseline.cache ?? deps.fs.baseAnswerStore(deps.stateDir).forRepo(task.repoPath);
        {
          const also = baseline.also ? await baseline.also().catch(() => null) : null;
          const commits = [base, ...(also && SHA.test(also) && also !== base ? [also] : [])];
          const clones = new Map<string, { path: string }>();
          try {
            for (const [index, r] of failed.entries()) {
              const attempt = attempts.get(r.name ?? "");
              if (!attempt || attempt.timedOut) continue;
              const files = failingTestFiles(attempt.text);
              const narrowed = narrowedArgv(attempt.argv, files);
              // Each commit's failing output, joined: the change's failure is not its own when every test file it failed on is named there, and
              // (with no test file to name: a lint, a typecheck) every failing line it shows is in that output too, so a lint error only the change
              // has never hides behind a base whose lint is red (DISC-53's develop had 24 lint errors of its own).
              const seen: string[] = [];
              for (const commit of commits) {
                // A whole check's answer is the same whatever files the change failed on; a narrowed one is the answer for those files.
                const key = baseAnswerKey({ commit, ...(state.image ? { image: state.image } : {}), name: r.name ?? "", command: attempt.argv.join(" "), files: narrowed ? files : [] });
                let answer = await cache.get(key);
                const kept = stillFresh(answer);
                const said = (result: "hit" | "miss", red?: boolean) => Promise.resolve(context.emit?.("verify.base_answer", { check: r.name ?? "", base: commit, result, ...(red === undefined ? { answered: false } : { red }) })).catch(() => {});
                // The base run's own time: as long as the check took here, with room, and never less than BASE_CHECK_TIMEOUT_MS (DISC-53: develop's
                // whole backend suite takes about an hour, and could never answer in 15 minutes).
                const limit = Math.max(BASE_CHECK_TIMEOUT_MS, Math.round(attempt.ms * 1.5));
                let started = Date.now();
                if (!stillFresh(answer)) {
                  answer = undefined;
                  await deps.progress?.({ check: r.name ?? "", on: commit === base ? "base" : "also", i: index + 1, n: failed.length }).catch(() => {});
                  let ran: ExecResult;
                  try {
                    let clone = clones.get(commit);
                    if (!clone) {
                      // Made from the card's own folder, not Verify's clone of it: the base clone is the card's `<card>.base-<sha>`, one per base commit,
                      // reused by every later round with its install, and removed with the card.
                      clone = await baseline.clone(state.card ?? cwd, task.branch, `${context.runId}-${commit === base ? "base" : "also"}`, commit);
                      clones.set(commit, clone);
                    }
                    // The clock starts once the clone is installed: its install is not the check's time (DISC-53: a 15-minute install made develop's
                    // red lint read as timed out, so the card was blamed for it).
                    started = Date.now();
                    const argv = narrowed ?? attempt.argv;
                    ran = await checkExec(argv[0]!, argv.slice(1), {
                      cwd: clone.path,
                      signal,
                      timeoutMs: limit,
                      env: checkEnv(process.env, { ...identityEnv, HARDNESS_STAGE: "verifying" }),
                      services,
                      repoPath: task.repoPath,
                      trust: trustOf(task),
                      ...cacheFor("base"),
                      ...(attempt.secrets.length > 0 ? { secrets: attempt.secrets } : {}),
                      ...(state.image ? { image: state.image } : {}),
                    });
                  } catch (error) {
                    // The commit could not be asked (no clone, no sandbox): the answer is unknown, so it accounts for nothing.
                    if (signal.aborted) return aborted();
                    baseLog.push(`base ${commit.slice(0, 8)}: ${r.name} could not be asked (${String((error as Error)?.message ?? error).slice(0, 200)}), so it stays the change's`);
                    await said("miss");
                    continue;
                  }
                  if (signal.aborted) return aborted();
                  // A run that timed out or could not start says nothing.
                  if (ran.code === 127 || (ran.code !== 0 && Date.now() - started >= limit)) {
                    baseLog.push(`base ${commit.slice(0, 8)}: ${r.name} ${ran.code === 127 ? "could not start (exit 127)" : `ran out of its ${Math.round(limit / MINUTE)} minutes`}, so it stays the change's`);
                    await said("miss");
                    continue;
                  }
                  answer = { red: ran.code !== 0, at: Date.now(), ...(isSteadyCheck(r.name ?? "", attempt.argv) ? { steady: true } : {}), ...(ran.code !== 0 ? { output: `${ran.stdout}\n${ran.stderr}`.slice(-BASE_OUTPUT_CAP) } : {}) };
                  await cache.set(key, answer);
                }
                await said(kept ? "hit" : "miss", answer.red);
                if (!answer.red || !answer.output) {
                  baseLog.push(`base ${commit.slice(0, 8)}: ${r.name} passed there, so its failure is the change's`);
                  continue;
                }
                seen.push(answer.output);
                const together = seen.join("\n");
                // A narrowed turbo run prints its files without the package the change's output named: compared by path, the package being the same one.
                const named = failingTestFiles(together).map(unqualified);
                const sameLines = files.length > 0 || alsoOnBase(attempt.text, together);
                if (files.every((f) => named.includes(unqualified(f))) && sameLines) {
                  baseLog.push(`base ${commit.slice(0, 8)}: ${r.name} failed there too, the same way, so it is not the change's`);
                  redOnBase.push({ name: r.name ?? "", tests: files });
                  break;
                }
                // What Build must look at first: on a base with many failing lines, the one that is new can be outside the kept end of the output.
                const mine = files.length === 0 ? failingLinesOnlyIn(attempt.text, seen) : [];
                if (mine.length > 0) r.tail = `Only on this change, not on the base:\n${mine.slice(0, 20).join("\n")}\n\n${tailOf(attempt.text)}`;
                baseLog.push(`base ${commit.slice(0, 8)}: ${r.name} failed there too, but not on every line or test file the change failed on, so it stays the change's`);
              }
            }
          } finally {
            for (const c of clones.values()) await baseline.remove(c.path).catch(() => {});
          }
        }
        failed = failed.filter((r) => !redOnBase.some((red) => red.name === r.name));

      }
    }
    // What fails on the base the same way is the repository's own: Verify goes on to its review and says so (the user's call, DISC-53), as the
    // regression sweep does. Only a failure the change alone has goes back to Build.
    if (baseLog.length > 0) await appendFile(transcriptPath, `\n--- asked again (on the change, on the base) ---\n${baseLog.join("\n")}\n`).catch(() => {});
    const baseNote = { ...reviewersNote, ...(redOnBase.length > 0 ? { redOnBase, base: baseSha } : {}), ...(flaky.length > 0 ? { flaky } : {}) };
    // A check the budget ran out on says nothing about the change: it is not Build's to fix. When nothing else failed, a person decides
    // (more time, fewer checks); otherwise only the real failures go back, and these are noted.
    const notRun = failed.filter((r) => attempts.get(r.name ?? "")?.timedOut).map((r) => r.name ?? "");
    if (notRun.length > 0) {
      failed = failed.filter((r) => !notRun.includes(r.name ?? ""));
      if (failed.length === 0) {
        const silent = notRun.filter((n) => attempts.get(n)?.silenced);
        const outOfTime = notRun.filter((n) => !attempts.get(n)?.silenced);
        // The ceiling is the one hard limit: past it a person decides (a `budget` stop is never answered by the machine).
        if (planned.capped && outOfTime.length > 0) {
          return {
            outcome: "escalated",
            detail: {
              escalation: "budget",
              step: "checks",
              reason: `the checks went over the ${ceilingMinutes}-minute ceiling before ${outOfTime.join(", ")} finished, so they say nothing about the change`,
              notRun,
              checks: reports,
              ...baseNote,
              options: ["raise verify.checks_ceiling_minutes for this repository", "narrow or speed up the repository's checks (filters, --concurrency)"],
            },
            run: { transcriptPath },
          };
        }
        return {
          outcome: "escalated",
          detail: {
            escalation: "env_broken",
            envBroken: true,
            step: "checks",
            reason:
              outOfTime.length === 0
                ? `${silent.join(", ")} printed nothing for ${silenceMinutes} minutes, so ${silent.length === 1 ? "it was" : "they were"} stopped as hung and say nothing about the change`
                : `the ${budgetSaid} checks budget ran out before ${notRun.join(", ")} finished, so they say nothing about the change`,
            notRun,
            checks: reports,
            ...baseNote,
            options: ["retry: a check that ran long once may fit now", "narrow or speed up the repository's checks in luna.yaml (filters, --concurrency)"],
          },
          run: { transcriptPath },
        };
      }
    }
    const notRunNote = notRun.length > 0 ? { notRun } : {};
    // A criterion the reviewer left to the machine's checks is tied to what its check did: a failed check is a failed criterion.
    const statusOf = (name: string): CheckStatus => {
      const is = (other?: string) => (other ?? "").toLowerCase() === name.toLowerCase();
      if (reports.some((r) => is(r.name) && r.skipped) || notRun.some(is)) return "not_run";
      if (failed.some((r) => is(r.name))) return "failed";
      if (flaky.some((f) => is(f.name))) return "flaky";
      if (redOnBase.some((f) => is(f.name))) return "base";
      return reports.some((r) => is(r.name) && r.ok === true) ? "passed" : "unknown";
    };
    const reviewResults = pack ? answerOf(pack.detail)?.results : undefined;
    const tie = Array.isArray(reviewResults) ? tieToChecks(reviewResults, statusOf) : null;
    const proofNote = tie && tie.proof.length > 0 ? { machineProof: tie.proof } : {};
    if (failed.length > 0) {
      const checkFindings: Finding[] = failed.map((r) => ({
        path: "",
        line: 0,
        start_line: null,
        severity: "test",
        category: "tests",
        title: `${r.name} failed`,
        body: r.tail ?? "",
        suggestion_code: null,
        confidence: 1,
      }));
      const findings = [...reviewed, ...checkFindings, ...(tie?.findings ?? [])];
      const list = failed.map((r) => ({ name: r.name, cmd: r.cmd, tail: r.tail }));
      return {
        outcome: "fail",
        detail: {
          step: "checks",
          failed: list,
          summary: `${failed.map((r) => r.name).join(", ")} failed`,
          error: `\`${failed[0]!.cmd}\` failed:\n${(failed[0]!.tail ?? "").slice(-4000)}`,
          findings,
          checks: reports,
          ...baseNote,
          ...(classification.secondOpinion ? { secondOpinion: classification.secondOpinion } : {}),
          ...notRunNote,
          ...(tie && tie.proof.length > 0 ? { results: tie.results } : {}),
          ...proofNote,
        },
        findings,
        run: { transcriptPath },
      };
    }

    // Coverage of the change's added lines, from the report each passing check that names one wrote.
    let coverage: CoverageSummary | null = null;
    const coverageFindings: Finding[] = [];
    for (const check of selectedChecks) {
      if (!check.coverage || !reports.some((r) => r.name === check.name && r.ok === true)) continue;
      const relative = join(check.cwd ?? "", check.coverage);
      const path = await pathUnder(cwd, relative);
      const text = path ? await readBounded(path, REPORT_FILE_CAP) : null;
      if (text === null) {
        reports.push({ name: check.name, note: `coverage report ${check.coverage} not found` });
        continue;
      }
      const diff = await diffSince(cwd, task.repoPath ?? cwd, context.firstInputCommit).catch(() => null);
      if (!diff) {
        reports.push({ name: check.name, note: "coverage: the branch's diff is unknown" });
        continue;
      }
      const summary = patchCoverage({ lcov: parseLcov(text, { root: cwd, ...(check.cwd ? { cwd: check.cwd } : {}) }), added: addedLineNumbers(diff), report: relative });
      coverage = coverage ? { files: [...coverage.files, ...summary.files], total: { added: coverage.total.added + summary.total.added, covered: coverage.total.covered + summary.total.covered }, report: coverage.report } : summary;
    }
    // One finding when the patch's coverage is under the repository's bar (`verify.coverage_drop_max`), naming the files.
    const dropped = coverage ? coverageFinding(coverage, coverageDropMax) : null;
    if (dropped) coverageFindings.push(dropped);
    // The repository's own mutation command (from its luna.yaml, never from text a model wrote), run in the sandbox after the checks; its output is data, read for one score line.
    let mutationDetail: Record<string, unknown> = {};
    if (mutationConfig.command) {
      let ran: ExecResult;
      try {
        // As every check: the card's repository names its image, its list and its install; nothing runs on the machine's bare defaults.
        ran = await checkExec("sh", ["-c", mutationConfig.command], { cwd, signal, timeoutMs: Math.max(deadline - Date.now(), MINUTE), env: changeEnv, services, trust: trustOf(task), ...(task.repoPath ? { repoPath: task.repoPath } : {}), ...(state.image ? { image: state.image } : {}) });
      } catch (error) {
        const escalated = escalationOf(error);
        if (escalated) return escalated;
        throw error;
      }
      for (const payload of blockedPayloads((ran as { blocked?: Parameters<typeof blockedPayloads>[0] }).blocked, "check")) await Promise.resolve(context.emit?.("sandbox.egress_blocked", payload)).catch(() => {});
      if (signal.aborted) return aborted();
      // A run that failed has no score to trust, whatever it printed.
      const score = ran.code === 0 ? parseMutationScore(`${ran.stdout}\n${ran.stderr}`) : null;
      if (score === null) reports.push({ name: "mutation", note: "the mutation run printed no score" });
      else {
        mutationDetail = { mutation: { score, min: mutationConfig.min_score } };
        const low = mutationFinding(score, mutationConfig.min_score);
        if (low) coverageFindings.push(low);
      }
    }
    const coverageDetail = { ...(coverage ? { coverage } : {}), ...mutationDetail };

    // The review already ran (when agents are on) and no blocker stands: the report is its result with the suite's.
    const noTestsNote = noTests ? { note: "no test command detected; verifying proves the scenarios by direct check" } : {};
    if (!pack) {
      return { outcome: "pass", detail: { step: "checks", note: "review: skipped (agents off)", checks: reports, ...coverageDetail, ...baseNote }, ...(coverageFindings.length > 0 ? { findings: coverageFindings } : {}), run: { transcriptPath } };
    }
    // The review's results with the machine-proved ones tied to their checks: the verdict below reads these.
    const tiedPack = tie && tie.proof.length > 0 ? { ...pack, detail: { ...pack.detail, answer: { ...answerOf(pack.detail), results: tie.results } } } : pack;
    return assemble(tiedPack, [...reviewed, ...reviewersFinding, ...opinionFinding, ...coverageFindings, ...(tie?.findings ?? [])], { checks: reports, ...coverageDetail, ...classification, ...noTestsNote, ...baseNote, ...proofNote });
  };
  /** One should_fix finding when the counted diff is over `size.hard_limit_loc`, unless an approved plan gate carries `keepWhole` (a person's recorded override). */
  const sizeFinding = async (context: StageContext, worktreePath: string | null | undefined, repoPath: string | null): Promise<Finding | null> => {
    if (!worktreePath) return null;
    const kept = context.approvals.some((a) => a.kind === "awaiting_approval" && a.decision === "approved" && (a.response as { keepWhole?: unknown } | null)?.keepWhole === true);
    if (kept) return null;
    const limit = ((await deps.policy?.(repoPath))?.size ?? FACTORY_DEFAULTS.size).hard_limit_loc;
    const counted = await diffStat(worktreePath, repoPath, context.firstInputCommit).catch(() => null);
    if (!counted || counted.added + counted.removed <= limit) return null;
    return { path: "", line: 0, start_line: null, severity: "should_fix", category: "size", title: `the change is ${counted.added + counted.removed} lines, over the limit of ${limit}`, body: `${counted.added} lines added and ${counted.removed} removed; the limit is ${limit}. A change this size is hard to review as one pull request.`, suggestion_code: null, confidence: 1 };
  };
  return async (context) => {
    const { task } = context;
    const state: { radius: string[]; image?: string; card?: string; cleanup?: () => Promise<void>; freshCommit?: string } = { radius: [], ...(task.worktreePath ? { card: task.worktreePath } : {}) };
    // The repository's image is chosen once here: the environment compared below, the checks and the review run in this one, so what is recorded
    // is what ran even when a floating base moves meanwhile. One that cannot be built is an environment problem with the reason.
    if (deps.imageOf && task.repoPath) {
      try {
        state.image = await deps.imageOf(task.repoPath, context.signal);
      } catch (error) {
        if (!(error instanceof RepoImageError)) throw error;
        return { outcome: "escalated", detail: { escalation: "env_broken", envBroken: true, step: "image", reason: `the repository's image could not be built: ${error.reason}`, options: ["fix sandbox.image.base in luna.yaml, or remove it to use the machine's image, then resume"] } };
      }
    }
    // A resumed run (the machine restarted, the stage's container still running) reuses the clone that container works in: making it again would
    // wipe the folder under it (DISC-53: a reattached review's /work was deleted mid-run).
    const cloning = Date.now();
    const fresh = deps.fresh && task.worktreePath && task.branch ? await deps.fresh.make(task.worktreePath, task.branch, context.runId, context.resume ? { reuse: true } : undefined) : null;
    const cloneMs = Math.max(0, Date.now() - cloning);
    if (fresh) state.freshCommit = fresh.commit;
    // Whatever the stage reads and runs is the fresh clone's; the card's folder is only touched to take a fast-forward back.
    const inFresh: StageContext = fresh ? { ...context, task: { ...task, worktreePath: fresh.path } } : context;
    // The environment Verify has, against the one Build recorded: a lockfile that differs at the same commit is a blocker. A different image is a note.
    let envReproduction: string | null = null;
    let envFinding: Finding | null = null;
    if (fresh && deps.buildEnv && deps.envOf) {
      const recorded = await deps.buildEnv(task.id);
      if (recorded) {
        const compared = compareEnv(recorded, await deps.envOf(fresh.path, fresh.commit, task.repoPath ?? undefined, state.image));
        // An image-only difference is a note on the report, not a failure: see compareEnv.
        envReproduction = compared.matched ? (compared.notes.length > 0 ? compared.notes.join("; ") : "matched") : compared.differences.join("; ");
        if (!compared.matched) {
          envFinding = { path: "", line: 0, start_line: null, severity: "blocker", category: "env", title: "the environment Verify has is not the one Build ran in", body: compared.differences.join("\n"), suggestion_code: null, confidence: 1 };
        }
      }
    }
    let result: StageResult;
    try {
      result = verifySteps({ env: envFinding ? "mismatch" : "matched", review: null, blockers: 0, checks: null }) === "fail" && envFinding
        ? ({ outcome: "fail", detail: { step: "env", error: envFinding.body, summary: envFinding.title, findings: [envFinding] }, findings: [envFinding] } as StageResult)
        : await verify(inFresh, state);
    } finally {
      // Steady checks beside the review, if any: stopped and their clone removed however the stage ended.
      await state.cleanup?.().catch(() => {});
    }
    if (fresh) {
      // The fresh folder is never the task's workspace.
      const { workspace: _fresh, ...rest } = result;
      result = { ...rest, detail: { ...result.detail, freshClone: { commit: fresh.commit, ms: cloneMs }, ...(envReproduction ? { envReproduction } : {}) } };
      // What the reviewer committed stays off the branch when it fails a check the card's own code passes.
      if (result.outcome === "pass" && !result.detail?.reviewerTests) {
        const back = await deps.fresh!.bringBack(task.worktreePath!, fresh.path, task.branch!, fresh.commit);
        if (!back.ok) result = { ...result, outcome: "fail", detail: { ...result.detail, error: `what the verifying stage added could not be brought back: ${back.reason ?? "unknown"}` } };
      }
      // Kept on an escalation, for the person to look at (slice 7 sets how long); removed otherwise.
      if (result.outcome !== "escalated") await deps.fresh!.remove(fresh.path);
      else await deps.fresh!.keep?.(fresh.path, task.id, context.runId);
    }
    // The counted size is a finding, not a gate: a change that grew past the hard limit is said on the report and the PR, where its reviewer reads it.
    const grown = result.outcome === "pass" ? await sizeFinding(context, task.worktreePath, task.repoPath) : null;
    if (grown) result = { ...result, findings: [...(result.findings ?? []), grown], detail: { ...result.detail, ...(Array.isArray(result.detail?.findings) ? { findings: [...(result.detail!.findings as unknown[]), grown] } : {}) } };
    return state.radius.length > 0 ? { ...result, detail: { ...result.detail, blastRadius: state.radius } } : result;
  };
}
