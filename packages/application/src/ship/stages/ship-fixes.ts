// The shipped PR's fixes in place: what the ship monitor's review loop does once a reviewer's change
// request (or a red CI) is worth a commit. The `addressing` pack runs on the task's own worktree, the
// project's checks run over the delta, and only a green fix is pushed (never forced), replied to and
// folded into the Evidence Pack. Every red resets the worktree to the head it started from.
// Reviewer text is data: it reaches a model inside `ThreadsContext`/`ShipContext` and nothing else,
// never a shell or git argument; what goes back to GitHub is the model's text, flattened.
import { recordIdOf } from "@application/agents/decision-truth.ts";
import {
  type CiContext,
  type DecisionOverrides,
  type EscalationReason,
  type EvidencePack,
  type Finding,
  PACKS,
  PrAddressAnswer,
  type ShipContext,
  type GateFault,
  type ThreadsContext,
  applyPolicy,
} from "@hardness/contracts";

import { type GitExec as GitExec, type GitPort, type RebaseResult } from "@application/shared/ports/git.ts";
import { HOST_GIT } from "@hardness/domain/shared";
import type { ThreadSettled } from "@application/review/stages/thread-settled.ts";
import type { ProcessPort } from "@application/shared/ports/process.ts";
import { refreshPackText } from "@hardness/domain/evidence";
import { affectedScenarios } from "@hardness/domain/ship";
import { type FixGuardResult, fixGuard } from "@hardness/domain/pipeline";
import { carriesSecret, postable } from "@hardness/domain/shared";
import { transientError } from "@hardness/domain/pipeline";
import type { PublishEvidence } from "@application/evidence/evidence-publish.ts";
import { type GitHub, messageOf } from "@application/shared/github.ts";
import type { StageContext, StageResult } from "@application/shared/ports.ts";
import { publishAndReady } from "@application/evidence/evidence-publish.ts";
import { touchesRenderedSurface } from "@hardness/domain/evidence";
import { notTheCards, pushBranch } from "./deliver.ts";
import { followUp } from "@application/review/stages/thread-followup.ts";
import { gatherPr } from "@application/review/stages/pr-review.ts";

export { REPLY_CAP, carriesSecret, postable } from "@hardness/domain/shared";
/** The longest the sentence a fix adds to the pack's summary may be. */
const SUMMARY_ADD_CAP = 200;
const SHA = /^[0-9a-f]{40,64}$/;

export const SECRET_REASON = "the drafted answer carried a secret-shaped token";

export type ShipDecisionPack = "event_class" | "comment_intent" | "fix_scope" | "evidence_valid" | "worth_learning";
export type ShipDecide = (pack: ShipDecisionPack, ship: ShipContext, repoPath: string | null) => Promise<Record<string, unknown>>;
export type LoopPack = "pr_reply" | "addressing" | "verifying" | "ci_watch";
/** What a sub-run is handed: the ship context for pr_reply; for the others the extra the pack reads. */
export type LoopExtra = ShipContext | { threads?: ThreadsContext; baseCommit?: string; /** verifying in a fix round: the run checks only this fix. */ fixDelta?: { base: string; request: string }; ci?: CiContext; /** false: no install before the run (`AgentExtra.install`). */ install?: false };

/** One check as it starts, for the card's activity line. */
export type CheckProgress = (step: { check: string; on: "change" | "base" | "also"; i: number; n: number }) => Promise<void>;

/** The longest the card's activity line may be. */
const ACTIVITY_CAP = 160;

/** The card's activity line (`stage.activity`): `say` sets it, `done` clears it once something was said. Every label is flattened and capped, as a post is. */
export function activityLine(context: StageContext): { say: (label: string) => Promise<void>; done: () => Promise<void> } {
  let said = false;
  const emit = async (label: string | null) => void (await context.emit?.("stage.activity", { label }).catch(() => {}));
  return {
    say: async (label) => {
      said = true;
      await emit(postable(label, ACTIVITY_CAP));
    },
    done: async () => {
      if (!said) return;
      said = false;
      await emit(null);
    },
  };
}

/** What the review loop needs beyond the monitor's own: the decisions, the packs and the project's checks. */
export interface ReviewLoop {
  /** Bound late, once PackRuns exists; null answers nothing (every decision then goes to a person). */
  decide: ShipDecide | null;
  runPack: (pack: LoopPack, context: StageContext, extra: LoopExtra) => Promise<StageResult>;
  /** The project's checks over what changed since `since` (a commit): a verifying run with no review pack. Absent, no fix is trusted.
   *  A red check is asked again on `base` (a commit the machine read; by default where the branch left the repository's), and red there too is noted in `redOnBase`;
   *  with a `base` given (a merge round), on `since` too, so a failure the branch already had is not the merge's. `progress` hears of each check as it starts:
   *  on the change, on `base`, or on `since` (`also`), the i-th of n. */
  checks?: (context: StageContext, since: string, base?: string, progress?: CheckProgress) => Promise<StageResult>;
  /** A fresh clone of the card's clone at the PR's head, where a fix is made; absent, the fix runs in the card's own folder. */
  fresh?: {
    make: (cardPath: string, branch: string, runId: string) => Promise<{ path: string; commit: string }>;
    bringBack: (cardPath: string, freshPath: string, branch: string, from: string) => Promise<{ ok: boolean; reason?: string }>;
    remove: (path: string) => Promise<void>;
    keep?: (path: string, taskId: string, runId: string) => Promise<void>;
    /** Keeps `sha` (a merge commit of the fresh clone) in the card's repository as `ref`, so a later round can start from it; false when it could not. */
    keepResolution?: (cardPath: string, freshPath: string, sha: string, ref: string) => Promise<boolean>;
    /** Brings `ref` from the card's repository into the fresh clone; the commit it names, or null when there is none. */
    takeResolution?: (cardPath: string, freshPath: string, ref: string) => Promise<string | null>;
  };
  /** Whether a thread is really fixed, asked before the machine resolves it (`thread-settled.ts`); absent, the fix pack's own word is taken. */
  settled?: ThreadSettled;
  /** Runs git (default: the real one); tests inject a recorder. */
  exec?: GitExec;
  /** Rebases the worktree onto the default branch (default: `rebaseOntoDefault`); tests inject a fake. */
  rebase?: (exec: GitExec, worktreePath: string, repoPath: string) => Promise<RebaseResult>;
}

/** The Evidence Pack's handles: `load` always; `save`, `publish` and `store` to re-stamp it after a fix. */
export interface EvidenceHandle {
  load: (taskId: string) => Promise<EvidencePack | null>;
  save?: (taskId: string, pack: EvidencePack) => Promise<void>;
  publish?: PublishEvidence;
  store?: { dirFor: (taskId: string, sha: string) => string };
}

export interface FixDeps {
  /** Host git: the machine repository's pins, the push, the branch's diff. */
  git: GitPort;
  /** Runs commands on the host (the default of `loop.exec`). */
  process: Pick<ProcessPort, "exec">;
  github: GitHub;
  loop: ReviewLoop;
  policies: { for: (repoPath: string | null) => Promise<{ decisions: Record<string, DecisionOverrides> }> };
  evidence: EvidenceHandle;
  /** Where the ship cursor lives: a re-publish compares the PR's section with the hash saved there. */
  stateDir?: string;
  /** The Build Report's tests (scenario and file), for the scenarios a fix's changed test files point to. Optional: without it only the reader's named scenarios count. */
  /** The branch's size and files now, for the pack's text; default: host git through the machine repo's `at()`. */
  branchDiff?: (worktreePath: string, repoPath: string | null) => Promise<{ added: number; removed: number; files: string[] } | null>;
  buildTests?: (taskId: string) => Promise<Array<{ scenario: string; file?: string | null }>>;
}

const defaultBranchDiff = (host: Pick<GitPort, "branchDiffStat" | "changedPaths">) => async (wt: string, repoPath: string | null) => {
  if (!repoPath) return null;
  const [stat, files] = await Promise.all([host.branchDiffStat(wt, repoPath), host.changedPaths(wt, repoPath)]);
  return stat && files ? { ...stat, files } : null;
};

const KEY: Record<ShipDecisionPack, string> = { event_class: "event", comment_intent: "intent", fix_scope: "scope", evidence_valid: "validity", worth_learning: "worth" };

/** What a ship decision came to: its choice (and the record of the answer), or why it did not: `broken` when the pack did not run, else `leaned` is what an unsure pack still chose (absent when it gave no choice). */
export type Judged = { ok: true; choice: string; recordId?: string } | { ok: false; reason: string; broken?: true; leaned?: { choice: string; recordId?: string } };

/** Asks a ship decision and applies its policy and the repo's overrides; never throws. A failed or unsure answer is `ok: false` with why, and what an unsure one leaned to. */
export async function judgeShip(
  deps: { loop: Pick<ReviewLoop, "decide">; policies: Pick<FixDeps["policies"], "for"> },
  pack: ShipDecisionPack,
  ship: ShipContext,
  repoPath: string | null,
): Promise<Judged> {
  const decide = deps.loop.decide;
  if (!decide) return { ok: false, reason: `no model is available for ${pack}` };
  try {
    const answer = await decide(pack, ship, repoPath);
    const overrides = (await deps.policies.for(repoPath)).decisions[pack];
    const overall = applyPolicy(PACKS[pack], answer, overrides).overall;
    const choice = (answer[KEY[pack]] as { choice?: unknown } | undefined)?.choice;
    const recordId = recordIdOf(answer);
    if ((overall === "proceed" || overall === "flag") && typeof choice === "string") return { ok: true, choice, ...(recordId ? { recordId } : {}) };
    return { ok: false, reason: `${pack} was not sure enough (${overall})`, ...(typeof choice === "string" ? { leaned: { choice, ...(recordId ? { recordId } : {}) } } : {}) };
  } catch (error) {
    // The pack did not run (the sandbox, its image, the network): nothing was decided, which is not the same as a decision that was not sure.
    return { ok: false, reason: `${pack} failed: ${messageOf(error)}`, broken: true };
  }
}

/** Whose problem a stop of a typed escalation usually is, when the stop does not say. */
const FAULT_OF: Partial<Record<EscalationReason, GateFault>> = { head_moved: "change", plan_wrong: "change", env_broken: "environment", merge_conflict: "base" };

/** A stop of the watch. `options` is empty unless the machine has something to do (the first entry is its suggestion), and then the reason says why only a person can help; `fault` says whose problem it is. */
export const escalated = (reason: string, escalation: EscalationReason = "other", extra: Record<string, unknown> = {}): StageResult => ({
  outcome: "escalated",
  detail: { escalation, reason, options: [], ...(FAULT_OF[escalation] ? { fault: FAULT_OF[escalation] } : {}), ...extra },
});

/** A failure that says nothing about the item being handled: GitHub or the network failed for a moment (a 5xx, a rate limit, a closed connection, a timeout). */
const NOT_ABOUT_THE_ITEM = /\((?:408|429|5\d\d)\)|ECONNRESET|ECONNREFUSED|ETIMEDOUT|EAI_AGAIN|ENOTFOUND|EPIPE|UND_ERR|socket hang up|fetch failed|rate limit|abuse detection|timed? ?out|network|Bad Gateway|Service Unavailable|Gateway Time-?out/i;

/** Whether a thrown error is one a later poll may not meet again, with no word about the item: then the item is not consumed. */
export function transientThrow(error: unknown): boolean {
  const message = messageOf(error);
  return NOT_ABOUT_THE_ITEM.test(message) || transientError(message) !== null;
}

/** The stop when it is not known who the machine is on GitHub (an account's token refused, say): a comment of its own could be taken for a person's, so none is read. */
export function selfUnknownStop(why: string, about: string): StageResult {
  const message = postable(why, 300);
  return escalated(`who the machine's GitHub accounts are cannot be read, so no review comment is: ${message}`, "env_broken", {
    envBroken: true,
    fault: "environment",
    step: "github",
    watchRetry: true,
    about,
    failing: message.slice(0, 200),
    options: ["replace or delete the GitHub account that fails in the settings, then run the watch again: what was not read is read again"],
  });
}

/** The stop when a push failed: as the environment's when it was not the card's (no credential, no account chosen, a repository that moved), else the card's. */
export const pushStop = (error: string): StageResult => (notTheCards(error) ? escalated(error, "env_broken", { envBroken: true }) : escalated(error));

/** The stop when a call about the PR failed for a moment: the environment's, the item left unread, run the watch again. */
export function transientStop(error: unknown, about: string): StageResult {
  const message = postable(messageOf(error), 300);
  return escalated(`a call about the PR failed for a moment, so nothing was decided about it: ${message}`, "env_broken", {
    envBroken: true,
    fault: "environment",
    step: "github",
    watchRetry: true,
    about,
    failing: message.slice(0, 200),
    options: ["run the watch again: what was not read is read again"],
  });
}

/** A sandbox image that is not on the Docker host: waiting does not bring it back. */
const NO_IMAGE = /Unable to find image|No such image|pull access denied/i;

/**
 * The stop when a decision pack could not run at all: the environment's, with what to do about it, never "this needs a person's judgment".
 * `about` names what was being decided. A missing sandbox image is left to a person (step `runtime`); anything else may be run again.
 */
export function packBroken(reason: string, about: string): StageResult {
  const noImage = NO_IMAGE.test(reason);
  const failing = reason.split("\n").map((line) => line.trim()).find((line) => line !== "");
  return escalated(`a decision about the PR could not be made because its pack did not run: ${postable(reason, 300)}`, "env_broken", {
    envBroken: true,
    fault: "environment",
    step: noImage ? "runtime" : "pack",
    watchRetry: true,
    about,
    ...(failing ? { failing: failing.slice(0, 200) } : {}),
    options: [noImage ? "rebuild the stage images (`make up`), then approve: what was not read is read again" : "run the watch again: what was not read is read again"],
  });
}

/** A sub-run's context: a derived run id, nothing that ties it to the stage's own container or engine. */
export const subContext = (context: StageContext, suffix: string): StageContext => ({ ...context, runId: `${context.runId}-${suffix}`, started: undefined, resume: undefined, engine: undefined });

/** Resets the worktree to a commit the machine itself read (never a name from anywhere else). */
export async function resetTo(host: Pick<GitPort, "at">, run: GitExec, worktreePath: string, ref: string): Promise<void> {
  if (!SHA.test(ref)) return;
  await run("git", [...HOST_GIT, ...host.at(worktreePath), "reset", "--hard", "--quiet", ref]);
  await run("git", [...HOST_GIT, ...host.at(worktreePath), "clean", "-fd", "--quiet"]);
}

/**
 * What the fix changed, read by the host from git and checked by the guard. Fails closed: a diff git cannot give is a refusal.
 */
export async function guardFix(host: Pick<GitPort, "at">, run: GitExec, work: string, before: string, after: string, input: { scope: "in_place" | "re_verify_partial"; prFiles: string[]; requests?: number }): Promise<FixGuardResult> {
  // No rename detection, NUL-separated: a moved file shows both its names (as a deletion and an addition), and no name is quoted or cut at a newline.
  const names = await run("git", [...HOST_GIT, ...host.at(work), "diff", "--no-renames", "-z", "--name-only", before, after]);
  const numstat = await run("git", [...HOST_GIT, ...host.at(work), "diff", "--no-renames", "-z", "--numstat", before, after]);
  if (names.code !== 0 || numstat.code !== 0) return { ok: false, paths: [], reason: "the fix's diff could not be read" };
  let added = 0;
  let removed = 0;
  const binary: string[] = [];
  for (const record of numstat.stdout.split("\0")) {
    const [a, r, ...path] = record.split("\t");
    if (a === "-" && r === "-") binary.push(path.join("\t"));
    added += Number(a) || 0;
    removed += Number(r) || 0;
  }
  return fixGuard({ scope: input.scope, changed: names.stdout.split("\0").filter(Boolean), prFiles: input.prFiles, added, removed, binary, ...(input.requests ? { requests: input.requests } : {}) });
}

/**
 * Shows the card's branch in the user's repository once a round pushed it. A round that ran on a fresh clone shows nothing from there
 * (`isFreshWorkspace`): only what came back to the card and was pushed is shown. A refusal is a note on the card, never a failure.
 */
export async function showPushed(host: Pick<GitPort, "publishBranch">, context: StageContext, repoPath: string | null, cardPath: string, branch: string): Promise<void> {
  if (!repoPath) return;
  const shown = await host.publishBranch(repoPath, cardPath, branch);
  if (!shown.ok) await context.note?.(shown.note).catch(() => {});
}

export async function headOfWorktree(host: Pick<GitPort, "at">, run: GitExec, worktreePath: string): Promise<string | null> {
  const out = await run("git", [...HOST_GIT, ...host.at(worktreePath), "rev-parse", "HEAD"]);
  const sha = out.code === 0 ? out.stdout.trim() : "";
  return SHA.test(sha) ? sha : null;
}

/**
 * Whether the PR's head on GitHub is the card's own: its head, or a commit already in its history, when the card committed after its last push. Only a
 * head the card does not hold is somebody else's push (DISCOVER-306: the card's own push from hours before read as "someone pushed to the PR").
 */
export async function prHeadIsOurs(host: Pick<GitPort, "at">, run: GitExec, worktreePath: string, remote: string, head: string): Promise<boolean> {
  if (remote === head) return true;
  return (await run("git", [...HOST_GIT, ...host.at(worktreePath), "merge-base", "--is-ancestor", remote, head])).code === 0;
}

/** The pack after a change at `sha`: stamped with it, the sentence appended, saved and published (section and comment) through `publishAndReady`, the one publisher: the pack check, the head check, the media gate and the record of a person's edit hold here too. */
export async function restampPack(
  deps: Pick<FixDeps, "github" | "evidence" | "stateDir">,
  taskId: string,
  slug: string,
  number: number,
  pack: EvidencePack,
  sha: string,
  sentence: string | null,
  extra: { repoPath?: string | null; emit?: StageContext["emit"] } = {},
): Promise<{ ok: true } | { ok: false; reason: string }> {
  const { save, publish, store } = deps.evidence;
  if (!save || !publish || !store) return { ok: false, reason: "the Evidence Pack cannot be re-published from here" };
  const next: EvidencePack = { ...pack, commitSha: sha, ...(sentence ? { summary: `${pack.summary} ${sentence}` } : {}) };
  try {
    const done = await publishAndReady({ github: deps.github, publish, save, localDir: (id) => store.dirFor(id, pack.commitSha), ...(deps.stateDir ? { stateDir: deps.stateDir } : {}) }, { task: { id: taskId, repoPath: extra.repoPath ?? null }, slug, number, headSha: sha, draft: false, pack: next, approved: false });
    if (!done.published) return { ok: false, reason: done.reason };
    if (done.edited) await extra.emit?.("evidence.edited", { ...done.edited }).catch(() => {});
    return { ok: true };
  } catch (error) {
    return { ok: false, reason: `re-publishing the Evidence Pack failed: ${messageOf(error)}` };
  }
}

export interface FixInput {
  slug: string;
  number: number;
  /** What the fix answers: a review's threads, or one synthetic thread carrying a red CI's findings. */
  threads: ThreadsContext["threads"];
  /** The thread ids a reply may be posted to (default: every thread of the round): a top-level comment or a review's summary has no thread to reply in. */
  replyable?: string[];
  scope: "in_place" | "re_verify_partial";
  /** One line for the pack's summary and the evidence_valid decision. */
  threadSummary: string;
  /** Names the sub-runs (`address-<label>`). */
  label: string;
  /** Post the answer's replies (a review's threads) and resolve the ones it marks; false for a CI fix, which has no thread. */
  postReplies: boolean;
  pack: EvidencePack | null;
  /** The scenario ids the reader named (`s1`, `s2`, ... by position in the pack); unknown ones are dropped. */
  named?: string[];
}

export type FixOutcome =
  | { ok: true; head: string; changed: boolean; textNote?: string; affected?: Array<{ id: string; text: string; result: string }>; replied: number; resolved: number; repliedTo: string[]; resolvedTo: string[]; summary: string; /** The reply the pack wrote to a comment on the PR as a whole (it has no thread): the watch posts it as a comment. */ conversationReply?: string; note?: string }
  | { ok: false; result: StageResult; checksFailed?: boolean; /** The evidence_valid record and the pack's scenario results, when the answer sent Evidence to run again. */ validity?: { recordId: string; before: Record<string, string> } };

const reasonOf = (result: StageResult): string => {
  const d = result.detail ?? {};
  const text = d.error ?? d.reason ?? d.summary;
  return typeof text === "string" && text ? postable(text, 400) : result.outcome;
};

/** The line of an install's or a tool's output that says what went wrong: the first that names an error, else the last. */
const tellingLine = (tail: string): string | undefined => {
  const lines = tail.split("\n").map((line) => line.trim()).filter(Boolean);
  return lines.find((line) => /\berr(or)?\b|\bE[A-Z]{4,}\b|failed|denied|not found|timed? ?out/i.test(line)) ?? lines.at(-1);
};

/**
 * The stop when a fix round's pack never ran because its environment broke: it keeps what the environment said (the step, the tool, the log's tail),
 * names the failing line, and says no fix was attempted (`noFix`), so the watch gives the round back and leaves the review unread. `watchRetry`
 * lets the machine run the watch again when waiting can fix it (see `gate-auto.ts`). Null when the pack ran.
 */
function notAttempted(result: StageResult): StageResult | null {
  const d = result.detail ?? {};
  if (d.envBroken !== true && d.escalation !== "env_broken") return null;
  const failing = typeof d.logTail === "string" ? tellingLine(d.logTail) : undefined;
  const own = Array.isArray(d.options) ? d.options.filter((o): o is string => typeof o === "string" && o !== "") : [];
  return {
    outcome: "escalated",
    detail: {
      ...d,
      escalation: "env_broken",
      envBroken: true,
      fault: "environment",
      noFix: true,
      watchRetry: true,
      reason: `the fix was not attempted: ${reasonOf(result)}`,
      ...(failing ? { failing: postable(failing, 200) } : {}),
      options: own.length > 0 ? own : ["run the watch again: the review is read and the fix is tried again"],
    },
  };
}

/**
 * The stop when the fix pack used up its turns or its time before it answered: nothing was pushed, so nothing was fixed (`noFix`: the watch gives the
 * round back and leaves the review unread). Its limits grow with the requests of a round (`limitsFor`), so this says they were still too small. Null otherwise.
 */
function outOfLimits(result: StageResult): StageResult | null {
  const why = reasonOf(result);
  const what = /maximum number of turns|max(imum)? turns/i.test(why) ? "turns" : /timed? ?out|time limit/i.test(why) ? "time" : null;
  if (!what) return null;
  return escalated(`the fix ran out of its ${what} before it answered, and nothing was pushed: ${why}`, "other", {
    noFix: true,
    fault: "harness",
    options: ["raise the addressing pack's limits in luna.yaml (`limits.addressing`), then approve: the review is read and fixed again"],
  });
}

/** The replies with `resolve` kept only where the code shows the thread is fixed: one the judge does not confirm is answered and left open. */
async function confirmResolved<R extends { threadId: string; body: string; resolve: boolean }>(deps: FixDeps, input: FixInput, replies: R[], worktree: string, repoPath: string | null): Promise<R[]> {
  const { settled } = deps.loop;
  if (!settled || !replies.some((r) => r.resolve)) return replies;
  const me = await deps.github.viewer(input.slug).then((v) => v.login, () => "");
  return Promise.all(
    replies.map(async (r) => {
      const thread = input.threads.find((t) => t.id === r.threadId);
      return r.resolve && !(thread && (await settled({ worktree, repoPath, thread, reply: r.body, me }).catch(() => false))) ? { ...r, resolve: false } : r;
    }),
  );
}

/** One fix round on the task's worktree. A red anywhere resets to the head it started from and escalates with why. */
export async function fixRound(deps: FixDeps, context: StageContext, input: FixInput): Promise<FixOutcome> {
  const { task } = context;
  const wt = task.worktreePath;
  const branch = task.branch;
  if (!wt || !branch) return { ok: false, result: escalated("the task has no worktree to fix in", "other", { fault: "harness" }) };
  const run = deps.loop.exec ?? deps.process.exec;
  const before = await headOfWorktree(deps.git, run, wt);
  if (!before) return { ok: false, result: escalated("the worktree's head could not be read") };
  const remote = await deps.github.prHeadSha(input.slug, input.number).catch(() => null);
  if (remote && !(await prHeadIsOurs(deps.git, run, wt, remote, before))) return { ok: false, result: escalated(`someone pushed to the PR (${remote.slice(0, 7)}); the fix would start from an old head`, "head_moved", { options: ["run the watch again: the review is read again at the PR's new head"] }) };
  // The fix is made on a fresh clone at the head the PR has, never in the folder Build or an earlier fix used.
  const fresh = deps.loop.fresh ? await deps.loop.fresh.make(wt, branch, `${context.runId}-fix-${input.label}`) : null;
  const work = fresh?.path ?? wt;
  const ctxWork: StageContext = fresh ? { ...context, task: { ...task, worktreePath: fresh.path } } : context;
  const finish = async (): Promise<void> => {
    if (fresh) await deps.loop.fresh!.remove(fresh.path);
  };
  const stop = async (result: StageResult): Promise<FixOutcome> => {
    // The fresh clone is kept as it is after an escalation (the machine runs no git in it again until the stamp is checked); the rest resets.
    if (fresh) await deps.loop.fresh!.keep?.(fresh.path, task.id, context.runId);
    else await resetTo(deps.git, run, work, before).catch(() => {});
    return { ok: false, result };
  };

  let pr;
  try {
    pr = await gatherPr(deps.github, input.slug, input.number);
  } catch (error) {
    if (transientThrow(error)) return { ok: false, result: transientStop(error, "the PR") };
    return { ok: false, result: escalated(`the PR could not be read: ${postable(messageOf(error), 300)}`, "other", { fault: "environment", options: ["run the watch again: the PR is read again"] }) };
  }
  const addressed = await deps.loop.runPack("addressing", subContext(ctxWork, `address-${input.label}`), { threads: { pr, threads: input.threads } });
  // A pack that never ran because its environment broke (an install, the sandbox) attempted no fix: that is the environment's stop, with what it said.
  if (addressed.outcome !== "pass") return stop(notAttempted(addressed) ?? outOfLimits(addressed) ?? escalated(`the fix could not be made: ${reasonOf(addressed)}`));
  const parsed = PrAddressAnswer.safeParse(addressed.detail?.answer);
  if (!parsed.success) return stop(escalated("the addressing pack gave no usable answer"));
  const answer = parsed.data;
  if (answer.kind === "escalated") return stop(escalated(postable(answer.reason || answer.summary || "the addressing pack asked for a person", 400), answer.escalation ?? "other"));

  const after = await headOfWorktree(deps.git, run, work);
  if (!after) return stop(escalated("the worktree's head could not be read after the fix"));
  // A reply or summary that needed redacting is not posted, pushed or published: a person answers.
  if (carriesSecret(answer.summary) || answer.replies.some((r) => carriesSecret(r.body))) return stop(escalated(SECRET_REASON));
  const known = new Set(input.replyable ?? input.threads.map((t) => t.id));
  const replies = input.postReplies
    ? answer.replies.filter((r) => known.has(r.threadId)).map((r) => ({ threadId: r.threadId, body: postable(r.body), resolve: r.resolve })).filter((r) => r.body)
    : [];
  // A comment on the PR as a whole has no thread to reply in: the reply the pack wrote for it is posted as a comment.
  const wholePr = new Set(input.threads.map((t) => t.id).filter((id) => !known.has(id)));
  const conversationReply = answer.replies.filter((r) => wholePr.has(r.threadId)).map((r) => postable(r.body)).filter(Boolean).join("\n\n");

  if (after !== before) {
    // The guard runs on what was committed, before any check: only the PR's own files and test files, no control-plane path, within the size of the scope.
    const prFiles = (await deps.github.prFiles(input.slug, input.number).catch(() => [])).flatMap((f) => (f.previousPath ? [f.path, f.previousPath] : [f.path]));
    const guarded = await guardFix(deps.git, run, work, before, after, { scope: input.scope, prFiles, requests: input.threads.length });
    if (!guarded.ok) return stop(escalated(`${postable(guarded.reason, 400)}; nothing was pushed`, "other", { paths: guarded.paths.slice(0, 10) }));
  }

  if (after === before) {
    // Nothing committed: an explanation is all there is. A CI fix with no change is no fix.
    if (!input.postReplies) return stop(escalated("the addressing pack made no change for the failing check"));
    await resetTo(deps.git, run, work, before).catch(() => {});
    await finish();
    const checked = await confirmResolved(deps, input, replies, wt, task.repoPath ?? null);
    const posted = await followUp(deps.github, input.slug, checked);
    return { ok: true, head: before, changed: false, replied: posted.replied, resolved: posted.resolved, repliedTo: replies.map((r) => r.threadId), resolvedTo: checked.filter((r) => r.resolve).map((r) => r.threadId), summary: answer.summary, ...(conversationReply ? { conversationReply } : {}), ...(posted.ok ? {} : { note: posted.error }) };
  }

  // The checks run on exactly what will be pushed: the committed head, with whatever the pack left uncommitted gone.
  await resetTo(deps.git, run, work, after);
  const checked = deps.loop.checks ? await deps.loop.checks(subContext(ctxWork, `checks-${input.label}`), before) : null;
  if (!checked) return stop(escalated("no checks runner is wired to prove the fix", "other", { fault: "harness" }));
  if (checked.outcome !== "pass") {
    // `checksFailed` is a fact the caller may teach fix_scope with: the fix was not as local as it was judged.
    const stopped = await stop(escalated(`the checks failed after the fix: ${reasonOf(checked)}`, "other", { fault: "change", failing: reasonOf(checked).slice(0, 200), findings: (checked.detail?.findings as Finding[] | undefined) ?? checked.findings ?? [] }));
    return stopped.ok ? stopped : { ...stopped, checksFailed: true };
  }
  let reviewedFindings: unknown[] | undefined;
  if (input.scope === "re_verify_partial") {
    const reviewed = await deps.loop.runPack("verifying", subContext(ctxWork, `verify-${input.label}`), { baseCommit: before, fixDelta: { base: before, request: input.threadSummary.slice(0, 500) } });
    if (reviewed.outcome !== "pass") {
      // A reviewer that gave no usable answer found nothing: its run broke, and the watch reads the fix again.
      if (reviewed.detail?.runFailed === true) return stop(packBroken(String(reviewed.detail.error ?? reasonOf(reviewed)), "the review of the fix"));
      return stop(escalated(`the review of the fix found a problem: ${reasonOf(reviewed)}`, "other", { findings: (reviewed.detail?.findings as Finding[] | undefined) ?? reviewed.findings ?? [] }));
    }
    reviewedFindings = (reviewed.detail?.findings as unknown[] | undefined) ?? reviewed.findings ?? [];
  }

  // The push is of what was checked: the head must still be the one the checks ran on, a descendant of the one we started from, with the PR's head where it was.
  const now = await headOfWorktree(deps.git, run, work);
  const descends = (await run("git", [...HOST_GIT, ...deps.git.at(work), "merge-base", "--is-ancestor", before, now ?? ""])).code === 0;
  if (now !== after || !descends) return stop(escalated("the branch changed while the fix was being checked; nothing was pushed"));
  // The push is of the branch's ref: it must be the checked commit, and HEAD must be that branch (refs are writable in the pack's container).
  const onBranch = await run("git", [...HOST_GIT, ...deps.git.at(work), "symbolic-ref", "-q", "HEAD"]);
  const tip = await run("git", [...HOST_GIT, ...deps.git.at(work), "rev-parse", `refs/heads/${branch}`]);
  if (onBranch.stdout.trim() !== `refs/heads/${branch}` || tip.stdout.trim() !== after) return stop(escalated("the branch ref is not the checked commit; nothing was pushed"));
  const remoteNow = await deps.github.prHeadSha(input.slug, input.number).catch(() => null);
  if (remoteNow && remoteNow !== remote && !(await prHeadIsOurs(deps.git, run, wt, remoteNow, before))) return stop(escalated(`someone pushed to the PR (${remoteNow.slice(0, 7)}) while the fix was checked; nothing was pushed`, "head_moved", { options: ["run the watch again: the review is read again at the PR's new head"] }));
  if (fresh) {
    const back = await deps.loop.fresh!.bringBack(wt, fresh.path, branch, before);
    if (!back.ok) return stop(escalated(`what the fix committed could not be brought back to the card: ${postable(back.reason ?? "unknown", 300)}; nothing was pushed`));
  }
  const pushError = await pushBranch(deps.git, run, branch, wt);
  if (pushError) return stop(pushStop(pushError));
  await showPushed(deps.git, context, task.repoPath ?? null, wt, branch);
  await finish();

  // From here the commit is on the PR: no reset, whatever else goes wrong.
  const confirmed = await confirmResolved(deps, input, replies, wt, task.repoPath ?? null);
  const posted = replies.length > 0 ? await followUp(deps.github, input.slug, confirmed) : { ok: true as const, replied: 0, resolved: 0, skipped: [] as string[] };
  const out = { ok: true as const, head: after, changed: true, replied: posted.replied, resolved: posted.resolved, repliedTo: replies.map((r) => r.threadId), resolvedTo: confirmed.filter((r) => r.resolve).map((r) => r.threadId), summary: answer.summary, ...(conversationReply ? { conversationReply } : {}), ...(posted.ok ? {} : { note: posted.error }) };

  const pack = input.pack;
  if (!pack) return out;
  const names = await run("git", [...HOST_GIT, ...deps.git.at(wt), "diff", "--no-renames", "-z", "--name-only", before, after]);
  const stat = await run("git", [...HOST_GIT, ...deps.git.at(wt), "diff", "--stat", "--no-color", before, after]);
  const changedNames = names.stdout.split("\0").filter(Boolean).slice(0, 200);
  const knownScenarios = pack.scenarios.map((s, i) => ({ id: `s${i + 1}`, text: s.text, result: s.result }));
  const tests = ((await deps.buildTests?.(task.id).catch(() => [])) ?? []).map((t) => ({ scenario: knownScenarios.find((k) => k.id === t.scenario || k.text === t.scenario)?.id ?? t.scenario, file: t.file }));
  const affected = affectedScenarios({ named: input.named ?? [], changed: changedNames, tests, known: knownScenarios });
  const ship: ShipContext = {
    kind: "fix",
    fix: {
      changed: changedNames,
      ...(affected.length > 0 ? { affected } : {}),
      diffSummary: stat.stdout.slice(0, 4000),
      scenarios: pack.scenarios.map((s) => ({ text: s.text, result: s.result })),
      threadSummary: input.threadSummary.slice(0, 500),
      pack: { summary: pack.summary.slice(0, 2000), howToVerify: pack.howToVerify.slice(0, 2000), findings: pack.findings.slice(0, 30).map((f) => f.slice(0, 300)) },
    },
  };
  const valid = await judgeShip(deps, "evidence_valid", ship, task.repoPath);
  // Unsure whether the pack is still true: Evidence runs again, the safe side.
  if (!valid.ok) return { ok: false, result: escalated(`the fix is pushed (${after.slice(0, 7)}); ${valid.reason}, so Evidence runs again`, "head_moved") };
  let choice = valid.choice;
  let textNote: string | undefined;
  if (choice === "refresh_media") {
    // Honoured only when a scenario may have changed or a rendered surface did; otherwise it is read as refresh_text, and the note says so.
    if (affected.length > 0 || touchesRenderedSurface(changedNames)) return { ok: false, ...(valid.recordId ? { validity: { recordId: valid.recordId, before: Object.fromEntries(knownScenarios.map((k) => [k.id, k.result])) } } : {}), result: escalated(`the fix is pushed (${after.slice(0, 7)}) and changes what the scenarios show: the browser runs again at the new head and Evidence re-makes the media`, "head_moved", { refresh: "media" }) };
    choice = "refresh_text";
    textNote = "refresh_media was read as refresh_text: no scenario is affected and no rendered surface changed";
  }
  if (choice === "refresh_text") {
    const delta = ((reviewedFindings ?? []) as Array<{ id?: unknown; title?: unknown; severity?: unknown }>).flatMap((f) => (typeof f.title === "string" ? [{ id: String(f.id ?? f.title), title: postable(f.title, 200), severity: String(f.severity ?? "info"), resolution: "found in the delta review of the fix" }] : []));
    const diff = await (deps.branchDiff ?? defaultBranchDiff(deps.git))(wt, task.repoPath).catch(() => null);
    const next = refreshPackText(pack, { sha: after, fix: { scope: input.scope, summary: input.threadSummary, at: new Date().toISOString() }, delta, diff, now: new Date().toISOString() });
    const { save, publish, store } = deps.evidence;
    if (!save || !publish || !store) return { ok: false, result: escalated(`the fix is pushed (${after.slice(0, 7)}); the Evidence Pack cannot be re-published from here, so Evidence runs again`, "head_moved") };
    const done = await publishAndReady({ github: deps.github, publish, save, localDir: (id) => store.dirFor(id, pack.commitSha), ...(deps.stateDir ? { stateDir: deps.stateDir } : {}) }, { task: { id: task.id, repoPath: task.repoPath ?? null }, slug: input.slug, number: input.number, headSha: after, draft: false, pack: next, approved: false }).catch((error: unknown) => ({ published: false as const, reason: `re-publishing the Evidence Pack failed: ${messageOf(error)}` }));
    if (!done.published) return { ok: false, result: escalated(`the fix is pushed (${after.slice(0, 7)}); ${done.reason}, so Evidence runs again`, "head_moved") };
    if (done.edited) await context.emit?.("evidence.edited", { ...done.edited }).catch(() => {});
    return { ...out, affected, ...(textNote ? { textNote } : {}) };
  }
  const stamped = await restampPack(deps, task.id, input.slug, input.number, pack, after, null, { repoPath: task.repoPath ?? null, emit: context.emit });
  if (!stamped.ok) return { ok: false, result: escalated(`the fix is pushed (${after.slice(0, 7)}); ${stamped.reason}, so Evidence runs again`, "head_moved") };
  return { ...out, affected };
}
