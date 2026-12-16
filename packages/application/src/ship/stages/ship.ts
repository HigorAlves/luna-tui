// The ship stage, the feature route's `shipping`: the merge and nothing else. The watch (ship-watch.ts, at `awaiting_ship`) says a
// merge is due; this stage decides again on GitHub's facts at that moment (the readiness script, the head GitHub shows now) and merges
// with the head's sha as the guard. What it records as merged is the merge commit GitHub reports, never the PR head. A PR that is not
// ready any more is handed back to the watch (`notReady`), and nothing in a PR comment, a review or a log can reach this stage.
import { accountProblem, githubFailure } from "./github-stop.ts";
import { FACTORY_DEFAULTS } from "@hardness/contracts";

import { renderCommitTemplate } from "@hardness/domain/ship";
import { type GitHub, messageOf } from "@application/shared/github.ts";
import type { StageContext, StageResult, StageRunner } from "@application/shared/ports.ts";
import { type ShipCursor, loadCursor, saveCursor } from "../ship-cursor.ts";
import { mergedIntoOther } from "../stack.ts";
import { type ShipFacts, type ShipMonitorDeps, readShipFacts, settleDecisions } from "./ship-monitor.ts";

/** How long the machine waits for the merge queue to merge a PR it queued, before the watch looks at it again. */
export const MERGE_QUEUE_WAIT_MS = 6 * 3_600_000;
/** Reads of the merge commit after a merge: GitHub can lag the merge it just made. */
const MERGE_READS = 3;
const MERGE_READ_PAUSE_MS = 1000;
const MERGE_ATTEMPTS = 2;
/** GitHub's words for a merge it holds until a required check or code scan has a result: not a failure, the PR is not ready yet. */
/** Code scanning's words for results it waits for on the PR's commits. */
const SCAN_RESULTS_AWAITED = /code scanning is waiting for results/i;
const WAITS_FOR_A_RESULT = /is waiting for results|required status check .{0,200} is expected|required status checks? (?:are|is) (?:pending|expected)/i;

export interface MergeDeps extends Pick<ShipMonitorDeps, "github" | "policies" | "evidence" | "truth" | "stateDir" | "sleep" | "now" | "readCodeowners" | "onMerged" | "stack" | "git" | "freezePort"> {
  /** Milliseconds between the merge's own reads (a queue wait). */
  pollMs: number;
  /** The facts of one poll; default `readShipFacts`. Tests inject one. */
  readFacts?: (context: StageContext, ref: { slug: string; number: number }, cursor: ShipCursor) => Promise<ShipFacts | null>;
  /** What the merge settles (the decisions waiting on the PR's outcome); default `settleDecisions`. */
  settle?: (taskId: string, cursor: ShipCursor, slug: string, number: number) => Promise<void>;
}

export function mergeRunner(deps: MergeDeps): StageRunner {
  const sleep = deps.sleep ?? ((ms: number) => new Promise<void>((resolve) => setTimeout(resolve, ms)));
  const now = deps.now ?? (() => new Date());
  const readFacts = deps.readFacts ?? ((context, ref, cursor) => readShipFacts(deps, context, ref, cursor, now));
  const settle = deps.settle ?? ((taskId, cursor, slug, number) => settleDecisions(deps, taskId, cursor, slug, number));
  const notReady = (reason: string): StageResult => ({ outcome: "fail", detail: { notReady: true, reason } });

  return async (context) => {
    const { task, signal } = context;
    const cursor = await loadCursor(deps.stateDir, task.id);
    // No cursor: nothing is being watched. The watch finds the PR itself.
    if (!cursor) return notReady("no PR is being watched");
    const { slug, number } = cursor.pr;
    const url = `https://github.com/${slug}/pull/${number}`;
    // The repository's `ship.merge`, read from the user's checkout (never the card's workspace).
    const policy = await deps.policies.for(task.repoPath);
    const config = { ...FACTORY_DEFAULTS.ship.merge, ...(policy.factory?.ship?.merge ?? {}) };
    /** Another open card is stacked on this one: its branch is the base of that PR, so it is never deleted (an unreadable answer counts as yes). */
    const hasChildren = async (): Promise<boolean> => (deps.stack?.hasChildren ? await deps.stack.hasChildren(task.id).catch(() => true) : false);
    const recorded = async (state: Awaited<ReturnType<GitHub["prMerged"]>>, note?: string, made?: { sha: string | null; method: string }): Promise<StageResult> => {
      // A merged card's repository gets its graph rebuilt at once.
      if (task.repoPath) deps.onMerged?.(task.repoPath);
      await settle(task.id, cursor, slug, number).catch(() => {});
      // A queue merge the machine asked for leaves the head branch for the queue; it goes now (never after a person's merge). Already gone is not an error.
      if (cursor.queued && config.delete_branch && task.branch && !(await hasChildren())) await deps.github.deleteBranch(slug, task.branch).catch(() => {});
      const sha = made?.sha ?? state.mergedSha ?? null;
      return { outcome: "pass", detail: { merged: { sha, at: state.mergedAt, by: cursor.mergeRequested || cursor.queued ? "machine" : "person", ...(made ? { method: made.method } : {}) }, prUrl: url, number, ...(note ? { note } : {}) } };
    };
    /** The PR's own state, read first and last: a merge a person made, a PR closed. Null when it is still open. */
    const ended = async (): Promise<StageResult | null> => {
      const state = await deps.github.prMerged(slug, number);
      if (state.merged) {
        const elsewhere = await mergedIntoOther(deps, slug, number, task.repoPath);
        // Merged into a branch that is not the default: not a ship, whoever merged it. The card's PR is closed.
        return elsewhere ? { outcome: "fail", detail: { prClosed: true, mergedInto: elsewhere } } : recorded(state);
      }
      // GitHub's own `closed` state, never a comment's word: the pipeline archives the card (`pr_closed`).
      if (state.state === "closed") return { outcome: "fail", detail: { prClosed: true } };
      return null;
    };
    /** Waits for the queue to merge what the machine queued: pass when it does, notReady (queue flag cleared) after the wait. */
    const queued = async (): Promise<StageResult> => {
      const began = now().getTime();
      let waited = 0;
      for (;;) {
        const result = await ended().catch(() => null);
        if (result) return result;
        if (signal.aborted) return { outcome: "fail", detail: { error: "aborted" } };
        if (waited >= MERGE_QUEUE_WAIT_MS || now().getTime() - began >= MERGE_QUEUE_WAIT_MS) {
          cursor.queued = false;
          await saveCursor(deps.stateDir, task.id, cursor);
          return notReady("the merge queue did not merge the PR in six hours");
        }
        await sleep(deps.pollMs);
        waited += deps.pollMs;
      }
    };

    try {
      const done = await ended();
      if (done) return done;
      if (cursor.queued) return await queued();
      const facts = await readFacts(context, { slug, number }, cursor);
      if (!facts) return notReady("GitHub shows no such PR right now");
      // Decided again on what GitHub shows now, at the head it shows now.
      if (!facts.readiness.canAutoMerge || !facts.head) return notReady(facts.readiness.reason);
      let mergeSha: string | null = null;
      for (let attempt = 1; ; attempt++) {
        try {
          cursor.mergeRequested = true;
          await saveCursor(deps.stateDir, task.id, cursor);
          const text = renderCommitTemplate(config.commit_template, { title: facts.pr.title, number, card: task.id.slice(0, 8), risk: facts.risk, url });
          const result = await deps.github.mergePr(slug, number, {
            sha: facts.head,
            method: config.method,
            queue: config.queue,
            deleteBranch: config.delete_branch && !(await hasChildren()),
            ...(text ? { title: text.title, message: text.message } : {}),
          });
          if (result && "queued" in result) {
            cursor.queued = true;
            await saveCursor(deps.stateDir, task.id, cursor);
            return await queued();
          }
          mergeSha = result && "merged" in result ? result.sha : null;
          break;
        } catch (error) {
          cursor.mergeRequested = false;
          await saveCursor(deps.stateDir, task.id, cursor);
          if (accountProblem(error)) return githubFailure(error);
          // Code scanning waits for results on the PR's merge commit: the scans ran on an older one (the base moved since), and no workflow runs again
          // until the branch changes. GitHub's Update branch, at this head, brings the base in and starts them; the watch then waits for the new results.
          if (SCAN_RESULTS_AWAITED.test(messageOf(error)) && facts.head) {
            const updated = await deps.github.updatePrBranch(slug, number, facts.head).then(() => null, (why: unknown) => messageOf(why));
            return notReady(updated === null ? `code scanning waited for results on a merge commit no workflow runs on; the PR's branch was updated from its base, so the scans run again` : `code scanning waits for results the scans will not give until the branch changes, and updating it from its base failed: ${updated.slice(0, 200)}`);
          }
          // A check or scan the rules require has no result yet: the watch waits for it and the merge is asked again, as for any PR not ready.
          if (WAITS_FOR_A_RESULT.test(messageOf(error))) return notReady(`GitHub holds the merge until a required result is in: ${messageOf(error).slice(0, 300)}`);
          if (attempt >= MERGE_ATTEMPTS) return { outcome: "escalated", detail: { escalation: "other", reason: `the merge failed twice: ${messageOf(error)}`, options: [] } };
          await sleep(deps.pollMs);
        }
      }
      // The merge commit GitHub reports (the merge's own answer, else the PR's `merge_commit_sha`); GitHub can lag, so a few reads. Never the PR head.
      let last = await deps.github.prMerged(slug, number);
      for (let read = 1; !mergeSha && !(last.merged && last.mergedSha) && read < MERGE_READS; read++) {
        await sleep(MERGE_READ_PAUSE_MS);
        last = await deps.github.prMerged(slug, number);
      }
      if (!last.merged) {
        if (task.repoPath) deps.onMerged?.(task.repoPath);
        return { outcome: "pass", detail: { merged: { sha: mergeSha, at: now().toISOString(), by: "machine", method: config.method }, prUrl: url, number, ...(mergeSha ? {} : { note: "GitHub did not report the merge commit" }) } };
      }
      return await recorded(last, mergeSha || last.mergedSha ? undefined : "GitHub did not report the merge commit", { sha: mergeSha, method: config.method });
    } catch (error) {
      return githubFailure(error);
    }
  };
}

/** The shipping stage when the real stages are not built (agents off): it merges nothing and passes, as the other stubs do. */
export const shipRunner = (_github: GitHub): StageRunner => async () => ({ outcome: "pass", detail: { note: "agents are off: nothing was merged" } });
