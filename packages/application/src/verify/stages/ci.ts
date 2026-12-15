// The ci_watch stage: poll the PR's checks until they settle. Green passes; red goes to the
// ci_watch pack, whose verdict decides: fixable fails (the loop hands its findings to
// implementing), flake and infra re-run the failed workflow once (infra escalates if it stays red), needs_debug escalates to a
// human with the pack's reason. The pack runs in a sandbox with no GitHub credential, so the
// host fetches the PR, the checks and the failed run's log and hands them over as context.
import { Fence, isFenced } from "@application/ops/fence.ts";
import { onePassOf } from "@application/github/routed-github.ts";
import { TrackedPass } from "@application/ship/tracked-pass.ts";
import type { CiContext, DecisionOverrides, Finding } from "@hardness/contracts";

import { type GitExec as GitExec, type GitPort, type RebaseResult } from "@application/shared/ports/git.ts";
import { HOST_GIT, isBranchName } from "@hardness/domain/shared";
import type { ProcessPort } from "@application/shared/ports/process.ts";
import { FAILED_CHECK_STATES, PENDING_CHECK_STATES } from "@hardness/domain/verify";
import { redact } from "@hardness/domain/shared";
import { safe } from "@hardness/domain/shared";
import { reproduceOf } from "@hardness/domain/verify";
import { postable } from "@hardness/domain/shared";
import { type Check, type GitHub, messageOf } from "@application/shared/github.ts";
import { alreadyMerged } from "@application/ship/stages/already-merged.ts";
import type { StageContext, StageResult, StageRunner } from "@application/shared/ports.ts";
import { type CiFact, type TruthSink, ciClassTruth } from "@application/agents/decision-truth.ts";
import { type Decide, judgeCheck } from "./check-decide.ts";
import { followUpAfterMerge, headSha, parentWinsFor, pushBranch, pushFailure, restoreHead } from "@application/ship/stages/deliver.ts";
import type { MergeInput, MergeOutcome } from "@application/ship/stages/ship-merge.ts";
import { tailOf } from "./sweep.ts";

const MINUTE = 60_000;
/** How long a re-run is waited for: never less than the floor, else half as long again as the failed job took the first time plus five minutes, and never more than the ceiling. */
const RERUN_WAIT_FLOOR_MS = 15 * MINUTE;
const RERUN_WAIT_CEILING_MS = 120 * MINUTE;
/** The re-runs the repository allows when the policy cannot be read: `verify.ci_flaky_reruns`' default. */
const DEFAULT_RERUNS = 2;
/** How long a push may take to show the checks the commit before it had: a workflow run is
 *  created a few seconds after the push, and until then only the fast external checks exist. */
const NEW_RUN_GRACE_MS = 3 * MINUTE;
/** The pack reads a log tail, not a whole run: the end is where the failure is. */
const LOG_TAIL_CHARS = 20_000;
/** The CI bot comments the investigator gets beside the log, and how much of each: enough for a coverage or size table. */
const BOT_COMMENTS = 2;
const BOT_COMMENT_CHARS = 4_000;

export interface CiDeps {
  /** Host git: the machine repository's pins, the push, the stack helpers, the origin slug. */
  git: GitPort;
  /** Runs commands on the host (the default of `exec`). */
  process: Pick<ProcessPort, "exec">;
  github: GitHub;
  /** Renewed when the account changes: the watch does nothing more with what it read, and begins again. Absent, its own. */
  fence?: Fence;
  /** Runs the ci_watch pack with what the host fetched about the red run. */
  runPack: (context: StageContext, ci: CiContext) => Promise<StageResult>;
  /** The `owner/name` of a worktree; tests inject one. */
  slugOf?: (cwd: string) => Promise<string | null>;
  /** The commit before the worktree's HEAD, whose checks the new head should repeat; tests inject one. */
  parentRef?: (cwd: string) => Promise<string | null>;
  /** How long to wait for those checks to appear on the new head. */
  graceMs?: number;
  /** Runs git for the rebase and its push (default: the real one); tests inject a recorder. */
  exec?: GitExec;
  /** Rebases the worktree onto the default branch (default: `rebaseOntoDefault`); tests inject a fake. */
  rebase?: (exec: GitExec, worktreePath: string, repoPath: string) => Promise<RebaseResult>;
  /** Resolves a conflict the rebase could not (`mergeRound`: the addressing pack resolves the files, the project's checks prove the result, the merge is pushed). Absent, a conflict asks a person. */
  resolveConflicts?: (context: StageContext, input: MergeInput) => Promise<MergeOutcome>;
  /** The repository's own commands, read from the user's checkout (`readRepoCommands`): what a finding's `reproduce` is checked against. Absent, no command is stored. */
  reproduceCommands?: (repoPath: string) => Promise<string[]>;
  /** Runs ci_failure_class on a failing job and its log tail; null (or absent) leaves the class to the investigator, as before. Read at call time. */
  decide?: Decide | null;
  /** Where a fact that settles the class is written (`ci_failure_class`'s truth); absent, nothing is learned. */
  truth?: TruthSink;
  /** The last red this card's CI stage judged: its record and the failing job; a green after a Build fix confirms it was a real failure. */
  lastRed?: (taskId: string) => Promise<{ recordId: string; job: string } | null>;
  /** The repository's `verify.ci_flaky_reruns` and `verify.auto_rebase`, and its decision overrides; two re-runs and one rebase when absent. */
  policy?: (repoPath: string | null) => Promise<{ reruns: number; autoRebase: number; decisions?: Record<string, DecisionOverrides> }>;
  pollMs?: number;
  maxWaitMs?: number;
  sleep?: (ms: number) => Promise<void>;
}

/** A job behind an environment's protection rule stays `WAITING` until a person approves it in GitHub. It is not running, and no wait of the
 *  machine's ends it, so it is never waited for: the result names it. */
const AWAITING_APPROVAL = "WAITING";
const PENDING: ReadonlySet<string> = new Set([...PENDING_CHECK_STATES].filter((state) => state !== AWAITING_APPROVAL));
const FAILED = FAILED_CHECK_STATES;

const parentOf = (host: Pick<GitPort, "at">, exec: ProcessPort["exec"]) => async (cwd: string): Promise<string | null> => {
  const parent = await exec("git", [...HOST_GIT, ...host.at(cwd), "rev-parse", "--verify", "-q", "HEAD~1"]).catch(() => null);
  return parent && parent.code === 0 && parent.stdout.trim() ? parent.stdout.trim() : null;
};

/** The checks that ended red. */
export const failedChecks = (checks: Check[]): Check[] => checks.filter((c) => FAILED.has(String(c.state).toUpperCase()));
/** The workflow run a check belongs to, from its link. */
export const ciRunIdOf = (check: Check): string | undefined => /\/actions\/runs\/(\d+)/.exec(check.link ?? "")?.[1];

/** How long to wait for a re-run of these failed jobs: a long CI is not given the 15 minutes a short one is. */
export function rerunWaitMs(failed: readonly Check[]): number {
  const took = Math.max(0, ...failed.map((c) => (c.startedAt && c.completedAt ? Date.parse(c.completedAt) - Date.parse(c.startedAt) : 0)).filter(Number.isFinite));
  return Math.min(RERUN_WAIT_CEILING_MS, Math.max(RERUN_WAIT_FLOOR_MS, Math.round(took * 1.5) + 5 * MINUTE));
}

// biome-ignore lint/suspicious/noControlCharactersInRegex: the escape character is what is being removed.
const ANSI = /\u001b\[[0-9;?]*[A-Za-z]/g;
const STAMP = /^\d{4}-\d\d-\d\dT[\d:.]+Z\s?/;
/** The lines that name what failed: a failed test or its assertion, a quality gate that said no, a time limit, a type error. */
const SPECIFIC_FAILURE = /\bFAIL\s+\S+|\b(?:Assertion|Type|Reference|Range|Syntax)Error\b|timed out|\bdoes not meet\b.{0,80}\bthreshold|thresholds? not met|below (?:the )?minimum|is not defined|expected .+ to |error TS\d+/i;
/** The runner's own error line, then the word error anywhere: used, in that order, when nothing more specific is there. */
const RUNNER_ERROR = /##\[error\]/;
const GENERIC_FAILURE = /\bError\b/i;
/** The single most telling failing line of a log: one line, no colour, no timestamp, no token, capped. A specific line anywhere beats a generic one before it (a setup line that says `error`, the runner's `exited (1)`). Undefined when the log shows none. */
export function failingLineOf(text: string): string | undefined {
  let runner: string | undefined;
  let generic: string | undefined;
  for (const raw of text.replace(ANSI, "").split(/\r?\n|\r/)) {
    const line = raw.replace(STAMP, "").trim().replace(/\s+/g, " ");
    if (!line) continue;
    if (SPECIFIC_FAILURE.test(line)) return redact(line).slice(0, 200);
    if (runner === undefined && RUNNER_ERROR.test(line)) runner = redact(line).slice(0, 200);
    else if (generic === undefined && GENERIC_FAILURE.test(line)) generic = redact(line).slice(0, 200);
  }
  return runner ?? generic;
}

/** Whether a fetched log says anything: its job headers alone are not a log. */
const hasLog = (log: string): boolean => log.replace(/^==\s.+\s==$/gm, "").trim() !== "";

/** The bot comments to hand the investigator: those that mention a failed job (by its name, or the last part of a `workflow / job` name) first, then the newest of the others, `BOT_COMMENTS` in all. */
function postedBy<C extends { body: string; author: string | null }>(comments: C[], failed: Check[]): C[] {
  const bots = comments.filter((c) => c.author?.endsWith("[bot]"));
  const names = [...new Set(failed.flatMap((f) => [f.name, f.name.split(" / ").at(-1) ?? f.name]).map((n) => n.trim().toLowerCase()).filter((n) => n.length >= 3))];
  const mentions = (c: C) => names.some((n) => c.body.toLowerCase().includes(n));
  const relevant = bots.filter(mentions).slice(-BOT_COMMENTS);
  const rest = bots.filter((c) => !relevant.includes(c)).slice(-(BOT_COMMENTS - relevant.length));
  return [...relevant, ...rest];
}

/** What the ci_watch pack cannot fetch itself (the sandbox has no GitHub credential): the PR, every check, and the failed runs' log tail. */
export async function ciContextOf(github: GitHub, slug: string, branch: string, checks: Check[], failed: Check[]): Promise<CiContext> {
  const pr = await github.findPr(slug, branch).catch(() => null);
  const runIds = [...new Set(failed.map(ciRunIdOf).filter((id): id is string => Boolean(id)))];
  const logs: string[] = [];
  for (const id of runIds) {
    // A log that is empty or could not be fetched is asked for once more: GitHub often has it a moment later.
    let log = await github.failedRunLog(slug, id).catch((error: unknown) => error);
    if (typeof log !== "string" || !hasLog(log)) log = await github.failedRunLog(slug, id).catch((error: unknown) => error);
    logs.push(typeof log === "string" ? log : `(the log of run ${id} could not be read: ${messageOf(log)})`);
  }
  // Each failed job's log keeps its failing lines from anywhere in it, in an equal share of the room: a long job's FAIL is never cut so that a
  // later job's tail fits (DISC-53: the unit shard's failure was lost and only the summary job's "[ERROR] Test Suite failed" was handed on).
  const jobs = logs.join("\n").split(/^(?===\s.+\s==$)/m).filter((part) => part.trim() !== "");
  const share = Math.floor(LOG_TAIL_CHARS / 2 / Math.max(1, jobs.length));
  const joined = jobs.map((job) => {
    const [header = "", ...rest] = job.split("\n");
    const body = rest.join("\n");
    const kept = /^==\s.+\s==$/.test(header) ? `${header}\n${tailOf(body)}` : tailOf(job);
    return kept.length > share ? kept.slice(-share) : kept;
  }).join("\n");
  // What CI posted on the PR (a coverage table, a size report): a summary job's log often says only "see the PR comment" (a coverage threshold that
  // was not met), and the investigator has no GitHub access to read it. Bots only; a person's comment is review, not CI. The ones that mention a
  // failed job come first, whatever their age, then the newest of the rest.
  const posted = pr
    ? postedBy(await github.listPrComments(slug, pr.number).catch(() => []), failed)
        // A long comment keeps its start and its end: a summary often puts the table that failed last.
        .map((c) => `--- posted on the PR by ${c.author} ---\n${c.body.length > BOT_COMMENT_CHARS ? `${c.body.slice(0, BOT_COMMENT_CHARS / 2)}\n…\n${c.body.slice(-BOT_COMMENT_CHARS / 2)}` : c.body}`)
        .join("\n\n")
    : "";
  const tail = joined ? joined.slice(-(LOG_TAIL_CHARS - posted.length)) : "";
  const text = [posted, tail].filter(Boolean).join("\n\n--- the failed jobs' log ---\n");
  return {
    pr: pr ? { number: pr.number, url: pr.url } : null,
    checks: checks.map((c) => ({ name: c.name, state: c.state, url: c.link ?? null })),
    logs: text || null,
  };
}

/** The failed jobs' logs in `room` characters, each job its equal share from its end: one job's long tail never pushes out another's failure. */
export function eachJobShare(text: string, room: number): string {
  const jobs = text.split(/^(?===\s.+\s==$)/m).filter((part) => part.trim() !== "");
  if (jobs.length <= 1) return text.slice(-room);
  const share = Math.floor(room / jobs.length);
  return jobs.map((job) => (job.length > share ? job.slice(-share) : job)).join("\n");
}

const times = (n: number) => `${n} time${n === 1 ? "" : "s"}`;
const defaultSleep = (ms: number) => new Promise<void>((resolve) => setTimeout(resolve, ms));
const asRecord = (value: unknown): Record<string, unknown> | undefined =>
  value && typeof value === "object" ? (value as Record<string, unknown>) : undefined;

type Settled = { kind: "settled"; checks: Check[] } | { kind: "conflict"; checks: Check[] } | { kind: "timeout"; /** The checks as the last poll read them. */ checks: Check[] } | { kind: "aborted" } | { kind: "error"; error: string };

/** What a watch that was stopped had done already: the one that begins again does not do it twice. */
interface SoFar {
  /** The re-runs asked for, and the checks as they stood at the last: its answer is waited for. */
  reruns: number;
  before?: readonly Check[];
  rebased: boolean;
  /** The follow-up PR of a merged card is open. */
  followed: boolean;
}

export function ciWatchRunner(deps: CiDeps): StageRunner {
  const pollMs = deps.pollMs ?? 30_000;
  const maxWaitMs = deps.maxWaitMs ?? 45 * MINUTE;
  const sleep = deps.sleep ?? defaultSleep;
  const slugOf = deps.slugOf ?? deps.git.originSlugOf;
  const parentRef = deps.parentRef ?? parentOf(deps.git, deps.process.exec);
  const graceMs = deps.graceMs ?? NEW_RUN_GRACE_MS;
  const hostGit: GitExec = deps.exec ?? deps.process.exec;
  const fence = deps.fence ?? new Fence();

  /** The watch itself. `carried` collects the events of a follow-up PR it opened on the way, for the stage's final result. */
  const watch = async (context: StageContext, carried: NonNullable<StageResult["events"]>, tracked: TrackedPass, soFar: SoFar): Promise<StageResult> => {
    const github = tracked.guard(onePassOf(deps.github, tracked.pass));
    const run = tracked.git(hostGit);
    const runPack = tracked.call("runPack", deps.runPack);
    const resolveConflicts = deps.resolveConflicts ? tracked.call("resolveConflicts", deps.resolveConflicts) : undefined;
    const truth = deps.truth ? tracked.guard(deps.truth) : undefined;
    const { task, signal } = context;
    if (!task.branch || !task.worktreePath) {
      return { outcome: "fail", detail: { error: "no branch to watch; the implementer never ran for real" } };
    }
    const branch = task.branch;
    const origin = await slugOf(task.worktreePath);
    if (!origin) return { outcome: "fail", detail: { error: "the worktree's origin is not a GitHub repository" } };
    const slug: string = origin;
    // The card's own PR may have merged while the card was outside the ship watch: it shipped, and its checks are nobody's to watch.
    if (context.recordedPrs?.length && !soFar.followed) {
      // Commits the card made after that merge go to a new PR (`followUpAfterMerge`); once it is open, its checks are what this stage watches.
      let opened = false;
      const shipped = await alreadyMerged(github, slug, context.recordedPrs, () => github.defaultBranch(slug), {
        branch,
        followUp: async (merged) => {
          const followed = await followUpAfterMerge({ git: deps.git, exec: run, github: github, ...(resolveConflicts ? { resolveConflicts } : {}) }, context, slug, merged);
          if (followed?.outcome === "pass") {
            opened = true;
            soFar.followed = true;
            carried.push(...(followed.events ?? []));
          }
          return followed;
        },
      });
      if (shipped && !opened) return shipped;
    }
    // The default branch is GitHub's answer for the slug (as in Deliver), never the branch the user's checkout is on; the parent wins the files the card's plan does not touch.
    const rebase = deps.rebase ?? ((r: GitExec, worktree: string, repo: string) => deps.git.rebaseOntoDefault(r, worktree, repo, () => github.defaultBranch(slug).catch(() => null), parentWinsFor(context)));

    /** The check names the commit before HEAD had: after a fix is pushed, the new head must
     *  show them again before "nothing pending, nothing red" means anything. */
    let expected: Promise<string[]> | null = null;
    const expectedNames = () =>
      (expected ??= (async () => {
        const parent = await parentRef(task.worktreePath!).catch(() => null);
        if (!parent) return [];
        const before = await github.prChecks(slug, parent).catch(() => [] as Check[]);
        return [...new Set(before.map((c) => c.name))];
      })());
    let graceEnds = Date.now() + graceMs;

    /** Polls until nothing is pending. After a re-run, `before` (the checks as they stood when it was asked) must also be seen through: every
     *  check of it listed again, and none still red on its old link (the re-run's job has a new one), since GitHub first drops the re-run
     *  jobs from the list and may still show the old red for a moment; reading either as settled would call the re-run green, or red, unseen. */
    /** With `watchConflict`, every poll that finds checks still pending also asks whether the PR conflicts with its base: one that started to
     *  (the base moved while CI ran) stops the wait at once, since a green run on a branch that does not merge says nothing about the merge. */
    /** With `early`, the first wait of a watch (no `before`): a check that has failed ends it at once with the checks as read, however many others are still pending,
     *  so Build is not kept waiting for the slow jobs of a run that is already red. A wait after a re-run never does: the old red would read as a new failure. */
    async function settle(waitMs: number, before?: readonly Check[], watchConflict = false, early = false): Promise<Settled> {
      const deadline = Date.now() + waitMs;
      const wasRed = before ? failedOf([...before]) : [];
      let last: Check[] = [];
      for (;;) {
        if (signal.aborted) return { kind: "aborted" };
        let checks: Check[];
        try {
          checks = await github.prChecks(slug, branch);
          last = checks;
        } catch (error) {
          if (isFenced(error)) throw error;
          return { kind: "error", error: messageOf(error) };
        }
        if (early && !before && failedOf(checks).length > 0) return { kind: "settled", checks };
        if (!checks.some((c) => PENDING.has(String(c.state).toUpperCase()))) {
          const have = new Set(checks.map((c) => c.name));
          const missing = Date.now() < graceEnds && (await expectedNames()).some((name) => !have.has(name));
          const rerunUnseen = before
            ? before.some((b) => !have.has(b.name)) || failedOf(checks).some((c) => wasRed.some((b) => b.name === c.name && b.link === c.link))
            : false;
          if (!missing && !rerunUnseen) return { kind: "settled", checks };
        }
        if (watchConflict && (await conflicting())) return { kind: "conflict", checks };
        if (Date.now() >= deadline) return { kind: "timeout", checks: last };
        await sleep(pollMs);
      }
    }

    /** A wait that ended without an answer asks a person, with a suggestion: a failure with no finding would send Build back with nothing to fix. */
    /** `seen` is the list the wait last read: the gate shows it, never an earlier read (a list from before a re-run, or the commit before a push). */
    const unsettled = (reason: string, fault: "harness" | "environment", tried: string[], seen: Check[] = checks): StageResult => ({
      outcome: "escalated",
      detail: { step: "checks", verdict: "infra", reason, summary: reason, options: ["watch CI again: the jobs may have finished since"], fault, tried, escalation: "env_broken", checks: seen },
    });
    const stopped = (s: Settled, waitMs = maxWaitMs): StageResult | null =>
      s.kind === "aborted"
        ? { outcome: "fail", detail: { error: "aborted" } }
        : s.kind === "timeout"
          ? unsettled(`CI did not settle in ${Math.round(waitMs / MINUTE)}m`, "harness", [`watched the checks for ${Math.round(waitMs / MINUTE)} minutes`], s.checks)
          : s.kind === "error"
            ? unsettled(`the checks could not be read: ${s.error}`, "environment", ["asked GitHub for the checks"])
            : null;
    /** The failed checks, a cancelled one last: a fail-fast matrix cancels the sibling jobs of the one that failed, and the classifier is asked about the first. */
    const failedOf = (list: Check[]): Check[] => {
      const failed = failedChecks(list);
      return [...failed.filter((c) => String(c.state).toUpperCase() !== "CANCELLED"), ...failed.filter((c) => String(c.state).toUpperCase() === "CANCELLED")];
    };
    const runIdOf = ciRunIdOf;

    /** The rounds of re-runs that ended red: a failure that survived them is not intermittent, whatever the classifier or the investigator first thought. */
    let redRounds = 0;
    const gather = async (checks: Check[], failed: Check[]): Promise<CiContext> => {
      const context = await ciContextOf(github, slug, branch, checks, failed);
      return redRounds > 0 ? { ...context, reruns: { rounds: redRounds } } : context;
    };

    let checks: Check[] = [];

    // A conflict with the base: GitHub runs no CI on it. Rebase the branch once, push it back, watch again.
    const conflicting = async (): Promise<boolean> => {
      const pr = await github.findPr(slug, branch).catch(() => null);
      return pr ? (await github.prFacts(slug, pr.number).catch(() => null))?.mergeable === "CONFLICTING" : false;
    };
    const stuck = (reason: string): StageResult => ({
      outcome: "escalated",
      detail: {
        step: "conflict",
        verdict: "conflict_unresolvable",
        reason,
        options: ["rebase the branch by hand and approve", "merge the default branch into the branch and approve"],
        escalation: "other",
        checks,
      },
    });
    /** Tells the decision log what a later fact says the class should have been; never throws. */
    const teach = async (recordId: string | undefined, fact: CiFact): Promise<void> => {
      if (!recordId || !truth) return;
      const derived = ciClassTruth(fact);
      await truth.learned({ pack: "ci_failure_class", recordId, label: derived.label, kind: derived.kind, source: derived.source, taskId: task.id }).catch(() => {});
    };
    // A rerun or a rebase in this round: a green after one of them is not a Build fix's doing.
    let acted = soFar.reruns > 0;

    let rebased = soFar.rebased;
    /** The checks as they stand: `judge`'s own parameter shadows the variable a rebase refreshes. */
    const current = (): Check[] => checks;
    /**
     * A rebase that stopped on conflicts is answered with the merge round Deliver and the ship watch use (`mergeRound`): the base is merged on a
     * fresh clone, the addressing pack resolves the files, the project's checks prove it and it is pushed. The base is the parent's branch for a
     * stacked card, else GitHub's default branch. "merged" when it landed, its reason when it did not, null when it cannot run (no round wired, no PR, no tip).
     */
    const mergeInstead = async (): Promise<"merged" | { failed: string } | null> => {
      if (!resolveConflicts) return null;
      const pr = await github.findPr(slug, branch).catch(() => null);
      const baseName = (await deps.git.stackOf(task.worktreePath!)).branch ?? (await github.defaultBranch(slug).catch(() => null));
      if (!pr || !baseName || !isBranchName(baseName)) return null;
      const tip = (await run("git", [...HOST_GIT, ...deps.git.at(task.worktreePath!), "rev-parse", "--verify", `refs/remotes/origin/${baseName}^{commit}`])).stdout.trim();
      if (!/^[0-9a-f]{40,64}$/.test(tip)) return null;
      const merged = await resolveConflicts(context, { slug, number: pr.number, base: { sha: tip, name: baseName }, label: "ci", pack: null });
      return merged.ok ? "merged" : { failed: String(merged.result.detail?.reason ?? merged.result.detail?.error ?? "the merge did not land") };
    };
    /** Rebases the branch onto the default branch, pushes it back and watches the checks again: null when it went well, else the result to return. */
    const rebaseAndWatch = async (): Promise<StageResult | null> => {
      const repoPath = task.repoPath ?? task.worktreePath!;
      // The head the branch was pushed at: the lease for the forced push, and where the branch goes back to if that push fails.
      const before = await headSha(deps.git, run, task.worktreePath!);
      const result = await rebase(run, task.worktreePath!, repoPath);
      let landed = false;
      if (!result.ok) {
        const said = result.conflicts.length > 0 ? `the default branch moved and the rebase stops on: ${result.conflicts.join(", ")}` : `the branch conflicts with the default branch and could not be rebased: ${result.error}`;
        const merged = result.conflicts.length > 0 ? await mergeInstead() : null;
        if (!merged) return stuck(said);
        if (merged !== "merged") return stuck(`${said}; merging instead did not resolve it: ${merged.failed}`);
        landed = true;
      }
      // A merge the round landed is already pushed (never forced) and descends from the PR's head.
      const pushError = landed ? null : await pushBranch(deps.git, run, branch, task.worktreePath!, { force: true, ...(before ? { lease: before } : {}) });
      if (pushError) {
        // Left rewritten, the branch would be refused as a non-fast-forward by every later push.
        if (before) await restoreHead(deps.git, run, task.worktreePath!, before);
        return pushFailure(pushError);
      }
      rebased = true;
      soFar.rebased = true;
      // The rebased branch has checks of its own: no earlier re-run is waited for.
      delete soFar.before;
      graceEnds = Date.now() + graceMs;
      expected = null;
      // A conflict again while the rebased branch's CI runs ends the wait: the caller asks once more and a person decides.
      const again = await settle(maxWaitMs, undefined, true);
      const stoppedAfter = stopped(again);
      if (stoppedAfter) return stoppedAfter;
      checks = (again as { checks: Check[] }).checks;
      return null;
    };
    // A PR that conflicts with its base runs no CI on its merge: the conflict is answered first, never after waiting up to `maxWaitMs` for
    // checks that will not come (DISC-53 waited on CI, then found the conflict). A PR that merges is watched until its checks settle.
    let conflictedNow = await conflicting();
    if (!conflictedNow) {
      const first = await settle(maxWaitMs, soFar.before, true, true);
      const early = stopped(first);
      if (early) return early;
      checks = (first as { checks: Check[] }).checks;
      conflictedNow = first.kind === "conflict";
    }
    if (conflictedNow || (await conflicting())) {
      // Rebasing and force-pushing is the repository's to allow (`verify.auto_rebase`); off, a person does it.
      const allowed = deps.policy ? (await deps.policy(task.repoPath ?? null)).autoRebase >= 1 : true;
      if (!allowed) return stuck("the branch conflicts with the default branch and the repository does not allow an automatic rebase (verify.auto_rebase is 0)");
      const failedRebase = await rebaseAndWatch();
      if (failedRebase) return failedRebase;
      if (await conflicting()) return stuck("the branch still conflicts with the default branch after one rebase");
    }
    const outcome = await judge(checks);
    return rebased ? { ...outcome, detail: { ...outcome.detail, rebased: true } } : outcome;

    /** One piece of code for every path that re-runs the failed jobs (the classifier's flake and infra, the investigator's flake): up to `allowed`
     *  rounds, each waited for as long as the failed job took, the next round on whatever is red then. `checks` is left as the last round saw it. */
    type Rerun = { kind: "green"; rounds: number } | { kind: "red"; rounds: number } | { kind: "stopped"; result: StageResult } | { kind: "not_started"; error: string; rounds: number } | { kind: "none"; why: "no run" | "not allowed" };
    async function rerun(failed: Check[], allowed: number): Promise<Rerun> {
      let runId = failed.map(runIdOf).find(Boolean);
      // What an earlier beginning of this watch re-ran counts: a stop does not buy another.
      if (soFar.reruns > 0 && soFar.reruns >= allowed) return { kind: "red", rounds: soFar.reruns };
      if (allowed < 1) return { kind: "none", why: "not allowed" };
      if (!runId) return { kind: "none", why: "no run" };
      // GitHub re-runs failed jobs only once the whole workflow run has completed. The first wait stops at the first red check, so jobs may still be
      // pending: one full settle first, then the failed checks and the run are read again from what it found.
      if (checks.some((c) => PENDING.has(String(c.state).toUpperCase()))) {
        const done = await settle(maxWaitMs);
        const stoppedDone = stopped(done);
        if (stoppedDone) return { kind: "stopped", result: stoppedDone };
        checks = (done as { checks: Check[] }).checks;
        failed = failedOf(checks);
        // Nothing is red once the run is over (a check that was red and is no longer): there is nothing to re-run.
        if (failed.length === 0) return { kind: "green", rounds: soFar.reruns };
        runId = failed.map(runIdOf).find(Boolean);
        if (!runId) return { kind: "none", why: "no run" };
      }
      for (let round = soFar.reruns; round < allowed; round++) {
        acted = true;
        const before = checks;
        try {
          await github.rerunFailedJobs(slug, runId);
        } catch (error) {
          if (isFenced(error)) throw error;
          return { kind: "not_started", error: messageOf(error), rounds: round };
        }
        soFar.reruns = round + 1;
        soFar.before = before;
        const wait = rerunWaitMs(failedOf(before));
        // Only the checks of the run that was re-run have to show up again on new links: a check of another source (code scanning, a status) stays on
        // its old link whatever a re-run does, and waiting for it would hold the watch until its wait ran out.
        const next = await settle(wait, before.filter((c) => runIdOf(c) === runId));
        const stoppedNext = stopped(next, wait);
        if (stoppedNext) return { kind: "stopped", result: stoppedNext };
        checks = (next as { checks: Check[] }).checks;
        if (failedOf(checks).length === 0) return { kind: "green", rounds: round + 1 };
        runId = failedOf(checks).map(runIdOf).find(Boolean) ?? runId;
      }
      return { kind: "red", rounds: allowed };
    }
    async function judge(checks: Check[]): Promise<StageResult> {
      if (checks.length === 0) {
        return { outcome: "pass", detail: { step: "checks", checks, note: "no CI checks are configured on this PR" } };
      }
      let failed = failedOf(checks);
      if (failed.length === 0) {
        // Green after a Build fix: the red the last round named was a real failure, if it was the same job.
        const before = acted || rebased || !deps.lastRed ? null : await deps.lastRed(task.id).catch(() => null);
        if (before) await teach(before.recordId, "fixed");
        const waiting = checks.filter((c) => String(c.state).toUpperCase() === AWAITING_APPROVAL).map((c) => c.name);
        return { outcome: "pass", detail: { step: "checks", checks, ...(waiting.length > 0 ? { waiting, note: `not waited for, each waits for an approval in GitHub: ${waiting.join(", ")}` } : {}) } };
      }

      // Red: what kind of red is a typed decision on the failing job and its log; only a real failure asks the investigator for the fix.
      let ci = await gather(checks, failed);
      const settings = deps.policy ? await deps.policy(task.repoPath ?? null) : { reruns: DEFAULT_RERUNS, autoRebase: 1 };
      const decide = deps.decide ? tracked.call("decide", deps.decide) : null;
      const asked = decide && redRounds === 0
        ? await judgeCheck(decide, "ci_failure_class", { kind: "ci", ci: { job: safe(failed[0]?.name ?? "").slice(0, 200), log: eachJobShare(safe(ci.logs ?? ""), 4000) } }, task.repoPath ?? null, settings.decisions ?? {})
        : null;
      const choice = (asked?.answer?.class as { choice?: unknown } | undefined)?.choice;
      // `unclear` (the log tail shows no failure) is no class: kind stays null, so no re-run is spent and the investigator, who can read the whole run, is asked.
      const kind = asked && (asked.verdict === "proceed" || asked.verdict === "flag") && (choice === "real" || choice === "flake" || choice === "infra" || choice === "drift") ? choice : null;
      const classFacts = asked?.recordId ? { classRecord: asked.recordId, classJob: safe(failed[0]?.name ?? "").slice(0, 200) } : {};
      const person = (reason: string, escalation: "flaky_tests" | "env_broken" | "other", options: string[], extra: { fault: "base" | "environment" | "unknown"; tried: string[]; verdict?: "flake" | "infra" | "needs_debug" }): StageResult => {
        const failing = failingLineOf(ci.logs ?? "");
        return {
          outcome: "escalated",
          detail: { step: "checks", verdict: extra.verdict ?? (kind === "flake" ? "flake" : "infra"), class: kind, summary: reason, reason, options, checks, escalation, fault: extra.fault, ...(failing ? { failing } : {}), tried: extra.tried, ...classFacts },
        };
      };
      // An infrastructure failure (a registry's 504, a runner that died) is often gone a minute later: the failed jobs re-run, as a flake's do, and a
      // person is asked only when they stay red. Nothing is taught: a green re-run after an outage does not make the outage a flake.
      if (kind === "infra") {
        const infraEscalation = (why: string, tried: string[]) =>
          person(`the failure is in the CI infrastructure or its environment, not in the change${why}`, "env_broken", ["fix the runner or the service, then re-run CI and approve", "re-run the failed jobs by hand"], { fault: "environment", tried: ["the classifier read the failure as infrastructure", ...tried] });
        const again = await rerun(failed, settings.reruns);
        if (again.kind === "stopped") return again.result;
        if (again.kind === "green") return { outcome: "pass", detail: { step: "checks", verdict: "infra", class: "infra", checks, note: "infrastructure failure, re-run passed" } };
        if (again.kind === "not_started") return infraEscalation(`, and the re-run could not start: ${again.error}`, again.rounds > 0 ? [`re-ran the failed jobs ${times(again.rounds)}, still red`] : []);
        if (again.kind === "none") return infraEscalation("", []);
        // Still red after the re-run: not transient, so the class was likely wrong (a coverage threshold read as infra). The investigator reads the
        // job as for a real failure; it may still find the infrastructure at fault, and then a person decides with its reason.
        redRounds = again.rounds;
        failed = failedOf(checks);
        ci = await gather(checks, failed);
      }
      if (kind === "drift") {
        if (rebased || settings.autoRebase < 1) return person("the base branch moved under the change and the branch was not rebased automatically", "other", ["rebase the branch by hand and approve", "merge the default branch into the branch and approve"], { fault: "base", tried: [] });
        const failedRebase = await rebaseAndWatch();
        if (failedRebase) return failedRebase;
        acted = true;
        const after = await judge(current());
        // Green after nothing but the rebase: the base had moved.
        if (after.outcome === "pass") await teach(asked?.recordId, "rebased");
        return after;
      }
      /** A flake that no re-run cleared: a person is asked, never Build (it would have nothing to fix). The failing line, what was tried and what the machine suggests go with it. */
      const flakeStuck = (reason: string, fault: "base" | "unknown", tried: string[]): StageResult =>
        person(reason, "flaky_tests", ["re-run the failed jobs once more and watch CI again", "fix or quarantine the failing test where it lives (it is not in this change), then approve"], { fault, tried, verdict: "flake" });
      const rerunsFailed = (again: Rerun): string[] => ((again.kind === "red" || again.kind === "not_started") && again.rounds > 0 ? [`re-ran the failed jobs ${times(again.rounds)}, still red`] : []);
      if (kind === "flake") {
        const again = await rerun(failed, settings.reruns);
        if (again.kind === "stopped") return again.result;
        if (again.kind === "green") {
          await teach(asked?.recordId, "rerun_passed");
          return { outcome: "pass", detail: { step: "checks", verdict: "flake", class: "flake", checks, note: "flake, re-run passed" } };
        }
        if (again.kind === "red") {
          await teach(asked?.recordId, "rerun_red");
          // Red after the re-runs: not intermittent. The investigator reads it as a real failure, told it was re-run, and Build gets its fix.
          redRounds = again.rounds;
          return judge(current());
        }
        const tried = ["the classifier read the failure as a flake", ...rerunsFailed(again)];
        if (again.kind === "none") return flakeStuck(again.why === "no run" ? "a flaky failure, and no workflow run to re-run" : "a flaky failure, and the repository allows no re-run (verify.ci_flaky_reruns is 0)", "unknown", tried);
        if (again.kind === "not_started") return flakeStuck(`a flaky failure, and the re-run could not start: ${again.error}`, "unknown", tried);
        return flakeStuck("a flaky failure, and the re-run did not settle", "unknown", tried);
      }
      const pack = await runPack(context, ci);
      if (pack.outcome === "fail" || pack.outcome === "escalated") {
        return { ...pack, detail: { ...pack.detail, step: "triage", checks } };
      }
      const answer = asRecord(pack.detail?.answer);
      const verdict = String(answer?.verdict ?? "fixable");
      const summary = typeof answer?.summary === "string" ? answer.summary : String(pack.detail?.summary ?? "");
      const proposed = (Array.isArray(answer?.findings) ? answer.findings : pack.findings ?? []) as Array<Finding & { reproduce?: { command?: unknown; cwd?: unknown } }>;
      // A finding's `reproduce` is a command a model proposed: it is checked against the repository's own commands, and only the checked ones are kept (named
      // for the failing job). Build is handed the findings without it; what is stored here is what a later step may run as one more check of the card.
      const known = task.repoPath && deps.reproduceCommands ? await deps.reproduceCommands(task.repoPath).catch(() => null) : null;
      const reproduce: Array<{ name: string; command: string; cwd: string }> = [];
      const reproduceRejected: Array<{ command: string; why: string }> = [];
      const jobName = `ci: ${String(failed[0]?.name ?? "job").replace(/\s+/g, " ").slice(0, 80)}`;
      for (const f of proposed) {
        if (!f.reproduce) continue;
        const wanted = { command: String(f.reproduce.command ?? ""), cwd: String(f.reproduce.cwd ?? "") };
        const checked = known ? reproduceOf(wanted, known) : null;
        if (checked) {
          if (!reproduce.some((r) => r.command === checked.command && r.cwd === checked.cwd)) reproduce.push({ name: jobName, ...checked });
        } else if (known) reproduceRejected.push({ command: wanted.command.slice(0, 300), why: "not one of the repository's own commands, or it has shell syntax" });
      }
      const findings = proposed.map(({ reproduce: _unchecked, ...rest }) => rest) as Finding[];
      const base = { ...pack, run: pack.run };
      const fixable = (note?: string): StageResult => ({
        ...base,
        outcome: "fail",
        detail: { step: "checks", verdict: "fixable", summary, findings, checks, ...(kind ? { class: kind } : {}), ...classFacts, ...(note ? { note } : {}), ...(reproduce.length > 0 ? { reproduce } : {}), ...(reproduceRejected.length > 0 ? { reproduceRejected } : {}) },
        findings,
      });

      if (verdict === "green") return { ...base, outcome: "pass", detail: { step: "checks", verdict, summary, checks } };
      if (verdict === "infra" || verdict === "needs_debug" || verdict === "conflict_unresolvable") {
        // Nothing implementing can fix: a human decides, with the pack's reason in front of them.
        const reason = typeof answer?.reason === "string" && answer.reason ? answer.reason : summary;
        const options = Array.isArray(answer?.options) ? answer.options.filter((o): o is string => typeof o === "string") : [];
        return { ...base, outcome: "escalated", detail: { step: "checks", verdict, summary, reason, options, findings, checks }, findings };
      }
      if (verdict !== "flake") return fixable();

      // Flake: the failed jobs re-run as for the classifier's flake (`rerun`). A flake that stays red is no flake: the investigator is asked again,
      // told so, and what it finds goes to Build. A person is asked only when it finds nothing to fix.
      if (redRounds > 0) {
        const stayed = `the failure stayed red after ${redRounds} re-run${redRounds === 1 ? "" : "s"}, so it is not a flake`;
        if (findings.length > 0) return fixable(stayed);
        return person(`${stayed}, and the investigator found no fix${summary ? `: ${postable(summary, 200)}` : ""}`, "other", ["fix the failing tests or the change that broke them by hand, then approve", "re-run the failed jobs once more and watch CI again"], {
          fault: "unknown",
          tried: [`re-ran the failed jobs ${times(redRounds)}, still red`, `the investigator read the failure as a flake${summary ? `: ${postable(summary, 200)}` : ""}`],
          verdict: "needs_debug",
        });
      }
      const again = await rerun(failed, settings.reruns);
      if (again.kind === "stopped") return again.result;
      if (again.kind === "green") return { ...base, outcome: "pass", detail: { step: "checks", verdict, summary, checks, note: "flake, re-run passed" } };
      const said = `the investigator read the failure as a flake${summary ? `: ${postable(summary, 200)}` : ""}`;
      if (again.kind === "red") {
        redRounds = again.rounds;
        return judge(current());
      }
      const tried = [...rerunsFailed(again), said];
      if (again.kind === "none") return flakeStuck(again.why === "no run" ? "a flaky failure, and no workflow run to re-run" : "a flaky failure, and the repository allows no re-run (verify.ci_flaky_reruns is 0)", "base", tried);
      return flakeStuck(`a flaky failure, and the re-run could not start: ${again.error}`, "base", tried);
    }
  };

  return async (context) => {
    const carried: NonNullable<StageResult["events"]> = [];
    const soFar: SoFar = { reruns: 0, rebased: false, followed: false };
    const result = await (async (): Promise<StageResult> => {
      for (;;) {
        if (context.signal.aborted) return { outcome: "fail", detail: { error: "aborted" } };
        const tracked = new TrackedPass(fence.pass());
        try {
          const result = await watch(context, carried, tracked, soFar);
          // A refused call may have been read as "nothing there": what came of it is not believed, and the watch begins again.
          if (tracked.refused === 0) return result;
        } catch (error) {
          if (!isFenced(error)) throw error;
        }
        await sleep(pollMs);
      }
    })();
    return carried.length > 0 ? { ...result, events: [...(result.events ?? []), ...carried] } : result;
  };
}
