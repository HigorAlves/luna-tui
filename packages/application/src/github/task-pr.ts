// A task's pull request for the task page. Locally (`localPr`) it is what the machine already holds: the ship watch's PR, the session's, the last one it opened.
// Live (`LivePr`, `GET /tasks/:id/pr`) it is what GitHub says now, read lightly, within a time, cached, one read at a time per pull request and four at once.
// Read-only: it asks GitHub and decides nothing; a PR that cannot be read is null and a problem, never an error.
import type { PrFacts, PrLink, ShipView, TaskPr, TaskPrRef, TaskProblem, TaskPrView } from "@hardness/contracts";
import { TERMINAL } from "@hardness/contracts";

import { GITHUB_HOST, parseRepo } from "@hardness/domain/github";
import type { TaskRow } from "@hardness/domain/tasks";

/** What the live read asks of GitHub: the light facts of one PR (its facts and whether it merged), and the open PR of a branch. */
export interface LiveReader {
  facts(repo: string, number: number): Promise<{ state: "open" | "merged" | "closed"; facts: PrFacts }>;
  lookup(repo: string, branch: string): Promise<PrLink | null>;
}

/** The facts of the card it looks in. */
export interface TaskPrFacts {
  task: Pick<TaskRow, "repo" | "branch" | "session" | "state">;
  /** The card's logged events, oldest first (only the PR and merge ones are read). */
  events: ReadonlyArray<{ kind: string; payload: Record<string, unknown> }>;
  ship: Pick<ShipView, "pr" | "autoMerge" | "fixRounds"> | null;
}

const CHECKS = { none: "none", pending: "pending", success: "passing", failure: "failing" } as const;
const REVIEW = { APPROVED: "approved", CHANGES_REQUESTED: "changes_requested", REVIEW_REQUIRED: "review_required" } as const;
const MERGEABLE = { MERGEABLE: "mergeable", CONFLICTING: "conflicting", UNKNOWN: "unknown" } as const;
const MERGED_KINDS: ReadonlySet<string> = new Set(["ship.merged", "task.shipped", "session.pr_merged"]);

/** `owner/name` of a github.com address; never another host's. */
const slugOf = (address: string): string | null => {
  const named = parseRepo(address);
  return named && named.host === GITHUB_HOST ? named.slug : null;
};
const urlOf = (repo: string, number: number): string => `https://github.com/${repo}/pull/${number}`;

/** The PR the card names, in the order of how sure each source is: the ship watch's, the session's, the last one the machine opened. */
export function localPr({ task, events, ship }: TaskPrFacts): TaskPrRef | null {
  const merged = events.some((e) => MERGED_KINDS.has(e.kind));
  const headRef = task.branch ?? null;
  const ref = (repo: string, number: number, url: string, state: TaskPrRef["state"]): TaskPrRef => ({ repo, number, url, state: merged ? "merged" : state, headRef, baseRef: null });
  if (ship) return ref(ship.pr.slug, ship.pr.number, ship.pr.url, "open");
  if (task.session?.pr) {
    const repo = slugOf(task.session.pr.repo);
    if (repo) return ref(repo, task.session.pr.number, urlOf(repo, task.session.pr.number), task.session.pr.state);
  }
  const opened = events.findLast((e) => e.kind === "stage.pr.opened" && Number.isInteger(e.payload.number));
  const repo = task.repo ? slugOf(task.repo) : null;
  if (!opened || !repo) return null;
  const number = opened.payload.number as number;
  return ref(repo, number, typeof opened.payload.url === "string" ? opened.payload.url : urlOf(repo, number), "open");
}

export interface LivePrOptions {
  now?: () => number;
  /** The whole answer: after it the last value it has, else a problem. */
  timeoutMs?: number;
  /** One GitHub read: after it the read is let go, so a hung call never holds a place. */
  readMs?: number;
  /** Reads at once, for the whole machine. */
  concurrency?: number;
  /** How long an open PR's facts are kept, and a merged or closed one's. */
  openTtlMs?: number;
  doneTtlMs?: number;
}

type Light = Omit<TaskPr, "autoMerge" | "fixRounds">;
interface Held {
  value: Light;
  at: number;
}

const timed = <T>(work: Promise<T>, ms: number, said: string): Promise<T> =>
  new Promise<T>((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error(said)), ms);
    work.then(
      (value) => (clearTimeout(timer), resolve(value)),
      (error: unknown) => (clearTimeout(timer), reject(error)),
    );
  });

export class LivePr {
  private readonly held = new Map<string, Held>();
  private readonly branches = new Map<string, { number: number | null; at: number }>();
  private readonly flying = new Map<string, Promise<Light>>();
  private readonly waiting: Array<() => void> = [];
  private running = 0;
  private readonly o: Required<LivePrOptions>;

  constructor(
    private readonly reader: LiveReader | undefined,
    options: LivePrOptions = {},
  ) {
    this.o = { now: Date.now, timeoutMs: 4000, readMs: 10_000, concurrency: 4, openTtlMs: 45_000, doneTtlMs: 5 * 60_000, ...options };
  }

  async read(facts: TaskPrFacts): Promise<TaskPrView> {
    const problem = (message: string): TaskPrView => ({ pr: null, at: null, problems: [{ code: "pr_unreadable", message }] as TaskProblem[] });
    const iso = (ms: number) => new Date(ms).toISOString();
    // The whole answer takes `timeoutMs`, the branch lookup and the read together.
    const started = Date.now();
    const left = () => Math.max(1, this.o.timeoutMs - (Date.now() - started));
    let ref: { repo: string; number: number } | null = localPr(facts);
    try {
      if (!ref) ref = await this.byBranch(facts, left);
      if (!ref) return { pr: null, at: null, problems: [] };
      if (!this.reader) return problem(`this machine cannot read ${ref.repo}#${ref.number}: it has no GitHub connection`);
      const key = `${ref.repo}#${ref.number}`;
      const have = this.held.get(key);
      const withShip = (light: Light): TaskPr => ({ ...light, autoMerge: facts.ship ? facts.ship.autoMerge.allowed : null, fixRounds: facts.ship ? facts.ship.fixRounds : null });
      if (have && this.o.now() - have.at < (have.value.state === "open" ? this.o.openTtlMs : this.o.doneTtlMs)) return { pr: withShip(have.value), at: iso(have.at), problems: [] };
      try {
        const light = await timed(this.load(key, ref.repo, ref.number), left(), "GitHub did not answer in time");
        return { pr: withShip(light), at: iso(this.held.get(key)?.at ?? this.o.now()), problems: [] };
      } catch (error) {
        // The last thing it knew is better than nothing, and it says it is old.
        if (have) return { pr: withShip(have.value), at: iso(have.at), problems: [{ code: "pr_stale", message: `GitHub did not answer: these are the facts as last read at ${iso(have.at)}` }] };
        throw error;
      }
    } catch (error) {
      const message = error instanceof Error ? error.message : String(error);
      return problem(message === "GitHub did not answer in time" ? `GitHub did not answer in ${Math.round(this.o.timeoutMs / 1000)} s` : `the pull request could not be read: ${message}`.slice(0, 300));
    }
  }

  /** The open PR of the task's branch: only for a task that is not over, has a branch and has no PR, and whichever way it answers it is kept. */
  private async byBranch({ task }: TaskPrFacts, left: () => number): Promise<{ repo: string; number: number } | null> {
    const repo = task.repo ? slugOf(task.repo) : null;
    if (!this.reader || !repo || !task.branch || TERMINAL.has(task.state)) return null;
    const key = `${repo}#${task.branch}`;
    const seen = this.branches.get(key);
    if (seen && this.o.now() - seen.at < this.o.openTtlMs) return seen.number === null ? null : { repo, number: seen.number };
    const found = await timed(this.slot(() => this.reader!.lookup(repo, task.branch!)), left(), "GitHub did not answer in time");
    this.branches.set(key, { number: found?.number ?? null, at: this.o.now() });
    return found ? { repo, number: found.number } : null;
  }

  /** One read per pull request at a time: the callers that come meanwhile share it. */
  private load(key: string, repo: string, number: number): Promise<Light> {
    let flight = this.flying.get(key);
    if (!flight) {
      flight = this.slot(async () => {
        const { state, facts } = await this.reader!.facts(repo, number);
        const light: Light = {
          repo,
          number,
          url: facts.url,
          state,
          draft: facts.isDraft,
          headRef: facts.headRef,
          baseRef: facts.baseRef,
          checks: { state: CHECKS[facts.checks.state], passed: facts.checks.passed, total: facts.checks.total, failed: facts.checks.failed.map((check) => check.name) },
          reviewDecision: facts.reviewDecision ? REVIEW[facts.reviewDecision] : "none",
          mergeable: MERGEABLE[facts.mergeable],
          unresolvedThreads: facts.unresolvedThreads,
        };
        this.held.set(key, { value: light, at: this.o.now() });
        return light;
      }).finally(() => this.flying.delete(key));
      this.flying.set(key, flight);
    }
    return flight;
  }

  /** Runs `work` when fewer than the limit are running, and lets its place go when it ends or has taken `readMs`. */
  private async slot<T>(work: () => Promise<T>): Promise<T> {
    if (this.running >= this.o.concurrency) await new Promise<void>((resolve) => this.waiting.push(resolve));
    else this.running += 1;
    try {
      return await timed(work(), this.o.readMs, "GitHub did not answer in time");
    } finally {
      const next = this.waiting.shift();
      if (next) next();
      else this.running -= 1;
    }
  }
}
