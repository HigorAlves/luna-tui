// The ship monitor: after Ship publishes the pack and readies the PR, this watches the task's own
// PR until it merges. Each poll reads GitHub's facts, the Evidence Pack and the policy; merge
// readiness is a script (packages/domain/src/ship/merge-readiness.ts), and the merge is sha-guarded and never above
// the policy's risk. A PR a person merges ends the wait the same way. The cursor file lets a
// machine restart resume instead of escalate. Review activity and a red CI are recorded and noted
// here; acting on them is the maintenance loop's.
import { accountProblem } from "./github-stop.ts";
import { shipSla, quietDays } from "@hardness/domain/ship";
import { viewSnapshot } from "../ship-view.ts";
import { BY_HAND, TRUSTED, awaitingAnswer, isTrustedComment, noReplyReason } from "@application/review/stages/review-answers.ts";
import { PrReplyAnswer, type EvidencePack, type Risk, type ShipContext, type ShipEventClass, type TaskState, eventClassOf } from "@hardness/contracts";

import { type GitPort, type RebaseResult } from "@application/shared/ports/git.ts";
import { HOST_GIT, isBranchName, isTrustedBot, readableComment, withoutCategory } from "@hardness/domain/shared";
import { mergeRound } from "./ship-merge.ts";
import type { ProcessPort } from "@application/shared/ports/process.ts";

import type { FreezePort } from "@application/shared/ports/freeze.ts";
import { type Freeze, type Policy } from "@hardness/domain/projects";
import { shipEvents } from "@hardness/domain/ship";
import { ownerApprovals, parseCodeownersChecked, requiredOwners } from "@hardness/domain/shared";
import { MAX_DEPENDENCIES, type MergeReadinessInput, blockersText, inFreeze, mergeReadiness, parseDependencies } from "@hardness/domain/ship";
import { STACK_REBASES_MAX, type StackFacts, mergedIntoOther } from "../stack.ts";
import { Fence, FencedError, isFenced } from "@application/ops/fence.ts";
import { onePassOf } from "@application/github/routed-github.ts";
import { TrackedPass } from "../tracked-pass.ts";
import { type Self, isSelf, readSelf, selfOf } from "@hardness/domain/shared";
import { type ReviewRequirement, type ReviewRule, approvedOnHead, approversOnHead, codeOwnersRequired, objectionOnPr, reviewRequirement } from "@hardness/domain/shared";
import { fromGraphQl } from "@hardness/domain/github";
import { type GitHub, type PrActivity, type PrReview, messageOf } from "@application/shared/github.ts";
import type { FreezeSource } from "../freeze.ts";
import type { StageContext, StageResult } from "@application/shared/ports.ts";
import { type ShipCursor, SEEN_CAP, emptyCursor, loadCursor, saveCursor as writeCursor } from "../ship-cursor.ts";

/** The monitor holds its cursor for a whole watch, and `publishAndReady` (the one publisher) saves the hash of the section it just published straight to the file: every save here takes that hash from the file first, so the monitor never writes back a stale one (which would read the machine's own section as a person's edit). */
async function saveCursor(stateDir: string, taskId: string, cursor: ShipCursor): Promise<void> {
  const onDisk = await loadCursor(stateDir, taskId);
  if (onDisk?.publishedSection) cursor.publishedSection = onDisk.publishedSection;
  await writeCursor(stateDir, taskId, cursor);
}
import { ciContextOf, ciRunIdOf, failedChecks } from "@application/verify/stages/ci.ts";
import { buildPr, mergePrSection } from "@hardness/domain/ship";
import { approvedPlan } from "@hardness/domain/pipeline";
import { prExtraOf, prTemplateOf, pushBranch } from "./deliver.ts";
import { CI_REPLAN_REASON, FACTORY_DEFAULTS } from "@hardness/contracts";
import { type TruthSink, commentIntentTruth, eventClassTruth, fixScopeTruth } from "@application/agents/decision-truth.ts";
import { type EvidenceHandle, type FixDeps, type Judged, type ReviewLoop, SECRET_REASON, activityLine, carriesSecret, escalated, fixRound, headOfWorktree, judgeShip, packBroken, postable, resetTo, pushStop, restampPack, selfUnknownStop, subContext, transientStop, transientThrow } from "./ship-fixes.ts";

/** Merge rounds (a conflict the addressing pack resolves) per watch, before a conflict is a person's. */
/** GitHub's answer to a re-run of a workflow that runs already. */
const WORKFLOW_RUNNING = /this workflow is already running/i;

export const MERGE_ROUNDS_MAX = 2;

const DAY_MS = 86_400_000;
/** The bounds of the loop: fix rounds per thread, CI re-runs and rebases; the ones per PR (fix rounds, comments read, questions answered) are `ship.max_fix_rounds`, `max_reads` and `max_replies`. Every bound reached asks a person. */
export const MAX_THREAD_FIX_ROUNDS = 2;
export const MAX_CI_RERUNS = 1;
export const MAX_REBASES = 1;
/** What a stop says when only the reviewer's own thread can settle an item the machine could not read. */
/** A drafted answer below this confidence is not posted: a person answers. */
const REPLY_MIN_CONFIDENCE = 0.5;
/** Where GitHub reads CODEOWNERS; the monitor reads it at the PR's base branch, never from the PR's own head or the worktree. */
export const CODEOWNERS_PATHS = [".github/CODEOWNERS", "CODEOWNERS", "docs/CODEOWNERS"];
/** A team's members are asked again after this long: a member removed from the team stops counting. */
const TEAM_TTL_MS = 10 * 60_000;

export interface ShipMonitorDeps {
  /** Host git: the machine repository's pins, the stack helpers, the push. */
  git: GitPort;
  /** Runs commands on the host (the default of `loop.exec`). */
  process: Pick<ProcessPort, "exec">;
  /** Reads a repository's freeze windows (the default of `freeze`). */
  freezePort: FreezePort;
  github: GitHub;
  /** Renewed when the account changes: a poll under way does nothing more, and the next one starts afresh. Absent, the watch's own. */
  fence?: Fence;
  /** A stacked card's parent, and the default branch: what the checklist's `stack` item reads. Absent, the item is always ok (a card read before the stack existed). */
  stack?: {
    facts: (slug: string, task: StageContext["task"]) => Promise<StackFacts | null>;
    defaultBranch: (repoPath: string, slug?: string) => Promise<string | null>;
    /** What the watch does when the parent changed or merged (slice 9); absent, the watch only reports the checklist's `stack` item. */
    /** The commit the card's workspace records as its base (default: `stackOf`). */
    recordedBase?: (worktreePath: string) => Promise<string | null>;
    /** Records a new parent for the card's branch (default: `adoptParent`), and tells the pipeline once the branch is on it. */
    adopt?: GitPort["adoptParent"];
    restacked?: (taskId: string) => Promise<void>;
    /** The card left its stack: the pipeline drops its `card.base`. */
    clearBase?: (taskId: string) => Promise<void>;
    /** Whether another open card is stacked on this one: its branch is not deleted then. */
    hasChildren?: (taskId: string) => Promise<boolean>;
    rebase?: GitPort["rebaseOntoBase"];
    unstack?: GitPort["unstack"];
    /** A person retargeted the PR to the default branch: forget the recorded base (default: `forgetBase`). */
    forget?: GitPort["forgetBase"];
  };
  policies: { for: (repoPath: string | null) => Promise<Policy> };
  /** The Evidence Pack: `load` to watch it; with `save`, `publish` and `store` the loop re-stamps and republishes it after a fix. */
  evidence: EvidenceHandle;
  /** The review loop (slice 5): decisions, sub-run packs and the project's checks. Read at call time, so `decide` can be bound late. Absent, the monitor only notes activity. */
  loop?: ReviewLoop;
  /** The latest finish of a stage on a card (the machine's own `stage_runs` row): the release question reads the finding records Verify kept. */
  latestFinish?: (taskId: string, stage: TaskState) => Promise<{ runId: string; detail?: Record<string, unknown> } | null>;
  /** Told, when the PR merges, what its outcome says about event_class and comment_intent decisions (RFC 0005 wave 7). */
  truth?: TruthSink | null;
  /** The PR of this repository merged: the machine asks for a rebuild of its code graph at once (RFC 0006 D8). */
  onMerged?: (repoPath: string) => void;
  stateDir: string;
  /** Milliseconds between polls; null: the repository's `ship.poll_minutes` (the machine-wide `MACHINE_SHIP_POLL_INTERVAL`, when set, is passed here as a number and wins). */
  pollMs: number | null;
  /** A bound on the whole wait, for tests; production has none: the quiet clock (`ship.sla.escalate_days`) tells the release owners and the watch goes on. */
  maxWaitMs?: number;
  sleep?: (ms: number) => Promise<void>;
  now?: () => Date;
  /** The Build Report's tests (scenario and file), so a changed test file points to its scenario in a fix's affected set. */
  buildTests?: FixDeps["buildTests"];
  /** The CODEOWNERS text at the PR's base branch, or null; default: the first of the three places the port finds. Tests inject one. */
  readCodeowners?: (slug: string, baseRef: string) => Promise<string | null>;
  /** The freeze calendar; default: the repository's `luna.yaml` `freeze[]`. */
  freeze?: FreezeSource;
  log?: (message: string) => void;
  /** The review bots whose comments are handled like a collaborator's (`settings/github` `trustedBots`). Absent, no bot is. */
  trustedBots?: () => Promise<readonly string[]>;
}

export type ShipMonitor = (context: StageContext, pr: { slug: string; number: number; url: string }) => Promise<StageResult>;

const defaultSleep = (ms: number) => new Promise<void>((resolve) => setTimeout(resolve, ms));

/** What a poll reads from GitHub, the pack and the policy, and the readiness script's answer on it. */
export interface ShipFacts {
  pr: ReturnType<typeof fromGraphQl>;
  head: string | null;
  pack: EvidencePack | null;
  risk: Risk;
  readiness: ReturnType<typeof mergeReadiness>;
  /** Whether the repository requires a review, and what says so (`reviewRequirement`). */
  review: ReviewRequirement;
  paths: string[];
  /** The classes GitHub's facts decided at this poll (`shipEvents`). */
  events: ShipEventClass[];
  /** A stacked card's parent and the commit the card was last cut from; null for a card with no stack. */
  stack: { parent: StackFacts["parent"]; defaultBranch: string | null; recordedBase: string | null; pending?: true } | null;
  /** The logins whose approval of the PR counts at this head (an owner, member or collaborator, never the machine's own login); the release approval the ship gate probe may take. */
  approvers: string[];
  /** Who answers the release question: `ship.release_owners`, else the CODEOWNERS owners of the PR's paths at the base ref. Facts, never a model's word. */
  releaseOwners: string[];
}

export type ShipFactsDeps = Pick<ShipMonitorDeps, "github" | "policies" | "evidence" | "readCodeowners" | "freeze" | "stack" | "git" | "freezePort" | "trustedBots">;

const defaultReadCodeowners = (github: GitHub) => async (slug: string, baseRef: string): Promise<string | null> => {
  for (const path of CODEOWNERS_PATHS) {
    const text = await github.fileAtRef(slug, baseRef, path);
    if (text !== null) return text;
  }
  return null;
};

/**
 * The facts of one poll: the PR as GitHub shows it now, the pack, the repository's policy, the dependencies, the CODEOWNERS owners and the
 * reviews, and what `mergeReadiness` makes of them. Null when GitHub shows no such PR. The watch (to decide when a merge is due) and the
 * merge (to decide again, at the head GitHub shows then) both read it, so the answer never comes from a stage's memory.
 */
export async function readShipFacts(deps: ShipFactsDeps, context: StageContext, ref: { slug: string; number: number }, cursor: ShipCursor, now: () => Date = () => new Date(), teamCache: Map<string, { at: number; members: string[] | null }> = new Map()): Promise<ShipFacts | null> {
  const { slug, number } = ref;
  const { task } = context;
  const readCodeowners = deps.readCodeowners ?? defaultReadCodeowners(deps.github);
  const node = await deps.github.prFacts(slug, number);
  if (!node) return null;
  const pr = fromGraphQl(node, slug, "", []);
  const head = pr.headSha ?? (await deps.github.prHeadSha(slug, number));
  const pack = await deps.evidence.load(task.id);
  const policy = await deps.policies.for(task.repoPath);
  // No pack fails closed: the highest risk, and the readiness script names the missing pack.
  const risk: Risk = pack?.risk ?? "high";
  // The release question's approval, when a person approved one: the head it was asked about is the one on its own request.
  const askedHead = context.approvals.findLast((a) => a.kind === "awaiting_ship" && a.decision === "approved" && a.requested?.gate === "ship_approval")?.requested?.head;
  const shipApproval = typeof askedHead === "string" ? { head: askedHead } : null;
  const listed = parseDependencies(pr.body);
  const dependencies = await Promise.all(
    listed.slice(0, MAX_DEPENDENCIES).map(async (n) => {
      const dep = await deps.github.prMerged(slug, n).catch(() => null);
      return { number: n, merged: dep?.merged ?? false, closed: dep ? dep.state === "closed" : false };
    }),
  );
  // The calendar is read only through the port; a window the port cannot give counts as frozen (an unreadable date fails closed in `inFreeze`).
  const windows = await (deps.freeze ?? deps.freezePort.settingsFreeze(deps.policies)).windows(task.repoPath).catch((): Freeze[] => [{ from: "", to: "", reason: "the freeze calendar could not be read" }]);
  // Both names of a renamed file: the old path is as much the PR's change as the new one (a CODEOWNERS file moved away is a CODEOWNERS change).
  const paths = (await deps.github.prFiles(slug, number)).flatMap((f) => (f.previousPath ? [f.path, f.previousPath] : [f.path]));
  const changesCodeowners = paths.some((p) => CODEOWNERS_PATHS.includes(p));
  // The reviews are read once a poll, for the owners and for the approval a fix needs.
  let reviewsRead: Promise<PrReview[]> | null = null;
  // A card that left its stack: only a review given after that moment counts (an unreadable time counts for nothing).
  const leftAt = cursor.unstacked ? Date.parse(cursor.unstacked.at) : null;
  const reviewsOf = () => (reviewsRead ??= deps.github.prReviews(slug, number).then((all) => all.filter((r) => leftAt === null || (Number.isFinite(Date.parse(r.at)) && Date.parse(r.at) > leftAt))));

  /** What the repo's CODEOWNERS still wants: null when it has none. A team the token cannot read stays unresolved. */
  const ownersOf = async (text: string | null) => {
    if (!text) return null;
    const { rules, problems } = parseCodeownersChecked(text);
    const required = requiredOwners(paths, rules);
    if (required.length === 0) return { missing: [], unresolved: problems };
    const reviews = await reviewsOf();
    const latest = new Map<string, (typeof reviews)[number]>();
    for (const r of reviews) if (r.author && (r.state === "APPROVED" || r.state === "CHANGES_REQUESTED" || r.state === "DISMISSED")) latest.set(r.author.toLowerCase(), r);
    const approvers = [...latest.values()].filter((r) => r.state === "APPROVED" && (r.commitId === null || head === null || r.commitId === head)).map((r) => r.author!);
    const members: Record<string, string[]> = {};
    for (const team of new Set(required.flatMap((r) => r.owners).filter((o) => o.startsWith("@") && o.includes("/")).map((o) => o.slice(1).toLowerCase()))) {
      const cached = teamCache.get(team);
      if (!cached || now().getTime() - cached.at > TEAM_TTL_MS) {
        const [org = "", slugOfTeam = ""] = team.split("/");
        teamCache.set(team, { at: now().getTime(), members: await deps.github.teamMembers(org, slugOfTeam).catch(() => null) });
      }
      const list = teamCache.get(team)!.members;
      if (list) members[team] = list;
    }
    const out = ownerApprovals(required, { approvers, members });
    return { missing: out.missing, unresolved: [...out.unresolved, ...problems] };
  };

  // CODEOWNERS is read once, at the PR's base branch.
  let codeownersText: string | null = null;
  let codeownersError: string | null = null;
  try {
    codeownersText = await readCodeowners(slug, pr.baseRef);
  } catch (error) {
    codeownersError = messageOf(error);
  }
  const rule: ReviewRule = await deps.github.reviewRule(slug, pr.baseRef).catch((error: unknown): ReviewRule => ({ source: "unreadable", why: messageOf(error) }));
  // GitHub enforces CODEOWNERS only when the rules ask for a code owner's review: a file it does not enforce (or whose team does not exist) blocks nothing.
  const owners = !codeOwnersRequired(rule)
    ? null
    : await (codeownersError ? Promise.reject(new Error(codeownersError)) : ownersOf(codeownersText)).catch((error: unknown) => ({ missing: [], unresolved: [`CODEOWNERS could not be checked: ${messageOf(error)}`] }));
  // The machine's own logins: an approval or an objection by one of them is never a look. A set that cannot be read: no approval counts (fail closed).
  const me = await readSelf(deps.github);
  const reviewList = await reviewsOf().catch(() => []);
  const packStale = cursor.unstacked !== undefined && pack !== null && !(Date.parse(pack.at) > Date.parse(cursor.unstacked.at));
  const onHead = approvedOnHead(reviewList, head, me);
  const objection = objectionOnPr(reviewList, me);
  // After a fix the loop made, the approval that counts is an owner's, member's or collaborator's (not the machine's) on the head, or a listed review bot's. A bot's
  // approval settles only this item: it is never the look that lets the machine merge by itself (`approvedOnHead` without bots, above).
  const bots = deps.trustedBots ? await deps.trustedBots().catch((): readonly string[] => []) : [];
  const fixApproval = cursor.fixRounds > 0 ? { approved: onHead || approvedOnHead(reviewList, head, me, bots) } : null;
  // Is a review required here, and is a good one on the head? Facts only: the repository's rules, GitHub's own answer, CODEOWNERS at the base ref.
  // GitHub's REVIEW_REQUIRED is kept with the base it was seen on: a retargeted PR is under another branch's rules, so it is forgotten.
  const seenOn = cursor.reviewRequiredSeen === true ? pr.baseRef : cursor.reviewRequiredSeen ? cursor.reviewRequiredSeen.base : null;
  if (pr.reviewDecision === "REVIEW_REQUIRED") cursor.reviewRequiredSeen = { base: pr.baseRef };
  else if (seenOn === pr.baseRef) cursor.reviewRequiredSeen = { base: pr.baseRef };
  else delete cursor.reviewRequiredSeen;
  const review = reviewRequirement({ rule, seenRequired: cursor.reviewRequiredSeen !== undefined, owners: codeownersText ? parseCodeownersChecked(codeownersText).rules : null, paths });
  // The stack: waiting for a parent, or a PR aimed at some other branch than the default. A parent that cannot be read counts as not merged (it waits).
  let stack: MergeReadinessInput["stack"];
  let stackFacts: ShipFacts["stack"] = null;
  if (deps.stack) {
    const facts = await deps.stack.facts(slug, task).catch((): "unreadable" => "unreadable");
    if (facts && facts !== "unreadable") {
      const recordedBase = task.worktreePath ? await (deps.stack.recordedBase ?? (async (path: string) => (await deps.git.stackOf(path)).sha))(task.worktreePath).catch(() => null) : null;
      stackFacts = { parent: facts.parent, defaultBranch: facts.defaultBranch, recordedBase, ...(facts.pending ? { pending: true as const } : {}) };
    }
    const defaultBranch = facts !== "unreadable" && facts ? facts.defaultBranch : task.repoPath ? await deps.stack.defaultBranch(task.repoPath, slug).catch(() => null) : null;
    stack = { stacked: facts === "unreadable" || facts !== null, baseRef: pr.baseRef, defaultBranch };
  }
  const readiness = mergeReadiness({
    ...(stack ? { stack } : {}),
    pr,
    packSha: packStale ? null : pack?.commitSha ?? null,
    policy: { autoMerge: policy.factory.ship.auto_merge, freeze: windows },
    risk,
    now: now(),
    dependencies,
    owners,
    changesCodeowners,
    dependenciesListed: listed.length,
    fixApproval,
    staleDays: policy.factory.ship.stale_days,
    ...(cursor.reverified && head && cursor.reverified.sha === head ? { reverifiedAt: cursor.reverified.at } : {}),
    review,
    approvedOnHead: onHead,
    objection,
    shipApproval,
  });
  const named = policy.factory.ship.release_owners;
  const fromCodeowners = codeownersText ? [...new Set(requiredOwners(paths, parseCodeownersChecked(codeownersText).rules).flatMap((r) => r.owners))] : [];
  const releaseOwners = (named.length > 0 ? named : fromCodeowners).slice(0, 20);
  const events = shipEvents({ mergeable: pr.mergeable, mergeState: pr.mergeState, frozen: inFreeze(windows, now()) !== null, openDependencies: dependencies.filter((d) => !d.merged && !d.closed).length, stack: stackFacts ? { state: stackFacts.parent.state, head: stackFacts.parent.head, recordedBase: stackFacts.recordedBase } : null });
  return { pr, head, pack, risk, readiness, review, paths, events, releaseOwners, approvers: approversOnHead(reviewList, head, me), stack: stackFacts };
}

/** The PR merged: the decisions it was waiting on are settled by what happened to their threads. Called wherever a merge is recorded. */
export async function settleDecisions(deps: Pick<ShipMonitorDeps, "github" | "truth" | "stateDir">, taskId: string, cursor: ShipCursor, slug: string, number: number): Promise<void> {
  const pending = cursor.decisions ?? [];
  if (!deps.truth || pending.length === 0) return;
  const open = await deps.github.prThreads(slug, number).catch(() => null);
  for (const d of pending) {
    if (d.pack === "event_class") await deps.truth.learned({ pack: "event_class", recordId: d.recordId, label: eventClassTruth(d.further === true), kind: "outcome", source: "pr_merged", taskId });
    else if (d.pack === "fix_scope") {
      if (d.doubt) continue;
      // The round ended as answered and the PR merged: confirmed unless a person reopened the thread (still open now).
      const reopened = d.threadId !== undefined && d.threadId !== "ci" && open !== null && open.some((t) => t.id === d.threadId);
      const derived = open === null ? null : fixScopeTruth(d.choice, { merged: true, reopened });
      if (derived) await deps.truth.learned({ pack: "fix_scope", recordId: d.recordId, label: derived.label, kind: derived.kind, source: derived.source, taskId });
    } else if (open && d.threadId && !(cursor.resolvedByMachine ?? []).includes(d.threadId) && !open.some((t) => t.id === d.threadId)) await deps.truth.learned({ pack: "comment_intent", recordId: d.recordId, label: commentIntentTruth(d.choice as "question" | "change_request"), kind: "outcome", source: "thread_resolved", taskId });
  }
  cursor.decisions = [];
  await saveCursor(deps.stateDir, taskId, cursor);
}

export function shipMonitor(deps: ShipMonitorDeps): ShipMonitor {
  const sleep = deps.sleep ?? defaultSleep;
  const now = deps.now ?? (() => new Date());
  const maxWaitMs = deps.maxWaitMs ?? Number.POSITIVE_INFINITY;
  return async (context, ref) => {
    const { task, signal } = context;
    const { slug, number, url } = ref;
    const note = async (text: string) => {
      deps.log?.(text);
      await context.note?.(text).catch(() => {});
    };
    const fence = deps.fence ?? new Fence();
    // What the card says the watch waits for: said again by each watch (an earlier watch's word is not this one's), and only when it changes.
    let waitSaid: string | null = null;
    const waiting = async (ready: boolean, why: string) => {
      if (waitSaid === `${ready}|${why}`) return;
      waitSaid = `${ready}|${why}`;
      await context.emit?.("stage.ship_waiting", { ready, why }).catch(() => {});
    };
    // The card's line for the long work of a poll (a rebase, a fix round); each poll clears it when it ends.
    const line = activityLine(context);
    /** The base of the PR as the poll read it: the branch a conflict's rebase goes onto. */
    let prBase: string | null = null;
    // Read at each use: a change in the settings applies on the next comment, without a restart. Unreadable settings trust no bot.
    const trustedBots = async (): Promise<readonly string[]> => (deps.trustedBots ? await deps.trustedBots().catch(() => []) : []);
    /** The poll under way: every call that leaves the machine goes through it, so one that was stopped reaches nothing more. Each poll begins its own. */
    let tracked = new TrackedPass(fence.pass());
    let gh: GitHub = deps.github;
    let me: Self | null = null;
    let loop: ReviewLoop | undefined;
    const begin = () => {
      tracked = new TrackedPass(fence.pass());
      me = null;
      gh = tracked.guard(onePassOf(deps.github, tracked.pass));
      const given = deps.loop;
      loop = given && {
        ...given,
        // Read at call time: `decide` is bound late.
        get decide() {
          return given.decide ? tracked.call("decide", given.decide) : null;
        },
        runPack: tracked.call("runPack", (...args: Parameters<ReviewLoop["runPack"]>) => given.runPack(...args)),
        ...(given.checks ? { checks: tracked.call("checks", (...args: Parameters<NonNullable<ReviewLoop["checks"]>>) => given.checks!(...args)) } : {}),
        exec: tracked.git(given.exec ?? deps.process.exec),
      };
    };
    // Per run, so a member removed from a team stops counting after the TTL.
    const teamCache = new Map<string, { at: number; members: string[] | null }>();
    let cursor: ShipCursor = (await loadCursor(deps.stateDir, task.id)) ?? emptyCursor({ slug, number });
    if (cursor.pr.slug !== slug || cursor.pr.number !== number) cursor = { ...emptyCursor({ slug, number }), published: cursor.published };
    // A person who approved a stop asks for another try: the merge, conflict and stack rounds start again, once for each approval. The machine's own
    // answer does not, or a stop it answers would loop.
    const answered = context.approvals.findLast((a) => a.kind === "escalated" && a.decision === "approved" && a.response?.by !== "machine");
    if (answered && answered.id !== cursor.retryAnswer) {
      cursor = { ...cursor, merges: 0, conflictFails: 0, stackRebases: 0, retryAnswer: answered.id };
      await saveCursor(deps.stateDir, task.id, cursor);
    }
    cursor.startedAt ??= now().toISOString();
    cursor.lastActivityAt ??= now().toISOString();
    await saveCursor(deps.stateDir, task.id, cursor);

    // ---- The review loop (only with `loop`): activity judged and answered, fixes in place, CI red and conflicts. ----
    /** `unread`: nothing was decided about the item (the pack that reads it did not run), so it is not marked seen and is read again when the card goes on. */
    /** A decision that was not made. A pack that could not run stops the card as the environment's and leaves the item unread; one that ran and was not sure is a person's call. */
    const undecided = (judged: Extract<Judged, { ok: false }>, what: string, about: string): Outcome =>
      judged.broken
        ? { result: packBroken(judged.reason, about), unread: true }
        : { result: escalated(`${what} needs a person: the decision gave no usable answer (${judged.reason}): ${about}`, "other", { fault: "unknown", options: [BY_HAND] }), unread: true };
    /** What the machine does with an unsure answer, by the choice it leaned to: how the stop says it, and what the approve does. Absent where the machine has nothing to do (a disagreement is a person's). */
    const READINGS: Record<"comment_intent" | "fix_scope", Record<string, { says: string; does: string }>> = {
      comment_intent: {
        question: { says: "a question", does: "treat it as a question and answer it" },
        change_request: { says: "a change request", does: "treat it as a change request and fix it" },
        nit: { says: "a small change request", does: "treat it as a small change request and fix it" },
        acknowledgement: { says: "an agreement with nothing to do", does: "treat it as an agreement: nothing to answer or change" },
      },
      fix_scope: { re_plan: { says: "a change that needs a new plan", does: "send the card back to the planner with this comment: the plan is wrong" } },
    };
    type Memo = { choice: string; recordId?: string };
    /** The memo of an unsure decision for an item, taken once (read and cleared). */
    const takeMemo = async (id: string, pack: "comment_intent" | "fix_scope"): Promise<Memo | null> => {
      const memo = cursor.memos?.[id]?.[pack];
      if (!memo) return null;
      const { [pack]: _used, ...rest } = cursor.memos![id]!;
      const { [id]: _all, ...others } = cursor.memos!;
      cursor.memos = Object.keys(rest).length > 0 ? { ...others, [id]: rest } : others;
      await saveCursor(deps.stateDir, task.id, cursor);
      return memo;
    };
    /**
     * An unsure comment_intent or fix_scope that leaned to something the machine can do: a stop that says what the machine would do (and that an approve does it),
     * the item left unread with a memo of the lean, which the watch uses once when the card comes back. Without a usable lean it is a person's stop.
     */
    const unsureGate = async (pack: "comment_intent" | "fix_scope", id: string, judged: Extract<Judged, { ok: false }>, what: string, quote: string, alsoMemo: Array<["comment_intent" | "fix_scope", Memo]> = []): Promise<Outcome> => {
      const lean = judged.leaned;
      const reading = lean ? READINGS[pack][lean.choice] : undefined;
      if (!lean || !reading) return undecided(judged, what, quote);
      const held: NonNullable<ShipCursor["memos"]>[string] = { ...(cursor.memos?.[id] ?? {}) };
      for (const [other, memo] of alsoMemo) held[other] = memo;
      held[pack] = { choice: lean.choice, ...(lean.recordId ? { recordId: lean.recordId } : {}) };
      cursor.memos = { ...(cursor.memos ?? {}), [id]: held };
      await saveCursor(deps.stateDir, task.id, cursor);
      return {
        result: escalated(`${what}: the machine is not sure how to read it and leans to ${reading.says}: ${quote}`, "other", {
          unsureDecision: true,
          fault: "change",
          options: [`go on as the machine read it: ${reading.does}`, "or answer or resolve the thread yourself on GitHub first: a thread that is closed is left alone"],
        }),
        unread: true,
      };
    };
    type Facts = ReturnType<typeof fromGraphQl>;
    /** Asked once a poll and never kept for the watch, which may last for days: an account added or removed meanwhile counts. */
    const self = async () => (me ??= selfOf(await gh.selfLogins()));
    const settle = () => settleDecisions({ ...deps, github: gh, ...(deps.truth ? { truth: tracked.guard(deps.truth) } : {}) }, task.id, cursor, slug, number);
    const fixDeps = (): FixDeps => ({ git: deps.git, process: deps.process, github: gh, loop: loop!, policies: deps.policies, evidence: deps.evidence, stateDir: deps.stateDir, ...(deps.buildTests ? { buildTests: deps.buildTests } : {}) });
    const runOf = () => loop?.exec ?? deps.process.exec;
    const plain = (text: string, cap: number) => postable(text, cap);
    const slugId = (id: string) => id.replace(/[^A-Za-z0-9]+/g, "-").slice(0, 40);
    const bump = async (id: string, change: { replies?: number; fixRounds?: number }) => {
      const t = cursor.threads[id] ?? { replies: 0, lastAt: now().toISOString() };
      cursor.threads[id] = { ...t, replies: t.replies + (change.replies ?? 0), fixRounds: (t.fixRounds ?? 0) + (change.fixRounds ?? 0), lastAt: now().toISOString() };
      await saveCursor(deps.stateDir, context.task.id, cursor);
    };
    type Thread = NonNullable<ShipContext["comment"]>["thread"];
    const quoted = (thread: Thread) => {
      const last = thread.comments.at(-1);
      return `${thread.path ?? "the PR"}${thread.line ? `:${thread.line}` : ""}: ${last ? `${last.author}: "${plain(last.body, 300)}"` : "(no comment)"}`;
    };

    /** A change request the read and the decisions made: one comment's part of a review's piece of work, fixed together with the others of its review. */
    type Change = {
      item: PrActivity;
      thread: Thread;
      /** The thread as the fix may be told it: only the repository's own people's words. */
      instructable: { id: string; path: string | null; line: number | null; comments: Array<{ author: string; body: string; at: string; association?: string | null }> };
      scope: "in_place" | "re_verify_partial" | "re_plan";
      doubt?: boolean;
      scopeRecord?: string;
      intentRecord?: string;
      intentChoice: string;
      asks?: string;
      named: string[];
      topLevel: boolean;
      quote: string;
      /** The machine's own login: its earlier replies in the thread are not the reviewer's words. */
      mine?: Self;
    };
    type Outcome = { result?: StageResult; moved?: boolean; unread?: boolean; change?: Change };

    /** The review says the plan is wrong: back to the planner, with every request of the piece of work and what the reader said each asks (flattened by `replanOf`). */
    const replan = (changes: Array<Pick<Change, "thread" | "quote" | "mine"> & { asks?: string }>, ci?: string): StageResult => {
      const first = changes[0]!;
      const more = changes.length - 1;
      // One entry per request: where it is, what the reader says it asks (first, so a cap never cuts it), then the reviewer's own words.
      const each = changes.map((c) => {
        const where = c.thread.path ? `${c.thread.path}${c.thread.line ? `:${c.thread.line}` : ""}: ` : "";
        const said = (list: typeof c.thread.comments) => list.map((m) => `${plain(m.author, 80)}: ${plain(m.body, 4000)}`).join(" ");
        // The machine's own earlier replies are labelled, so the planner does not plan for what we said.
        const ours = c.mine ? c.thread.comments.filter((m) => isSelf(c.mine!, m.author)) : [];
        const theirs = c.mine ? c.thread.comments.filter((m) => !isSelf(c.mine!, m.author)) : c.thread.comments;
        const words = `${said(theirs)}${ours.length > 0 ? `${theirs.length > 0 ? " " : ""}Our earlier reply: ${said(ours)}` : ""}`;
        if (ci) return `The CI investigator's diagnosis of the failing check: ${words}`;
        return `${where}${c.asks ? `asks: ${plain(c.asks, 300)}. In the reviewer's words: ` : ""}${words}`;
      });
      if (ci) return escalated(`${CI_REPLAN_REASON}: ${ci}`, "plan_wrong", { thread: each[0]!.slice(0, 20_000), requests: each });
      return escalated(`the review says the plan is wrong: ${first.quote}${more > 0 ? ` (and ${more} more request${more === 1 ? "" : "s"} of the same review go with it)` : ""}`, "plan_wrong", { thread: each[0]!.slice(0, 20_000), requests: each });
    };
    /** A ceiling reached: the item stays unread, and the stop says how to raise it or what to do by hand. */
    const capped = (reason: string, key: "max_reads" | "max_replies" | "max_fix_rounds"): Outcome => ({
      result: escalated(reason, "other", { fault: "change", options: [`raise ship.${key} in luna.yaml, or answer the remaining comments by hand and resolve their threads, then approve`] }),
      unread: true,
    });
    const limits = async () => (await deps.policies.for(task.repoPath)).factory.ship;

    /** A review comment becomes a question to answer, a change to make (handed back, to be fixed with the rest of its review) or a person's call. */
    const handleComment = async (a: PrActivity, pack: EvidencePack | null): Promise<Outcome> => {
      const mine = await self();
      const author = (a.actor ?? "ghost").toLowerCase();
      const open = await gh.prThreads(slug, number);
      let found = open.find((t) => t.comments.some((c) => c.body === a.body && c.at === a.at && c.author.toLowerCase() === author));
      // A conversation comment, or a review's own summary, has no thread: it is answered on the PR itself.
      const topLevel = !found && (a.kind === "comment" || a.kind === "review");
      if (!found && !topLevel) {
        await note(`the comment from ${a.actor ?? "ghost"} is on no open thread; nothing to answer`);
        return {};
      }
      found ??= { id: a.id, path: null, line: null, comments: [{ author: a.actor ?? "ghost", body: a.body, at: a.at, association: a.association }] };
      // Only the repository's own people (and the machine's own replies) can instruct: a comment from anyone else, or with an association GitHub did
      // not give, never reaches the fix agent or the re-plan, and reaches the reader and the decisions only inside a block marked as untrusted data.
      const bots = await trustedBots();
      const trustedComment = (c: { author: string; association?: string | null }) => isTrustedComment(c, mine, bots);
      const instructable = { ...found, comments: found.comments.filter(trustedComment) };
      const thread: Thread = { id: found.id, path: found.path, line: found.line, comments: instructable.comments.slice(-50).map((c) => ({ author: c.author, body: readableComment(c.body).slice(0, 4000), at: c.at })) };
      const shown: Thread = {
        ...thread,
        comments: found.comments.slice(-50).map((c) => ({ author: c.author, at: c.at, body: trustedComment(c) ? readableComment(c.body).slice(0, 4000) : `a comment by a person who is not a collaborator: ${readableComment(c.body).slice(0, 4000)}` })),
      };
      const caps = await limits();
      const answered = Object.values(cursor.threads).reduce((sum, t) => sum + t.replies, 0);
      if (answered >= caps.max_replies) return capped(`${caps.max_replies} questions answered on this PR: ${quoted(thread)}`, "max_replies");
      const myReplies = Math.max(found.comments.filter((c) => isSelf(mine, c.author)).length, cursor.threads[thread.id]?.replies ?? 0);
      if (myReplies >= 2) return { result: escalated(`third round trip on ${thread.path ?? "the PR"}: ${quoted(thread)}`, "other", { fault: "change", options: [BY_HAND] }), unread: true };
      const reads = cursor.reads ?? 0;
      // An item that comes back with a memo was read once already: its second reading is not another read of the PR.
      const resumed = cursor.memos?.[a.id] !== undefined;
      if (reads >= caps.max_reads && !resumed) return capped(`${caps.max_reads} comments read on this PR: ${quoted(thread)}`, "max_reads");
      if (!resumed) cursor.reads = reads + 1;
      await saveCursor(deps.stateDir, task.id, cursor);
      const ship: ShipContext = {
        kind: "comment",
        comment: { thread: shown, pack: { summary: pack?.summary ?? "", scenarios: (pack?.scenarios ?? []).map((s, i) => ({ id: `s${i + 1}`, text: s.text, result: s.result })), howToVerify: pack?.howToVerify ?? "" }, myReplies },
      };
      // The read step: the pack reads the thread against the pack, the plan and the diff before anything is decided. A failed read leaves the reading out.
      const ran = await loop!.runPack("pr_reply", subContext(context, `read-${slugId(a.id)}`), ship);
      const read = ran.outcome === "pass" ? PrReplyAnswer.safeParse(ran.detail?.answer) : null;
      const named = read?.success ? (read.data.scenarios ?? []) : [];
      if (read?.success && (read.data.asks || read.data.proposedFix)) ship.comment!.reading = { asks: plain(read.data.asks ?? "", 300), proposedFix: plain(read.data.proposedFix ?? "", 600) };
      const remembered = await takeMemo(a.id, "comment_intent");
      const intent: Judged = remembered ? { ok: true, ...remembered } : await judgeShip(fixDeps(), "comment_intent", ship, task.repoPath);
      if (!intent.ok) return unsureGate("comment_intent", a.id, intent, "a review comment", quoted(thread));
      if (intent.choice === "question") {
        const drafted = read;
        if (!drafted?.success) return { result: escalated(`a question needs a person: no usable answer was drafted: ${quoted(thread)}`, "other", { fault: "unknown", options: [BY_HAND] }) };
        if (carriesSecret(drafted.data.reply)) return { result: escalated(SECRET_REASON, "other", { fault: "unknown", options: [BY_HAND] }) };
        const text = postable(withoutCategory(drafted.data.reply));
        if (drafted.data.confidence < REPLY_MIN_CONFIDENCE || !text) return { result: escalated(`a question needs a person: the drafted answer is not confident enough: ${quoted(thread)}`, "other", { fault: "unknown", options: [BY_HAND] }) };
        try {
          // A reply never resolves the thread: the reviewer does.
          if (topLevel) await gh.commentOnIssue(slug, number, text);
          else await gh.replyToThread(slug, thread.id, text);
        } catch (error) {
          if (isFenced(error) || accountProblem(error)) throw error;
          if (transientThrow(error)) return { result: transientStop(error, quoted(thread)), unread: true };
          return { result: escalated(`the answer could not be posted: ${postable(messageOf(error), 300)}`, "other", { fault: "unknown", options: [BY_HAND] }) };
        }
        await bump(thread.id, { replies: 1 });
        if (intent.recordId) cursor.decisions = [...(cursor.decisions ?? []), { pack: "comment_intent", recordId: intent.recordId, choice: "question", threadId: thread.id }];
        await note(`answered ${a.actor ?? "ghost"}'s question from the pack`);
        return {};
      }
      // A reviewer who only agrees ("good catch", "ok") has asked for nothing: there is nothing to answer or fix.
      if (intent.choice === "acknowledgement") return {};
      if (intent.choice === "disagreement") return { result: escalated(`a reviewer disagrees: ${quoted(thread)}`, "other", { fault: "unknown", options: [] }) };
      if (intent.choice !== "change_request" && intent.choice !== "nit") return { result: escalated(`a review comment needs a person: ${quoted(thread)}`, "other", { fault: "unknown", options: [BY_HAND] }) };
      // A nit is sized like any other change request: it can still need a new plan.
      let sized: { choice: string; recordId?: string; doubt?: true };
      const rememberedScope = await takeMemo(a.id, "fix_scope");
      if (rememberedScope) sized = rememberedScope;
      else {
        const judged = await judgeShip(fixDeps(), "fix_scope", ship, task.repoPath);
        if (judged.ok) sized = judged;
        else if (!judged.broken && (judged.leaned?.choice === "in_place" || judged.leaned?.choice === "re_verify_partial")) {
          // Unsure but small: fix it and verify again what it touches, never a stop.
          sized = { choice: "re_verify_partial", ...(judged.leaned.recordId ? { recordId: judged.leaned.recordId } : {}), doubt: true };
          await note(`fix_scope was not sure (it leaned to ${judged.leaned.choice}): the scope was taken under doubt as re_verify_partial`);
        } else return unsureGate("fix_scope", a.id, judged, "a change request", quoted(thread), [["comment_intent", { choice: intent.choice, ...(intent.recordId ? { recordId: intent.recordId } : {}) }]]);
      }
      if (sized.choice !== "in_place" && sized.choice !== "re_verify_partial" && sized.choice !== "re_plan") return { result: escalated(`a change request needs a person: ${quoted(thread)}`, "other", { fault: "unknown", options: [BY_HAND] }) };
      return {
        change: {
          item: a,
          thread,
          instructable,
          scope: sized.choice,
          ...(sized.doubt ? { doubt: true } : {}),
          ...(sized.recordId ? { scopeRecord: sized.recordId } : {}),
          ...(intent.choice === "change_request" && intent.recordId ? { intentRecord: intent.recordId } : {}),
          intentChoice: intent.choice,
          ...(ship.comment!.reading?.asks ? { asks: ship.comment!.reading.asks } : {}),
          named,
          topLevel,
          quote: quoted(thread),
          mine,
        },
      };
    };

    /** One bounded fix round for one or more threads; the counters are spent before it runs, so a crash cannot loop. One round per piece of work, a round-trip count per thread. */
    const fix = async (
      round: { scopeRecords?: Array<{ recordId: string; threadId: string; scope: "in_place" | "re_verify_partial"; doubt?: boolean }>; ids: string[]; threads: Array<NonNullable<Awaited<ReturnType<GitHub["prThreads"]>>>[number]>; replyable?: string[]; scope: "in_place" | "re_verify_partial"; summary: string; postReplies: boolean; quote: string; topLevel?: boolean; named?: string[] },
      pack: EvidencePack | null,
    ): Promise<Outcome> => {
      const worn = round.ids.find((id) => (cursor.threads[id]?.fixRounds ?? 0) >= MAX_THREAD_FIX_ROUNDS);
      if (worn !== undefined) return { result: escalated(`third round trip on ${round.quote}`, "other", { fault: "change", options: [BY_HAND] }), unread: true };
      const maxRounds = (await limits()).max_fix_rounds;
      if (cursor.fixRounds >= maxRounds) return capped(`${maxRounds} fix round${maxRounds === 1 ? " is" : "s are"} spent on this PR: ${round.quote}`, "max_fix_rounds");
      cursor.fixRounds++;
      for (const id of round.ids) await bump(id, { fixRounds: 1 });
      const out = await fixRound(fixDeps(), context, { slug, number, threads: round.threads, ...(round.replyable ? { replyable: round.replyable } : {}), scope: round.scope, threadSummary: round.summary, label: String(cursor.fixRounds), postReplies: round.postReplies, pack, named: round.named ?? [] });
      if (!out.ok) {
        // No fix was attempted (the environment broke before the pack ran): the round and each thread's trip are given back, and the review stays unread.
        if (out.result.detail?.noFix === true) {
          cursor.fixRounds = Math.max(0, cursor.fixRounds - 1);
          for (const id of round.ids) await bump(id, { fixRounds: -1 });
          await saveCursor(deps.stateDir, task.id, cursor);
          return { result: out.result, unread: true };
        }
        // An in-place fix whose checks failed was wider than judged: a fact about the scope answer.
        if (out.checksFailed && deps.truth) {
          for (const r of round.scopeRecords ?? []) {
            const derived = r.doubt ? null : fixScopeTruth(round.scope, { checksFailed: true });
            if (derived) await deps.truth.learned({ pack: "fix_scope", recordId: r.recordId, label: derived.label, kind: derived.kind, source: derived.source, taskId: task.id }).catch(() => {});
          }
        }
        if (out.validity) {
          cursor.validity = out.validity;
          await saveCursor(deps.stateDir, task.id, cursor);
        }
        return { result: out.result };
      }
      // The round ended as answered: the PR's merge, with no reopened thread, is what confirms it.
      for (const r of round.scopeRecords ?? []) cursor.decisions = [...(cursor.decisions ?? []), { pack: "fix_scope", recordId: r.recordId, choice: r.scope, threadId: r.threadId, ...(r.doubt ? { doubt: true as const } : {}) }];
      if (out.resolvedTo.length > 0) cursor.resolvedByMachine = [...new Set([...(cursor.resolvedByMachine ?? []), ...out.resolvedTo])];
      for (const id of out.repliedTo.slice(0, out.replied)) await bump(id, { replies: 1 });
      if (out.note) await note(`a reply could not be posted: ${out.note}`);
      if (out.textNote) await note(out.textNote);
      // The reply the pack wrote for a comment on the PR as a whole; the round's `summary` is a log line and is never posted.
      if (round.topLevel && out.conversationReply) await gh.commentOnIssue(slug, number, out.conversationReply).catch(() => {});
      cursor.published = { sha: out.head };
      if (out.changed) cursor.fixes = [...(cursor.fixes ?? []), { sha: out.head, scope: round.scope, summary: round.summary.slice(0, 300), affected: out.affected ?? [] }].slice(-20);
      await note(out.changed ? `fixed and pushed ${out.head.slice(0, 7)}: ${round.summary}` : `answered without a change: ${round.summary}`);
      return { moved: out.changed };
    };

    /**
     * The change requests of one piece of work (a review, or a lone comment) fixed together: one fix round for all of them, at the widest scope any was given;
     * one that needs a new plan sends the whole piece of work back to the planner with every request.
     */
    const fixChanges = async (changes: Change[], pack: EvidencePack | null): Promise<Outcome> => {
      if (changes.some((c) => c.scope === "re_plan")) {
        // The planner answers nobody: each comment is owed a reply once the card is at its PR again (`answerOwed`).
        for (const c of changes) {
          if (!c.topLevel) await bump(c.thread.id, {});
          else cursor.owedComments = [...(cursor.owedComments ?? []).filter((o) => o.id !== c.item.id), { id: c.item.id, author: c.item.actor ?? "ghost", body: c.item.body.slice(0, 4000), at: c.item.at }].slice(-20);
        }
        await saveCursor(deps.stateDir, task.id, cursor);
        return { result: replan(changes) };
      }
      const scope = changes.some((c) => c.scope === "re_verify_partial") ? "re_verify_partial" : "in_place";
      const real = changes.filter((c) => !c.topLevel);
      const summaries = changes.map((c) => `${c.thread.path ?? "the PR"}: ${plain(c.item.body, 120)}`);
      const summary = changes.length === 1 ? summaries[0]! : `${changes.length} requests of one review: ${summaries.join("; ")}`.slice(0, 480);
      await line.say(`Fixing ${changes.length} review comment${changes.length === 1 ? "" : "s"}`);
      const fixed = await fix(
        {
          scopeRecords: changes.flatMap((c) => (c.scopeRecord ? [{ recordId: c.scopeRecord, threadId: c.thread.id, scope: c.scope as "in_place" | "re_verify_partial", ...(c.doubt ? { doubt: true } : {}) }] : [])),
          ids: changes.map((c) => c.thread.id),
          threads: changes.map((c) => c.instructable),
          replyable: real.map((c) => c.thread.id),
          scope,
          summary,
          postReplies: real.length > 0,
          quote: changes.length === 1 ? changes[0]!.quote : `${changes[0]!.quote} (and ${changes.length - 1} more of the same review)`,
          topLevel: changes.some((c) => c.topLevel),
          named: [...new Set(changes.flatMap((c) => c.named))],
        },
        pack,
      );
      if (fixed.moved) for (const c of changes) if (c.intentRecord) cursor.decisions = [...(cursor.decisions ?? []), { pack: "comment_intent", recordId: c.intentRecord, choice: "change_request", threadId: c.thread.id }];
      return fixed;
    };

    /**
     * A comment that was acted on is always answered: a review that went back to the planner, or a fix whose reply was left out or could not be posted, has
     * its threads here. They are answered in one round of the addressing pack, which reads what the branch does now; a thread it still leaves out is a
     * person's, said once. A thread someone answered or resolved meanwhile is left, and so is one the watch never acted on.
     */
    const answerOwed = async (pack: EvidencePack | null): Promise<Outcome> => {
      const candidates = Object.entries(cursor.threads).filter(([id, t]) => t.replies === 0 && !(cursor.forPerson ?? []).includes(id)).map(([id]) => id);
      const comments = cursor.owedComments ?? [];
      if (candidates.length === 0 && comments.length === 0) return {};
      const open = candidates.length > 0 ? await deps.github.prThreads(slug, number) : [];
      // The same rule as the address card's: a thread waits when one of the repository's people wrote after our last reply.
      // Not knowing who the machine is says nothing about the threads: they stay owed, and the card waits for the account to be put right.
      const mine = await self().catch((error: unknown) => {
        if (isFenced(error)) throw error;
        return messageOf(error);
      });
      if (typeof mine === "string") return { result: selfUnknownStop(mine, "review comments with no reply"), unread: true };
      const owed = awaitingAnswer(open.filter((t) => candidates.includes(t.id)), mine, await trustedBots());
      const tries = cursor.answerTries ?? {};
      const left = owed.filter((t) => (tries[t.id] ?? 0) > 0);
      if (left.length > 0) {
        cursor.forPerson = [...new Set([...(cursor.forPerson ?? []), ...left.map((t) => t.id)])];
        await saveCursor(deps.stateDir, task.id, cursor);
        return { result: escalated(noReplyReason(left), "other", { fault: "change", options: [BY_HAND] }) };
      }
      if (owed.length === 0 && comments.length === 0) return {};
      cursor.answerTries = { ...tries, ...Object.fromEntries(owed.map((t) => [t.id, 1])) };
      await saveCursor(deps.stateDir, task.id, cursor);
      const conversation = comments.map((c) => ({ id: c.id, path: null, line: null, comments: [{ author: c.author, body: c.body, at: c.at }] }));
      const count = owed.length + comments.length;
      await line.say(`Answering ${count} review comment${count === 1 ? "" : "s"}`);
      const out = await fix(
        {
          ids: owed.map((t) => t.id),
          threads: [...owed, ...conversation],
          replyable: owed.map((t) => t.id),
          scope: "in_place",
          summary: `answering ${count} review comment${count === 1 ? "" : "s"} that had no reply`,
          // A conversation comment is answered with the reply the pack wrote for it (conversationReply), and needs no change either.
          postReplies: true,
          quote: `${count} review comment${count === 1 ? "" : "s"} with no reply`,
          topLevel: comments.length > 0,
          named: [],
        },
        pack,
      );
      // Nothing was tried: the try is given back with the round.
      if (out.unread) cursor.answerTries = tries;
      else if (!out.result) cursor.owedComments = [];
      await saveCursor(deps.stateDir, task.id, cursor);
      return { ...out, moved: true };
    };

    /** One review event: classified, then acted on. */
    const handleActivity = async (a: PrActivity, pack: EvidencePack | null): Promise<Outcome> => {
      // Not knowing who the machine is says nothing about the item: it stays unread, and the card waits for the account to be put right.
      const mine = await self().catch((error: unknown) => {
        if (isFenced(error)) throw error;
        return messageOf(error);
      });
      if (typeof mine === "string") return { result: selfUnknownStop(mine, `${a.actor ?? "ghost"} ${a.kind}`), unread: true };
      if (isSelf(mine, a.actor)) return {};
      // Only the repo's own people, and the review bots a person trusted, drive a reply or a fix; a stranger's comment is noted and left, never an escalation (it must not page anyone).
      if (!TRUSTED.has(a.association ?? "") && !isTrustedBot(a.actor ?? "", await trustedBots())) {
        await note(`skipped a ${a.kind} from ${a.actor ?? "ghost"}: not a collaborator`);
        return {};
      }
      // An approving review with nothing to answer is noted, never asked about.
      if (a.kind === "review" && a.state === "APPROVED" && a.body.trim() === "") {
        await note(`${a.actor ?? "ghost"} approved`);
        return {};
      }
      // The words, not the markup: a review bot's HTML cut at 2000 characters can leave nothing a decision can read.
      const body = readableComment(a.body).slice(0, 2000);
      const event: ShipContext = { kind: "event", event: { actor: a.actor ?? "ghost", isBot: a.isBot, isMe: false, kind: a.kind === "review" ? "review" : "comment", state: a.state, body, url: a.url } };
      const label = `${a.actor ?? "ghost"} ${a.kind}: ${plain(body, 80)}`;
      // A person's word on the PR after an earlier event means that event drew activity.
      if (!a.isBot && TRUSTED.has(a.association ?? "")) for (const d of cursor.decisions ?? []) if (d.pack === "event_class") d.further = true;
      const cls = await judgeShip(fixDeps(), "event_class", event, task.repoPath);
      if (!cls.ok && cls.broken) return undecided(cls, "a review event", label);
      // Unsure: a review is never noise, so it is read the careful way, as a review comment.
      if (!cls.ok) await note(`event_class was not sure about ${label}: read as a review comment`);
      // Only two answers are accepted for an activity item; a label read through `eventClassOf` (an old stored one included).
      let klass = cls.ok ? eventClassOf(cls.choice) : "review_comment";
      if (klass !== "review_comment" && klass !== "noise") return { result: escalated(`a review event needs a person: ${label}`, "other", { fault: "unknown", options: [BY_HAND] }) };
      // A review that requests changes is never noise, whatever a model says: its words are read and answered (and the machine's own readiness blocks the merge).
      if (a.kind === "review" && a.state === "CHANGES_REQUESTED" && klass === "noise") klass = "review_comment";
      if (cls.ok && cls.recordId) cursor.decisions = [...(cursor.decisions ?? []), { pack: "event_class", recordId: cls.recordId, choice: klass }];
      // One row per classified item, by its kind and class (enum values, never the reviewer's words).
      cursor.lastEvent = { class: klass, at: now().toISOString() };
      await context.emit?.("ship.event", { kind: a.kind, class: klass }).catch(() => {});
      return klass === "noise" ? {} : handleComment(a, pack);
    };

    /** The items that are one piece of work: a review's summary and its inline comments (the REST `pull_request_review_id`); without one, the same author at the same moment. A lone comment is a piece of work of its own. */
    const pieceOf = (a: PrActivity): string => (a.reviewId ? `review:${a.reviewId}` : a.kind === "review_comment" ? `by:${(a.actor ?? "").toLowerCase()}@${a.at}` : a.id);

    /**
     * One piece of work: every item is read and judged (questions are answered as they come), then the change requests are fixed together in one round.
     * What is settled is returned, to be marked seen: an item that must stay unread (a decision that stopped the card, a ceiling, a failure that was not about it) is not,
     * and neither are the change requests collected before a stop, nor the items after it: they are read again when the card goes on.
     */
    const handleBatch = async (items: PrActivity[], pack: EvidencePack | null): Promise<{ result?: StageResult; moved?: boolean; settled: string[]; fenced?: true; failed?: unknown }> => {
      const settled: string[] = [];
      const changes: Change[] = [];
      /** The poll was stopped on the way and nothing was posted about it: it is read again. What was posted is settled, whatever was refused after: never said twice. */
      const before = () => ({ refused: tracked.refused, posted: tracked.did("replyToThread", "commentOnIssue") });
      const cutShort = (was: ReturnType<typeof before>) => tracked.refused > was.refused && tracked.did("replyToThread", "commentOnIssue") === was.posted;
      for (const a of items) {
        // A bot's review summary repeats its inline comments, which are in this piece and read one by one: read twice, the long summary is
        // judged as one big change request of its own. A person's summary is read: it can ask for more than the inline comments.
        if (a.kind === "review" && a.isBot && a.reviewId && items.some((i) => i.kind === "review_comment" && i.reviewId === a.reviewId)) {
          await note(`skipped the summary of ${a.actor ?? "ghost"}'s review: its inline comments are read one by one`);
          settled.push(a.id);
          continue;
        }
        // A throw about the item escalates once and the item is marked seen: it is not judged again every poll for two weeks. A failure that is not about
        // the item (GitHub or the network failed for a moment) leaves it unread and stops as the environment's: the watch reads it when the card goes on.
        const was = before();
        let failed: unknown;
        const out = await handleActivity(a, pack).catch(
          (error: unknown): Outcome => accountProblem(error) ? ((failed = error), { unread: true }) : isFenced(error) ? { unread: true } : (transientThrow(error) ? { result: transientStop(error, `${a.actor ?? "ghost"} ${a.kind}`), unread: true } : { result: escalated(`a review event could not be handled: ${postable(messageOf(error), 300)}`, "other", { fault: "harness", options: [] }) }),
        );
        if (cutShort(was)) return { settled, fenced: true };
        // No account to act as, or a repository that moved: the item waits, unread, with the reason on the card.
        if (failed !== undefined) return { settled, failed };
        if (out.change) {
          changes.push(out.change);
          continue;
        }
        if (!out.unread) settled.push(a.id);
        if (out.result) return { result: out.result, settled };
      }
      if (changes.length === 0) return { settled };
      const was = before();
      const fixed = await fixChanges(changes, pack);
      if (cutShort(was)) return { settled, fenced: true };
      if (!fixed.unread) settled.push(...changes.map((c) => c.item.id));
      return { ...(fixed.result ? { result: fixed.result } : {}), ...(fixed.moved ? { moved: true } : {}), settled };
    };

    /** A red CI on the head: the ci_watch pack says what kind of red, then a fix round, one re-run or a person. */
    const watchCi = async (head: string, pack: EvidencePack | null): Promise<Outcome> => {
      const checks = await gh.prChecks(slug, head);
      const failed = failedChecks(checks);
      const runIds = [...new Set(failed.map(ciRunIdOf).filter((id): id is string => Boolean(id)))].sort();
      if (failed.length === 0 || runIds.length === 0) return {};
      // A red is known by its head and its failed jobs' links: a re-run keeps the run id but its jobs get new ids, so its red is a new one even
      // when no poll saw the checks leave failure in between (PR #216: the re-run went queued to red between polls, and the watch said nothing
      // for half an hour instead of asking a person). A link-less check counts by its name.
      const jobs = [...new Set(failed.map((c) => c.link ?? c.name))].sort();
      const key = `${head}:${runIds.join(",")}:${jobs.join(",")}`;
      if (cursor.ciKey === key && !cursor.ciCycled) return {};
      cursor.ciKey = key;
      cursor.ciCycled = false;
      await saveCursor(deps.stateDir, task.id, cursor);
      // What kind of red this is: a typed decision on data (the job and the log's tail, flattened by the machine); only two are accepted: whether the base moved is a fact of the PR (`BEHIND`), which the poll reads before this.
      const flat = (text: string) => text.replace(/\s+/g, " ").trim();
      const detail = await ciContextOf(gh, slug, task.branch ?? "", checks, failed);
      const event: ShipContext = { kind: "event", event: { actor: "ci", isBot: true, isMe: false, kind: "ci", state: "failure", body: plain(failed.map((c) => c.name).join(", "), 500), url: null, job: plain(failed[0]!.name, 200), log: flat(detail.logs ?? "").slice(-4000) } };
      const cls = await judgeShip(fixDeps(), "event_class", event, task.repoPath);
      // A red nothing was decided about is read again when the card goes on: its key is forgotten.
      if (!cls.ok) {
        delete cursor.ciKey;
        await saveCursor(deps.stateDir, task.id, cursor);
        return undecided(cls, "a red CI", plain(failed[0]!.name, 120));
      }
      const klass = eventClassOf(cls.choice);
      if (cls.recordId) cursor.decisions = [...(cursor.decisions ?? []), { pack: "event_class", recordId: cls.recordId, choice: klass ?? cls.choice }];
      cursor.lastEvent = { class: klass ?? "noise", at: now().toISOString() };
      await context.emit?.("ship.event", { kind: "ci", class: klass ?? "noise" }).catch(() => {});
      if (klass === "ci_flaky") {
        const reruns = (await deps.policies.for(task.repoPath)).factory.verify.ci_flaky_reruns;
        if (cursor.ciReruns >= reruns) return { result: escalated(`CI is red again after ${reruns === 1 ? "one re-run" : `${reruns} re-runs`}: ${plain(failed[0]!.name, 120)}`, "other", { fault: "change", failing: plain(failed[0]!.name, 120), options: ["raise verify.ci_flaky_reruns in luna.yaml, or fix the failing check by hand, then approve"] }) };
        cursor.ciReruns++;
        await saveCursor(deps.stateDir, task.id, cursor);
        try {
          await gh.rerunFailedJobs(slug, runIds[0]!);
        } catch (error) {
          // The workflow runs again already (a re-run someone started, or jobs still running): the watch waits for its answer, and this re-run is not spent
          // (DISCOVER-308 escalated on GitHub's 403 "This workflow is already running").
          if (WORKFLOW_RUNNING.test(messageOf(error))) {
            cursor.ciReruns--;
            await saveCursor(deps.stateDir, task.id, cursor);
            await note("CI is red and looks like a flake; its workflow is already running again, so the watch waits for it");
            return {};
          }
          return { result: escalated(`CI looks like a flake but the re-run failed: ${postable(messageOf(error), 300)}`, "env_broken", { fault: "environment", options: ["run the watch again: the failed jobs are re-run"] }) };
        }
        await note("CI is red and looks like a flake: the failed jobs run again");
        return {};
      }
      if (klass !== "ci_real") return { result: escalated(`a red CI needs a person: ${plain(failed[0]!.name, 120)}`, "other", { fault: "change", failing: plain(failed[0]!.name, 120) }) };
      // A real failure: ci_watch only describes the fix (its findings); its own verdict is not read. `after: "ship"` tells the prompt so.
      await line.say(`Fixing CI: ${failed[0]!.name}`);
      const ran = await loop!.runPack("ci_watch", subContext(context, `ci-${slugId(key.slice(0, 12))}-${runIds[0]}`), { ci: { ...detail, after: "ship" } });
      const answer = ran.detail?.answer && typeof ran.detail.answer === "object" ? (ran.detail.answer as Record<string, unknown>) : {};
      // The pack stopped on purpose (infrastructure, or a cause beyond the diff): a person reads its reason and options, not a guess.
      if (ran.outcome === "escalated" && typeof ran.detail?.reason === "string" && ran.detail.reason !== "") {
        const options = Array.isArray(ran.detail.options) ? (ran.detail.options as unknown[]).filter((o): o is string => typeof o === "string").slice(0, 5).map((o) => plain(o, 300)) : [];
        return { result: escalated(plain(ran.detail.reason, 600), "other", { fault: "unknown", ...(options.length > 0 ? { options } : {}) }) };
      }
      if (ran.outcome !== "pass") return { result: escalated(`CI is red and its cause could not be read: ${plain(String(ran.detail?.error ?? ran.outcome), 300)}`, "other", { fault: "unknown", options: ["run the watch again: the failing check is read again"] }) };
      const summary = plain(String(answer.summary ?? ""), 400);
      const findings = Array.isArray(answer.findings) ? (answer.findings as Array<{ title?: unknown; body?: unknown }>).slice(0, 10).map((f) => `${plain(String(f.title ?? ""), 120)}: ${plain(String(f.body ?? ""), 300)}`) : [];
      const text = [summary, ...findings].filter(Boolean).join("\n");
      const synthetic = { id: "ci", path: null, line: null, comments: [{ author: "ci", body: text.slice(0, 3000), at: now().toISOString() }] };
      // A real failure is sized like any change.
      const ciShip: ShipContext = { kind: "comment", comment: { thread: { id: "ci", path: null, line: null, comments: [{ author: "ci", body: text.slice(0, 3000), at: now().toISOString() }] }, pack: { summary: pack?.summary ?? "", scenarios: (pack?.scenarios ?? []).map((s, i) => ({ id: `s${i + 1}`, text: s.text, result: s.result })), howToVerify: pack?.howToVerify ?? "" }, myReplies: 0 } };
      const sizedCi = await judgeShip(fixDeps(), "fix_scope", ciShip, task.repoPath);
      if (!sizedCi.ok) {
        delete cursor.ciKey;
        await saveCursor(deps.stateDir, task.id, cursor);
        return undecided(sizedCi, "a red CI", plain(summary, 200));
      }
      if (sizedCi.choice === "re_plan") return { result: replan([{ thread: ciShip.comment!.thread, quote: quoted(ciShip.comment!.thread) }], plain(failed[0]!.name, 120)) };
      if (sizedCi.choice !== "in_place" && sizedCi.choice !== "re_verify_partial") return { result: escalated(`a red CI needs a person: ${plain(summary, 200)}`, "other", { fault: "change", failing: plain(summary, 200) }) };
      return fix({ ...(sizedCi.recordId ? { scopeRecords: [{ recordId: sizedCi.recordId, threadId: "ci", scope: sizedCi.choice }] } : {}), ids: ["ci"], threads: [synthetic], scope: sizedCi.choice, summary: `CI: ${plain(summary || "a failing check", 120)}`, postReplies: false, quote: `CI: ${plain(summary, 200)}` }, pack);
    };

    /**
     * A rebase that stopped on conflicts is answered with a merge of the same base whose conflicts the addressing pack resolves (`mergeRound`),
     * at most `MERGE_ROUNDS_MAX` times per watch; null when there is no loop to run it, the rounds are spent or the base cannot be read, and the
     * caller asks a person as before. PR #214: a stacked docs card's rebase stopped on docs/api.md and waited for a person.
     */
    const mergeInstead = async (baseBranch: string | null, conflicts: string[], pack: EvidencePack | null, why: string): Promise<Outcome | { failed: string } | null> => {
      const wt = task.worktreePath;
      if (!loop || !wt || !baseBranch || !isBranchName(baseBranch)) return null;
      const run = runOf();
      const fetched = await run("git", [...HOST_GIT, ...deps.git.at(wt), "fetch", "--quiet", "--no-tags", "--end-of-options", "origin", `+refs/heads/${baseBranch}:refs/remotes/origin/${baseBranch}`]);
      if (fetched.code !== 0) return null;
      const tip = (await run("git", [...HOST_GIT, ...deps.git.at(wt), "rev-parse", "--verify", `refs/remotes/origin/${baseBranch}^{commit}`])).stdout.trim();
      if (!/^[0-9a-f]{40,64}$/.test(tip)) return null;
      // The rounds count failures on one tip of the base, never over the card's life: a parent that moves again is a new merge.
      if (cursor.mergeTip !== tip) cursor.merges = 0;
      cursor.mergeTip = tip;
      if ((cursor.merges ?? 0) >= MERGE_ROUNDS_MAX) {
        await saveCursor(deps.stateDir, task.id, cursor);
        return null;
      }
      cursor.merges = (cursor.merges ?? 0) + 1;
      await saveCursor(deps.stateDir, task.id, cursor);
      await note(conflicts.length > 0 ? `${why}; merging ${baseBranch} instead, the conflicts in ${conflicts.slice(0, 5).join(", ")} resolved by the addressing pack` : `${why}; merging ${baseBranch} in, its conflicts resolved by the addressing pack`);
      const out = await mergeRound(fixDeps(), context, { slug, number, base: { sha: tip, name: baseBranch }, label: String(cursor.merges), pack });
      // A merge that did not land leaves the person the same question as before, with why the merge did not answer it.
      if (!out.ok && out.result.detail?.escalation !== "head_moved") return { failed: plain(String(out.result.detail?.reason ?? "the merge did not land"), 300) };
      // A round that landed spent nothing: the next conflict gets its rounds again.
      if (out.ok) cursor.merges = 0;
      return { result: out.result };
    };
    /** The person's question after a stopped rebase, with what the merge round said when one ran. */
    const afterMerge = (said: string, merged: Outcome | { failed: string } | null): string => (merged && "failed" in merged ? `${said}; merging instead did not resolve it: ${merged.failed}` : said);

    /**
     * A stacked card's parent, read from facts (never a model): a parent that changed rebases the card onto its new tip (at most `STACK_REBASES_MAX`
     * times); a parent that merged moves the card onto the default branch and retargets its PR; a parent that is gone is a person's call. A rebase that
     * stops pushes nothing and asks a person, and the next run tries again. A parent the card was just given (`pending`) is rebased onto the same way, and the
     * PR is retargeted to it once the branch is pushed.
     */
    /** Aims the PR at a branch. GitHub locks the base of a PR that is part of one of its own stacks (422): the branch already holds what it must,
     *  so the lock is noted and the card goes on, its PR aimed where it was. Any other failure stays a failure. */
    const retarget = async (to: string): Promise<void> => {
      await gh.retargetPr(slug, number, to).catch(async (error: unknown) => {
        if (!/part of a stack/i.test(messageOf(error))) throw error;
        await note(`the PR stays aimed at its old base: GitHub locks the base of a PR that is part of a stack, so it was not moved to ${to}`);
      });
    };

    const watchStack = async (sf: NonNullable<ShipFacts["stack"]>, prBase: string, head: string, pack: EvidencePack | null, classes: ShipEventClass[]): Promise<Outcome> => {
      const stack = deps.stack!;
      const defaultBranch = sf.defaultBranch;
      const stuck = (why: string): Outcome => ({ result: escalated(why, "other", { verdict: "conflict_unresolvable", fault: "base", options: ["rebase the branch by hand and approve", "merge the default branch into the branch and approve"] }) });
      const wt = task.worktreePath;
      const branch = task.branch;
      const defaultOf = async (repoPath: string) => defaultBranch ?? (await stack.defaultBranch(repoPath, slug));
      // A parent that merged or went before the branch was ever rebased onto it: the branch holds none of its commits, so there is nothing to move.
      if (sf.pending && sf.parent.state !== "open" && sf.recordedBase === null) {
        await stack.clearBase?.(task.id);
        await note("the card it was to sit on is no longer open: it stays on the default branch");
        return {};
      }
      if (sf.parent.state === "gone") {
        // A person retargeted the PR to the default branch: the card has left its stack, and its diff is what the PR shows.
        if (defaultBranch && prBase === defaultBranch && wt && task.repoPath) {
          const done = await (stack.forget ?? deps.git.forgetBase)(runOf(), wt, task.repoPath, defaultOf);
          if (!done.ok) return stuck(`the card left its stack but its base could not be moved: ${plain(done.error, 200)}`);
          await stack.clearBase?.(task.id);
          delete cursor.stackGone;
          // The branch still carries the parent's commits, which nobody reviewed against the default branch: every approval and the pack from before this moment stop counting.
          cursor.unstacked = { head, at: now().toISOString() };
          await saveCursor(deps.stateDir, task.id, cursor);
          await note("the PR now targets the default branch: the card is no longer stacked");
          return { result: escalated("the card left its stack: a new review is needed because the change now includes its parent's commits", "head_moved", { refresh: "verify" }) };
        }
        if (cursor.stackGone === "gone") return {};
        cursor.stackGone = "gone";
        await saveCursor(deps.stateDir, task.id, cursor);
        return { result: escalated("the card this one is stacked on was archived or its PR closed unmerged; its commits are in this branch", "other", { options: ["archive this card", `rebase it by hand, retarget its PR to ${defaultBranch ?? "the default branch"} and approve`] }) };
      }
      if (!wt || !branch || !task.repoPath) return stuck("the task has no worktree to rebase");
      const settled = async (run: ReturnType<typeof runOf>, local: string, what: string): Promise<Outcome & { head?: string; pushed?: boolean }> => {
        const pushError = await pushBranch(deps.git, run, branch, wt, { force: true, lease: local });
        if (pushError) {
          await resetTo(deps.git, run, wt, local).catch(() => {});
          return { result: pushStop(pushError) };
        }
        const now2 = await headOfWorktree(deps.git, run, wt);
        if (pack && now2) {
          const stamped = await restampPack(fixDeps(), task.id, slug, number, pack, now2, null, { repoPath: task.repoPath ?? null, emit: context.emit });
          if (!stamped.ok) return { result: escalated(`${what} (${now2.slice(0, 7)}); ${stamped.reason}, so Evidence runs again`, "head_moved"), pushed: true };
        }
        cursor.published = now2 ? { sha: now2 } : cursor.published;
        return { moved: true, ...(now2 ? { head: now2 } : {}) };
      };
      if (classes.includes("parent_merged")) {
        const run = runOf();
        const local = await headOfWorktree(deps.git, run, wt);
        if (!local || local !== head) return { result: escalated("the worktree is not at the PR's head; the branch is not moved off its parent", "head_moved") };
        await line.say(`Rebasing onto ${defaultBranch ?? "the default branch"}`);
        const moved = await (stack.unstack ?? deps.git.unstack)(run, wt, task.repoPath, defaultOf);
        if (!moved.ok && moved.conflicts.length > 0) {
          // The parent's commits are on the default branch now: merging it is the same move, with the conflicts resolved, and the PR then aims there.
          const target = defaultBranch ?? (await defaultOf(task.repoPath));
          const merged = await mergeInstead(target, moved.conflicts, pack, "the parent merged and moving the branch onto the default branch stopped");
          if (merged && !("failed" in merged)) {
            if (merged.result?.detail?.escalation === "head_moved") {
              if (target && prBase !== target) await gh.retargetPr(slug, number, target).catch(() => {});
              // Off the stack, as `unstack` leaves a card: no parent's branch to follow, the merged default branch as its base.
              await deps.git.leaveStack(runOf(), wt);
              await stack.clearBase?.(task.id);
            }
            return merged;
          }
          return stuck(afterMerge(`the parent merged and moving the branch onto the default branch stops on: ${moved.conflicts.join(", ")}`, merged));
        }
        if (!moved.ok) return stuck(moved.conflicts.length > 0 ? `the parent merged and moving the branch onto the default branch stops on: ${moved.conflicts.join(", ")}` : `the parent merged and the branch could not be moved onto the default branch: ${plain(moved.error, 200)}`);
        const done = await settled(run, local, "the branch is moved onto the default branch");
        if (done.result) return done;
        // The PR is retargeted only now that the branch no longer carries the parent's commits on its head: a failed move leaves it aimed at the parent.
        if (defaultBranch && prBase !== defaultBranch) await retarget(defaultBranch);
        // The PR's own section, without the stacked line.
        const current = await gh.prFacts(slug, number).catch(() => null);
        if (current) {
          const recordedBase = await (stack.recordedBase ?? (async (path: string) => (await deps.git.stackOf(path)).sha))(wt).catch(() => null);
          const fresh = buildPr({ task: task as never, plan: approvedPlan(context.approvals), repoSlug: slug, extra: prExtraOf(context, { base: recordedBase, head: done.head ?? null }, await prTemplateOf(deps.git, task.repoPath ?? null)) }).body;
          await gh.updatePrBody(slug, number, mergePrSection(current.body ?? "", fresh)).catch(() => {});
        }
        await stack.clearBase?.(task.id);
        // The parent's branch goes only when the repository deletes merged branches and no other open card is stacked on it.
        const config = { ...FACTORY_DEFAULTS.ship.merge, ...((await deps.policies.for(task.repoPath)).factory?.ship?.merge ?? {}) };
        if (config.delete_branch && !(await (stack.hasChildren?.(sf.parent.id) ?? Promise.resolve(true)).catch(() => true))) await gh.deleteBranch(slug, sf.parent.branch).catch(() => {});
        await note(`the parent merged: the branch is on the default branch${done.head ? ` (${done.head.slice(0, 7)})` : ""} and its PR targets it`);
        return { moved: true };
      }
      if (sf.pending || classes.includes("parent_changed")) {
        if ((cursor.stackRebases ?? 0) >= STACK_REBASES_MAX) return stuck(`the parent changed again after the branch was rebased onto it ${STACK_REBASES_MAX} times`);
        const run = runOf();
        const local = await headOfWorktree(deps.git, run, wt);
        if (!local || local !== head) return { result: escalated("the worktree is not at the PR's head; the branch is not rebased", "head_moved") };
        cursor.stackRebases = (cursor.stackRebases ?? 0) + 1;
        await saveCursor(deps.stateDir, task.id, cursor);
        if (sf.pending) {
          const adopted = await (stack.adopt ?? deps.git.adoptParent)(run, wt, task.repoPath, sf.parent.branch, defaultOf);
          if (!adopted.ok) return stuck(`the branch could not be put on its new parent: ${plain(adopted.error, 200)}`);
        }
        // For a parent just given: only once the branch is on it and pushed does the PR aim there, and may what waited for it start.
        const landed = async (): Promise<void> => {
          if (!sf.pending) return;
          if (prBase !== sf.parent.branch) await retarget(sf.parent.branch);
          await stack.restacked?.(task.id);
        };
        await line.say(`Rebasing onto ${sf.parent.branch}`);
        const result = await (stack.rebase ?? deps.git.rebaseOntoBase)(run, wt, task.repoPath, defaultOf);
        if (!result.ok && result.conflicts.length > 0) {
          const merged = await mergeInstead(sf.parent.branch, result.conflicts, pack, "the parent changed and the rebase stopped on a conflict");
          if (merged && !("failed" in merged)) {
            if (!merged.result || merged.result.detail?.escalation === "head_moved") await landed();
            return merged;
          }
          return stuck(afterMerge(`the parent changed and the rebase stops on: ${result.conflicts.join(", ")}`, merged));
        }
        if (!result.ok) return stuck(result.conflicts.length > 0 ? `the parent changed and the rebase stops on: ${result.conflicts.join(", ")}` : `the parent changed and the branch could not be rebased: ${plain(result.error, 200)}`);
        const done = await settled(run, local, "the branch is rebased onto its parent");
        if (done.result) {
          if (done.pushed) await landed();
          return done;
        }
        await landed();
        await note(`rebased onto the parent's new tip${done.head ? ` (${done.head.slice(0, 7)})` : ""}`);
        return { moved: true };
      }
      return {};
    };

    /** The base moved and the PR conflicts: rebase (or merge, when the rebase stops), push with a lease, re-stamp the pack. A PR that conflicts cannot merge, so
     *  each new conflict gets its rounds; only `MERGE_ROUNDS_MAX` rounds in a row that clear nothing go to a person. */
    const watchConflict = async (head: string, pack: EvidencePack | null): Promise<Outcome> => {
      const failedRound = async (why: string): Promise<Outcome> => {
        cursor.conflictFails = (cursor.conflictFails ?? 0) + 1;
        await saveCursor(deps.stateDir, task.id, cursor);
        return { result: escalated(why, "other", { verdict: "conflict_unresolvable", fault: "base", options: ["rebase the branch by hand and approve", "merge the default branch into the branch and approve"] }) };
      };
      const stuck = (why: string): Outcome => ({ result: escalated(why, "other", { verdict: "conflict_unresolvable", fault: "base", options: ["rebase the branch by hand and approve", "merge the default branch into the branch and approve"] }) });
      // A repository that allows no rebase keeps every conflict for a person.
      if ((await deps.policies.for(task.repoPath)).factory.verify.auto_rebase === 0) return stuck("the branch conflicts with the default branch after 0 rebases (verify.auto_rebase)");
      if ((cursor.conflictFails ?? 0) >= MERGE_ROUNDS_MAX) return stuck(`the branch still conflicts with the default branch after ${MERGE_ROUNDS_MAX} rounds that did not clear it`);
      const wt = task.worktreePath;
      const branch = task.branch;
      if (!wt || !branch) return stuck("the task has no worktree to rebase");
      const run = runOf();
      const local = await headOfWorktree(deps.git, run, wt);
      if (!local || local !== head) return { result: escalated("the worktree is not at the PR's head; the branch is not rebased", "head_moved") };
      // A PR aimed at another branch (a stacked PR whose base GitHub locked) conflicts with that branch, which GitHub compares it with: rebasing onto the
      // default branch moves nothing there. That base is merged in, its conflicts resolved, as the merge round does after a stopped rebase.
      const defaultName = await gh.defaultBranch(slug).catch(() => null);
      if (prBase && defaultName && prBase !== defaultName) {
        await line.say(`Merging ${prBase}`);
        const why = `the PR conflicts with its base ${prBase}`;
        const merged = await mergeInstead(prBase, [], pack, why);
        if (merged && !("failed" in merged)) {
          if (!merged.result) cursor.conflictFails = 0;
          return merged;
        }
        return await failedRound(afterMerge(why, merged));
      }
      cursor.rebases++;
      await saveCursor(deps.stateDir, task.id, cursor);
      // The default branch is GitHub's answer for the slug, never the branch the user's checkout is on.
      const rebase = loop?.rebase ?? ((r, w, repo) => deps.git.rebaseOntoDefault(r, w, repo, () => gh.defaultBranch(slug).catch(() => null)));
      await line.say(`Rebasing onto ${prBase ?? "the default branch"}`);
      const result = await rebase(run, wt, task.repoPath ?? wt);
      if (!result.ok && result.conflicts.length > 0) {
        const base = (await gh.prFacts(slug, number).catch(() => null))?.baseRefName ?? null;
        const merged = await mergeInstead(base, result.conflicts, pack, "the default branch moved and the rebase stopped on a conflict");
        if (merged && !("failed" in merged)) {
          if (!merged.result) cursor.conflictFails = 0;
          return merged;
        }
        return await failedRound(afterMerge(`the default branch moved and the rebase stops on: ${result.conflicts.join(", ")}`, merged));
      }
      if (!result.ok) return await failedRound(result.conflicts.length > 0 ? `the default branch moved and the rebase stops on: ${result.conflicts.join(", ")}` : `the branch conflicts with the default branch and could not be rebased: ${result.error}`);
      const pushError = await pushBranch(deps.git, run, branch, wt, { force: true, lease: local });
      if (pushError) {
        await resetTo(deps.git, run, wt, local).catch(() => {});
        return { result: pushStop(pushError) };
      }
      const now2 = await headOfWorktree(deps.git, run, wt);
      if (pack && now2) {
        const stamped = await restampPack(fixDeps(), task.id, slug, number, pack, now2, null, { repoPath: task.repoPath ?? null, emit: context.emit });
        if (!stamped.ok) return { result: escalated(`the branch is rebased (${now2.slice(0, 7)}); ${stamped.reason}, so Evidence runs again`, "head_moved") };
      }
      cursor.published = now2 ? { sha: now2 } : cursor.published;
      // A rebase that moved the head cleared the conflict; one that left it where it was did nothing (GitHub had not caught up, or the base did not
      // move): rounds like that in a row go to a person, so a conflict GitHub keeps showing never loops.
      cursor.conflictFails = now2 && now2 !== local ? 0 : (cursor.conflictFails ?? 0) + 1;
      await note(`rebased onto the default branch${now2 ? ` (${now2.slice(0, 7)})` : ""}`);
      return { moved: true };
    };

    /** The base moved: rebase while the rebases allowed last; after that the card keeps waiting and the checklist says so. */
    const baseMoved = async (head: string, pack: EvidencePack | null): Promise<Outcome> => {
      const allowed = (await deps.policies.for(task.repoPath)).factory.verify.auto_rebase;
      if (cursor.rebases >= allowed) {
        await note("waiting: the base branch moved and the rebases allowed are spent");
        return {};
      }
      return watchConflict(head, pack);
    };

    /** A stale head, proved once: rebase when the base moved and `verify.auto_rebase` allows (the rebase pushes with a lease and re-stamps the pack), run the project's checks, keep `cursor.reverified`. Failing checks, or a moved base with no rebase left, go to a person. */
    const reverifyStale = async (head: string, pack: EvidencePack | null, baseMoved_: boolean): Promise<Outcome> => {
      const stale = (why: string, extra: Record<string, unknown> = {}): Outcome => ({ result: escalated(`the head is stale: ${why}`, "other", extra) });
      let current = head;
      if (baseMoved_) {
        const allowed = (await deps.policies.for(task.repoPath)).factory.verify.auto_rebase;
        if (cursor.rebases >= allowed) return stale("the base branch moved and the rebases allowed are spent, so it cannot be proved on a current base");
        const out = await watchConflict(head, pack);
        if (out.result) return out;
        const wt = task.worktreePath;
        current = (wt ? await headOfWorktree(deps.git, runOf(), wt) : null) ?? head;
      }
      if (!loop!.checks) return stale("no checks runner is wired to prove it");
      // On a fresh workspace made from the card's at the head (wave 11a): never in the card's own folder, which a container may have written. `since` is the head itself, an empty delta, which the runner reads as "every check".
      const wt = task.worktreePath;
      const branch = task.branch;
      const freshLoop = loop!.fresh;
      const fresh = freshLoop && wt && branch ? await freshLoop.make(wt, branch, `${context.runId}-stale-${current.slice(0, 7)}`).catch(() => null) : null;
      if (freshLoop && !fresh) return stale("a fresh workspace could not be made to prove it");
      if (fresh && fresh.commit !== current) {
        await freshLoop!.remove(fresh.path).catch(() => {});
        return stale("the fresh workspace is not at the PR's head, so the checks would prove another commit");
      }
      const checkContext = fresh ? { ...context, task: { ...task, worktreePath: fresh.path } } : context;
      let checked: StageResult;
      try {
        checked = await loop!.checks(subContext(checkContext, `stale-${current.slice(0, 7)}`), current);
      } finally {
        if (fresh) await freshLoop!.remove(fresh.path).catch(() => {});
      }
      if (checked.outcome !== "pass") {
        const detail = checked.detail ?? {};
        const findings = Array.isArray(detail.findings) ? (detail.findings as Array<{ title?: unknown; body?: unknown }>).slice(0, 10).map((f) => ({ title: plain(String(f.title ?? ""), 120), body: plain(String(f.body ?? ""), 300) })) : [];
        return stale(`the checks failed over the change (${plain(String(detail.error ?? detail.reason ?? checked.outcome), 300)})`, { findings });
      }
      cursor.reverified = { sha: current, at: now().toISOString() };
      await saveCursor(deps.stateDir, task.id, cursor);
      await note(`the head was ${cursor.reverified.sha.slice(0, 7)} for more than the stale limit: the checks ran over the change and passed`);
      return { moved: true };
    };

    /** GitHub blocks the merge and nothing else does: code scanning may wait for results on a merge commit no scan ran on (the base moved after the scans), and
     *  no workflow runs again until the branch changes. Then GitHub's Update branch, at this head and once for it, starts the scans on a new merge commit. */
    const updateForStaleScan = async (mergeState: string, head: string | null, blockers: readonly string[]): Promise<void> => {
      if (mergeState !== "BLOCKED" || blockers.length !== 1 || !head || cursor.scanUpdatedAt === head) return;
      if ((await gh.codeScanningStale(slug, number).catch(() => null)) !== true) return;
      cursor.scanUpdatedAt = head;
      await saveCursor(deps.stateDir, task.id, cursor);
      const failed = await gh.updatePrBranch(slug, number, head).then(() => null, (error: unknown) => messageOf(error));
      await note(failed === null
        ? "GitHub blocks the merge on code scanning results for a merge commit no scan ran on: the PR's branch was updated from its base, so the scans run again"
        : `GitHub blocks the merge on code scanning results for a merge commit no scan ran on, and updating the branch from its base failed: ${plain(failed, 200)}`);
    };

    /** Fetches the PR's branch and resets the worktree to its head; true once the worktree is there. */
    const followPrHead = async (wt: string, branch: string, head: string): Promise<boolean> => {
      if (!isBranchName(branch)) return false;
      const run = runOf();
      const fetched = await run("git", [...HOST_GIT, ...deps.git.at(wt), "fetch", "--quiet", "--no-tags", "--end-of-options", "origin", `+refs/heads/${branch}:refs/remotes/origin/${branch}`]);
      if (fetched.code !== 0) return false;
      if ((await run("git", [...HOST_GIT, ...deps.git.at(wt), "cat-file", "-e", `${head}^{commit}`])).code !== 0) return false;
      await resetTo(deps.git, run, wt, head);
      const now = await headOfWorktree(deps.git, run, wt);
      if (now === head) await note(`the worktree follows the PR's head (${head.slice(0, 7)}), pushed from outside the machine`);
      return now === head;
    };

    /** One poll: a result that ends the watch, or null to look again. */
    const poll = async (): Promise<StageResult | null> => {
      const state = await gh.prMerged(slug, number);
      if (state.merged) {
        const elsewhere = await mergedIntoOther({ ...deps, github: gh }, slug, number, task.repoPath);
        if (elsewhere) return { outcome: "fail", detail: { prClosed: true, mergedInto: elsewhere } };
        if (task.repoPath) deps.onMerged?.(task.repoPath);
        await settle().catch(() => {});
        return { outcome: "pass", detail: { merged: { sha: state.mergedSha, at: state.mergedAt, by: cursor.mergeRequested || cursor.queued ? "machine" : "person" }, prUrl: url, number } };
      }
      if (state.state === "closed") {
        // GitHub's own `closed` state, never a comment's word: the pipeline archives the card (`pr_closed`).
        return { outcome: "fail", detail: { prClosed: true } };
      }
      const facts = await readShipFacts({ ...deps, github: gh }, context, { slug, number }, cursor, now, teamCache);
      if (!facts) {
        await note("GitHub shows no such PR right now; waiting");
      } else {
        const { pr, head, pack, readiness } = facts;
        prBase = pr.baseRef;
        // The board's view of this poll: the checklist and the merge rule's answer, saved with the cursor below.
        cursor.view = viewSnapshot(facts, now().toISOString());
        if (pack && head && pack.commitSha !== head) {
          // Evidence makes the pack at the worktree's head: a worktree still on the pack's commit while the PR moved (a push from elsewhere) would give the
          // same pack again, and the card would go round. It is moved to the PR's head first; what it holds is the pack's commit, already on GitHub.
          const wt = task.worktreePath;
          const local = wt ? await headOfWorktree(deps.git, runOf(), wt) : null;
          if (wt && task.branch && local === pack.commitSha && !(await followPrHead(wt, task.branch, head))) {
            return {
              outcome: "escalated",
              detail: { escalation: "other", reason: `the PR head moved to ${head.slice(0, 7)} outside the machine, and the card's worktree (${local.slice(0, 7)}) could not be moved to it, so Evidence would show the old commit`, options: [] },
            };
          }
          return {
            outcome: "escalated",
            detail: { escalation: "head_moved", reason: `the PR head moved after the evidence pack (${pack.commitSha.slice(0, 7)} → ${head.slice(0, 7)}): Evidence runs again`, options: [] },
          };
        }
        // The classes facts decide: one `ship.event` per change; freeze and blocked_by_other_pr are items on the checklist and the watch waits.
        const classes = facts.events;
        const before = cursor.lastEvents ?? [];
        for (const c of classes) if (!before.includes(c)) {
          cursor.lastEvent = { class: c, at: now().toISOString() };
          await context.emit?.("ship.event", { kind: c === "parent_merged" || c === "parent_changed" ? "stack" : "poll", class: c }).catch(() => {});
        }
        cursor.lastEvents = classes;
        // A checks run that left failure and came back is a new red even under the same run id.
        if (loop && pr.checks.state !== "failure") cursor.ciCycled = true;

        // Review activity: with the loop, each new item is judged and acted on; without it, recorded and noted.
        let moved = false;
        // Readiness was read before the activity: whatever was handled, the merge waits for the next poll.
        let handled = false;
        if (loop) {
          // A failure here ends the poll (and the merge with it): nothing is merged past activity that was not read.
          const fresh = (await gh.prActivity(slug, number, cursor.since)).filter((a) => !cursor.seen.includes(a.id));
          handled = fresh.length > 0;
          const seenNow = new Set<string>();
          const pieces = new Map<string, PrActivity[]>();
          for (const a of fresh) pieces.set(pieceOf(a), [...(pieces.get(pieceOf(a)) ?? []), a]);
          for (const piece of pieces.values()) {
            const out = await handleBatch(piece, pack);
            if (out.settled.length > 0) {
              for (const id of out.settled) seenNow.add(id);
              cursor.seen = [...cursor.seen, ...out.settled].slice(-SEEN_CAP);
              // `since` moves only past what is settled from the oldest item on: an item still unread, or one that came after it, is never skipped.
              let settledUpTo = 0;
              while (settledUpTo < fresh.length && seenNow.has(fresh[settledUpTo]!.id)) settledUpTo++;
              const firstOpen = fresh[settledUpTo]?.at;
              let last = settledUpTo - 1;
              while (last >= 0 && firstOpen !== undefined && fresh[last]!.at >= firstOpen) last--;
              if (last >= 0) cursor.since = fresh[last]!.at || cursor.since;
              await saveCursor(deps.stateDir, task.id, cursor);
            }
            if (out.fenced) throw new FencedError();
            if (out.failed !== undefined) throw out.failed;
            if (out.result) return out.result;
            if (out.moved) {
              moved = true;
              break;
            }
          }
          // Only once everything new was read: a thread with a new comment is that comment's to answer.
          if (!moved && !handled && head) {
            const out = await answerOwed(pack);
            if (out.result) return out.result;
            moved = out.moved ?? false;
          }
          if (!moved && facts.stack && deps.stack && head) {
            const out = await watchStack(facts.stack, pr.baseRef, head, pack, classes);
            if (out.result) return out.result;
            moved = out.moved ?? false;
          }
          if (!moved && classes.includes("conflict") && head) {
            const out = await watchConflict(head, pack);
            if (out.result) return out.result;
            moved = out.moved ?? false;
          } else if (!moved && classes.includes("base_moved") && head) {
            const out = await baseMoved(head, pack);
            if (out.result) return out.result;
            moved = out.moved ?? false;
          }
          if (!moved && pr.checks.state === "failure" && head) {
            const out = await watchCi(head, pack);
            if (out.result) return out.result;
            moved = out.moved ?? false;
          }
        } else {
          const activity = (await gh.prActivity(slug, number, cursor.since).catch(() => [])).filter((a) => !cursor.seen.includes(a.id));
          if (activity.length > 0) {
            cursor.seen = [...cursor.seen, ...activity.map((a) => a.id)].slice(-SEEN_CAP);
            cursor.since = activity.at(-1)!.at || cursor.since;
            await note(`${activity.length} new item${activity.length === 1 ? "" : "s"} on the PR: ${activity.map((a) => `${a.actor ?? "ghost"} ${a.kind}`).join(", ")}`);
          }
        }

        // The quiet clock: anything that happened on the PR starts the period again; a reminder and an escalation are said once per period, with fixed words.
        {
          const sig = [head ?? "", pr.checks.state, cursor.fixRounds, cursor.seen.at(-1) ?? ""].join("|");
          if (cursor.activitySig !== undefined && cursor.activitySig !== sig) {
            cursor.lastActivityAt = now().toISOString();
            cursor.remindedAt = null;
            cursor.escalatedAt = null;
          }
          cursor.activitySig = sig;
          const ship = (await deps.policies.for(task.repoPath)).factory.ship;
          const due = shipSla({ lastActivityAt: cursor.lastActivityAt!, remindedAt: cursor.remindedAt ?? null, escalatedAt: cursor.escalatedAt ?? null, now: now(), reminderDays: ship.sla.reminder_days, escalateDays: ship.sla.escalate_days });
          if (due === "remind") {
            cursor.remindedAt = now().toISOString();
            await context.emit?.("sla.reminder", { gate: "awaiting_ship", quietDays: quietDays(cursor.lastActivityAt!, now()) }).catch(() => {});
          } else if (due === "escalate") {
            cursor.escalatedAt = now().toISOString();
            await context.emit?.("sla.escalated", { gate: "awaiting_ship", afterDays: ship.sla.escalate_days, to: facts.releaseOwners }).catch(() => {});
          }
        }
        // A head older than `ship.stale_days` is proved again once: the base is brought up if it moved (while rebases last), the project's checks run, and the clock starts over.
        if (loop && !moved && !handled && head && readiness.checklist.some((i) => i.id === "stale" && !i.ok)) {
          const out = await reverifyStale(head, pack, classes.includes("base_moved") || classes.includes("conflict"));
          if (out.result) return out.result;
          moved = out.moved ?? false;
        }
        if (readiness.ready && !cursor.readyNoted) {
          cursor.readyNoted = true;
          await context.emit?.("ship.ready", {}).catch(() => {});
        }
        if (moved || handled) {
          // The head moved this poll: what was judged ready is not what is there now. The next poll reads it again.
        } else if (cursor.queued) {
          // In the merge queue: the queue merges it; `shipping` waits for it.
          await saveCursor(deps.stateDir, task.id, cursor);
          return { outcome: "pass", detail: { queued: true, prUrl: url, number } };
        } else if (readiness.canAutoMerge && head) {
          // The watch does not merge: it says the merge is due, at this head. `shipping` reads the facts again and merges.
          await saveCursor(deps.stateDir, task.id, cursor);
          return { outcome: "pass", detail: { ready: { head }, prUrl: url, number } };
        } else if (readiness.needsShipApproval && head && pack) {
          // Ready, and a person must say "safe to release now?" for this head. The gate opens after review and CI, never before.
          await saveCursor(deps.stateDir, task.id, cursor);
          await context.emit?.("ship.approval_needed", {}).catch(() => {});
          const classified = (await deps.latestFinish?.(task.id, "verifying").catch(() => null))?.detail?.classified;
          const records = (Array.isArray(classified) ? classified : []).flatMap((row: { recordId?: unknown }) => (typeof row?.recordId === "string" ? [row.recordId] : []));
          return {
            outcome: "needs_input",
            detail: {
              gate: "ship_approval",
              head,
              prUrl: url,
              number,
              risk: facts.risk,
              checklist: readiness.checklist,
              question: "safe to release now?",
              releaseOwners: facts.releaseOwners,
              evidence: { format: pack.format, summary: pack.summary, media: pack.media.map((m) => ({ label: m.label, url: m.url })), commitSha: pack.commitSha, risk: pack.risk, ...(pack.video ? { video: pack.video } : {}) },
              ...(records.length > 0 ? { decisions: { finding_classify: records } } : {}),
            },
          };
        } else if (!readiness.ready) {
          const text = blockersText(readiness.blockers);
          await updateForStaleScan(pr.mergeState, head, readiness.blockers);
          await waiting(false, text);
          if (text !== cursor.lastBlockers) {
            cursor.lastBlockers = text;
            await note(`waiting: ${text}`);
          }
        } else {
          // Ready, but not for the machine to merge: a person has to.
          await waiting(true, readiness.reason);
          if (cursor.lastBlockers !== readiness.reason) {
            cursor.lastBlockers = readiness.reason;
            await context.emit?.("ship.approval_needed", {}).catch(() => {});
            await note(readiness.reason);
          }
        }
        await saveCursor(deps.stateDir, task.id, cursor);
      }
      return null;
    };

    /** A poll that was stopped is undone where nothing came of it: what it had only meant to do is still to do, and what was settled or went out stays so. */
    const undo = async (was: ShipCursor): Promise<void> => {
      const { seen, since } = cursor;
      if (tracked.did("replyToThread", "commentOnIssue", "resolveThread", "rerunFailedJobs", "push", "retargetPr", "updatePrBody", "updateComment", "markPrReady", "updatePrBranch") === 0) cursor = { ...was, seen, since };
      if (tracked.did("rerunFailedJobs") === 0) cursor.ciReruns = was.ciReruns;
      if (tracked.did("push") === 0) Object.assign(cursor, { rebases: was.rebases, merges: was.merges, mergeTip: was.mergeTip, conflictFails: was.conflictFails, stackRebases: was.stackRebases });
      if (tracked.did("rerunFailedJobs", "push") === 0) Object.assign(cursor, { ciKey: was.ciKey, ciCycled: was.ciCycled, stackGone: was.stackGone });
      await saveCursor(deps.stateDir, task.id, cursor);
    };

    for (;;) {
      if (signal.aborted) return { outcome: "fail", detail: { error: "aborted" } };
      if (now().getTime() - Date.parse(cursor.startedAt!) > maxWaitMs) {
        const days = Math.round(maxWaitMs / DAY_MS);
        return { outcome: "escalated", detail: { escalation: "other", reason: `the PR has waited ${days} days`, options: [] } };
      }
      begin();
      const was = structuredClone(cursor);
      let ended: StageResult | null = null;
      try {
        ended = await poll();
      } catch (error) {
        if (!isFenced(error)) await note(`could not read the PR: ${messageOf(error)}`);
      } finally {
        await line.done();
      }
      if (tracked.refused > 0) await undo(was);
      else if (ended) return ended;
      await sleep(deps.pollMs ?? (await deps.policies.for(task.repoPath)).factory.ship.poll_minutes * 60_000);
    }
  };
}
