// A task's pull request as the task page reads it: which PR the card has, and its facts now (merged and closed ones too).
// Read-only: it asks GitHub and decides nothing. A PR that cannot be read is null and a problem, never an error for the whole detail.
import type { PrDetail, PrLink, ShipView, TaskPr, TaskProblem } from "@hardness/contracts";

import { parseRepo } from "../domain/github-routing.ts";
import type { TaskRow } from "../domain/task.ts";

/** What it reads from GitHub: the PR desk's detail and branch lookup. */
export interface TaskPrReader {
  detail(repo: string, number: number): Promise<PrDetail>;
  lookup(repo: string, branch: string): Promise<PrLink | null>;
}

/** The facts of the card it looks in, besides GitHub. */
export interface TaskPrFacts {
  task: Pick<TaskRow, "repo" | "branch" | "session">;
  /** The card's logged events, oldest first (only `stage.pr.opened` is read). */
  events: ReadonlyArray<{ kind: string; payload: Record<string, unknown> }>;
  ship: Pick<ShipView, "pr" | "autoMerge" | "fixRounds"> | null;
}

export interface TaskPrAnswer {
  pr: TaskPr | null;
  problems: TaskProblem[];
}

const CHECKS = { none: "none", pending: "pending", success: "passing", failure: "failing" } as const;
const REVIEW = { APPROVED: "approved", CHANGES_REQUESTED: "changes_requested", REVIEW_REQUIRED: "review_required" } as const;
const MERGEABLE = { MERGEABLE: "mergeable", CONFLICTING: "conflicting", UNKNOWN: "unknown" } as const;

const slugOf = (address: string): string | null => parseRepo(address)?.slug ?? null;

/** The PR the card names, in the order of how sure each source is: the ship watch's (live), the session's, the last one the machine opened (a merged PR is still there). */
function named({ task, events, ship }: TaskPrFacts): { repo: string; number: number } | null {
  if (ship) return { repo: ship.pr.slug, number: ship.pr.number };
  const slug = task.repo ? slugOf(task.repo) : null;
  if (task.session?.pr) {
    const repo = slugOf(task.session.pr.repo);
    if (repo) return { repo, number: task.session.pr.number };
  }
  const opened = events.findLast((e) => e.kind === "stage.pr.opened" && Number.isInteger(e.payload.number));
  return slug && opened ? { repo: slug, number: opened.payload.number as number } : null;
}

export async function taskPr(reader: TaskPrReader | undefined, facts: TaskPrFacts): Promise<TaskPrAnswer> {
  const problem = (message: string): TaskPrAnswer => ({ pr: null, problems: [{ code: "pr_unreadable", message }] });
  try {
    let ref = named(facts);
    if (!ref && reader && facts.task.branch && facts.task.repo) {
      const slug = slugOf(facts.task.repo);
      const found = slug ? await reader.lookup(slug, facts.task.branch) : null;
      if (slug && found) ref = { repo: slug, number: found.number };
    }
    if (!ref) return { pr: null, problems: [] };
    if (!reader) return problem(`this machine cannot read ${ref.repo}#${ref.number}: it has no GitHub connection`);
    const detail = await reader.detail(ref.repo, ref.number);
    const { facts: pr } = detail;
    return {
      pr: {
        repo: detail.repo,
        number: detail.number,
        url: pr.url,
        state: detail.state,
        draft: pr.isDraft,
        headRef: pr.headRef,
        baseRef: pr.baseRef,
        checks: { state: CHECKS[pr.checks.state], passed: pr.checks.passed, total: pr.checks.total, failed: pr.checks.failed.map((check) => check.name) },
        reviewDecision: pr.reviewDecision ? REVIEW[pr.reviewDecision] : "none",
        mergeable: MERGEABLE[pr.mergeable],
        unresolvedThreads: pr.unresolvedThreads,
        autoMerge: facts.ship ? facts.ship.autoMerge.allowed : null,
        fixRounds: facts.ship ? facts.ship.fixRounds : null,
      },
      problems: [],
    };
  } catch (error) {
    return problem(`the pull request could not be read: ${error instanceof Error ? error.message : String(error)}`.slice(0, 300));
  }
}
