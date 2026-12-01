// The PR inbox's poller: every open PR involving you, from `gh`, classified and kept as one
// snapshot the board reads over HTTP and follows on the event stream. Like GitHubIntake it
// speaks through the GitHub port (Octokit, one token). Merging and cloning
// live here too, since both change what the next poll shows.
import { isAbsolute, dirname } from "node:path";
import { realpath, stat } from "node:fs/promises";

import type { CloneStatus, PrAction, PrActivity, PrSnapshot, PullRequest, StreamMessage } from "@hardness/contracts";

import { HOST_GIT } from "../adapters/git/worktree.ts";
import { type ExecResult, exec as realExec } from "../adapters/process/exec.ts";
import { activityOf, digestOf, redAfter } from "../domain/pr-activity.ts";
import { type PrNode, actionsOf, carriedSplit, fromGraphQl, splitOf, summarizeChecks, worksOnPr } from "../domain/pull-request.ts";
import { type GitHub, GitHubError, type PrSearchHit, messageOf } from "./github.ts";
import { Fence, type Pass, isFenced } from "./fence.ts";
import { PrBusyError } from "./pr-tasks.ts";

/** What the HTTP routes need from the poller; the real class and a test fake both fit. */
export interface PullsPort {
  /** The inbox: PRs you opened and PRs asking your review. */
  readonly snapshot: PrSnapshot;
  /** Every open PR in the repos you can reach. */
  readonly all: PrSnapshot;
  pollOnce(): Promise<PrSnapshot>;
  pollAllOnce(): Promise<PrSnapshot>;
  /** Starts a poll of the all-list in the background (none if one is running) and answers the list as it stands: the result arrives through `publishAll`. */
  refreshAll(): PrSnapshot;
  merge(repo: string, number: number): Promise<void>;
  close(repo: string, number: number): Promise<void>;
  clone(repo: string, dest: string): Promise<void>;
}

/** The PR task in flight for a PR, as the snapshot shows it. */
export interface PrTaskRef {
  id: string;
  state: string;
  route: PrAction;
}

/** A task that was created, moved or deleted, as the inbox needs to hear of it: its PR when it is still there to say. */
export interface TaskChange {
  id: string;
  pr?: { repo: string; number: number };
}

/** What a stream message says about a PR task: a deleted task has only its id left, any other task names its PR; null for the rest. */
export function taskChangeOf(message: StreamMessage): TaskChange | null {
  if (message.type === "task.deleted") return { id: message.id };
  if (message.type !== "task.updated" || message.task.source?.kind !== "github_pr") return null;
  const { repo, number } = message.task.source;
  return { id: message.task.id, pr: { repo, number } };
}

export interface GitHubPullsOptions {
  intervalMs: number;
  /** How often the all-list polls: slower than the inbox, since it reads every repo you reach. */
  allIntervalMs: number;
  /** The checkout for `owner/name`, or null when the machine has none. */
  resolveRepo: (repo: string) => Promise<string | null>;
  /** A clone just landed at `path`: later polls resolve `repo` to it. */
  rememberRepo?: (repo: string, path: string) => void;
  /** The PR task running for this PR, if any. */
  findTask: (repo: string, number: number) => Promise<PrTaskRef | null>;
  /** Called with the new snapshot when its PRs or its error changed. */
  publish: (snapshot: PrSnapshot) => void;
  /** The same for the all-list. */
  publishAll: (snapshot: PrSnapshot) => void;
  /** What changed in the inbox since the poll before (never for the first poll), when anything did. */
  publishActivity?: (activity: PrActivity[]) => void;
  github: GitHub;
  /** Runs git for the clone; tests inject a fake. */
  exec?: (command: string, args: string[]) => Promise<ExecResult>;
  now?: () => Date;
}

/** Merge asked for a PR that is not in Ready to merge (or not in the snapshot at all). */
export class NotReadyError extends Error {
  constructor(repo: string, number: number) {
    super(`${repo}#${number} is not ready to merge`);
    this.name = "NotReadyError";
  }
}

/** Close asked for a PR the snapshot does not hold. */
export class NoPullError extends Error {
  constructor(repo: string, number: number) {
    super(`${repo}#${number} is not an open PR of yours`);
    this.name = "NoPullError";
  }
}

/** Close asked for someone else's PR. */
export class NotYoursError extends Error {
  constructor(repo: string, number: number) {
    super(`${repo}#${number}: closing is for your own PRs`);
    this.name = "NotYoursError";
  }
}

/** Clone asked for a destination the machine will not write to. */
export class CloneError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "CloneError";
  }
}

/** How long a finished clone (done or failed) stays in the snapshots, so the board can say how it ended. */
const CLONE_KEPT_MS = 10 * 60_000;

/** The last non-empty line of what git said: the part that names the failure. */
const lastLine = (text: string): string => text.trim().split(/\r?\n/).filter((l) => l.trim() !== "").at(-1)?.trim() ?? "";

const RATE_LIMIT_BACKOFF_MS = 5 * 60_000;
/** What GitHub says when a budget is spent (the primary limit, or the secondary one). */
const RATE_LIMITED = /rate limit|RATE_LIMITED/i;
const key = (repo: string, number: number) => `${repo.toLowerCase()}#${number}`;

/**
 * A PR's facts are reused while its `updatedAt` is unchanged, but for no longer than this:
 * a check finishing or the base branch moving does not bump `updatedAt`, so the cache must expire.
 */
const FACTS_MAX_AGE_MS = 30 * 60_000;

/** The two lists the poller keeps; they differ only in where the PRs come from. */
type Feed = "inbox" | "all";

/** A poll's own client: bound to the account it began with, and shut once the poll is stopped. */
interface On {
  pass: Pass;
  github: GitHub;
}

export class GitHubPulls implements PullsPort {
  /** The inbox: PRs you opened and PRs asking your review. */
  snapshot: PrSnapshot = { prs: [], polledAt: null, error: null };
  /** Every open PR in the repos you can reach, built like the inbox. */
  all: PrSnapshot = { prs: [], polledAt: null, error: null };
  /** The clone in progress, if any; awaited by tests and by nobody else. */
  cloning: Promise<void> = Promise.resolve();
  /** How long until the next inbox poll: the interval, or the backoff after a rate limit. */
  nextDelayMs: number;
  /** The same for the all-list. */
  allNextDelayMs: number;

  private timer: NodeJS.Timeout | undefined;
  private allTimer: NodeJS.Timeout | undefined;
  readonly fence = new Fence();
  private started = false;
  private readonly passes = new Set<Promise<unknown>>();
  /** Goes up at each start and stop: a pass of an earlier run never schedules the next one. */
  private run = 0;
  /** The task lookups in line: each reads, then writes, before the next one reads. */
  private relinking: Promise<void> = Promise.resolve();
  private polling: Promise<PrSnapshot> | null = null;
  private pollingAll: Promise<PrSnapshot> | null = null;
  private warnedAuth = false;
  private warnedCapped = "";
  private me: { login: string; teams: string[] } | null = null;
  /** The last GraphQL node of each PR, read at `updatedAt`; the inbox reads and fills it (the all-list reads in bulk and does not). */
  private readonly facts = new Map<string, { node: PrNode; updatedAt: string; at: number }>();
  /** The clones asked for, by destination: running ones, and finished ones for ten minutes. */
  private readonly clones = new Map<string, CloneStatus>();
  private readonly now: () => Date;
  /** The inbox's PRs that could not be read and had nothing kept to show, as the latest poll found them. */
  private unread: ReadonlySet<string> = new Set();
  /** What activity is told against: the last poll that succeeded (never a failed one), the PRs red since, and those unread ever since the
   *  first such poll, which are no news when they turn up. */
  private told: { snapshot: PrSnapshot; unread: ReadonlySet<string>; red: ReadonlySet<string> } | null = null;

  constructor(private readonly options: GitHubPullsOptions) {
    this.now = options.now ?? (() => new Date());
    this.nextDelayMs = options.intervalMs;
    this.allNextDelayMs = options.allIntervalMs;
  }

  /** Polls now, then again after each poll's delay. Never throws. May be called again after `stop`. */
  start(): void {
    if (this.started) return;
    this.started = true;
    const run = ++this.run;
    this.forget();
    const tick = () => {
      void this.pollOnce()
        .catch((error: unknown) => console.warn("github prs: poll failed", error))
        .finally(() => {
          if (run !== this.run) return;
          this.timer = setTimeout(tick, this.nextDelayMs);
          this.timer.unref();
        });
    };
    tick();
    // The all-list is read in bulk, so it no longer waits for the inbox's first poll.
    const tickAll = () => {
      void this.pollAllOnce()
        .catch((error: unknown) => console.warn("github prs: poll of all failed", error))
        .finally(() => {
          if (run !== this.run) return;
          this.allTimer = setTimeout(tickAll, this.allNextDelayMs);
          this.allTimer.unref();
        });
    };
    tickAll();
  }

  /** The account may be another one now: nothing read as the old one is told or reused. */
  forget(): void {
    this.me = null;
    this.told = null;
    this.facts.clear();
  }

  stop(): void {
    this.started = false;
    this.run++;
    this.fence.renew();
    this.polling = null;
    this.pollingAll = null;
    if (this.timer) clearTimeout(this.timer);
    if (this.allTimer) clearTimeout(this.allTimer);
    this.timer = undefined;
    this.allTimer = undefined;
  }

  /** Resolves once the polls under way have ended. */
  async settled(): Promise<void> {
    while (this.passes.size > 0) await Promise.allSettled([...this.passes]);
  }

  /** One poll; a poll already running is shared rather than doubled. */
  pollOnce(): Promise<PrSnapshot> {
    if (!this.polling) {
      const run: Promise<PrSnapshot> = this.poll("inbox").finally(() => {
        this.passes.delete(run);
        if (this.polling === run) this.polling = null;
      });
      this.polling = run;
      this.passes.add(run);
    }
    return this.polling;
  }

  /** One poll of the all-list; a poll already running is shared rather than doubled. */
  pollAllOnce(): Promise<PrSnapshot> {
    if (!this.pollingAll) {
      const run: Promise<PrSnapshot> = this.poll("all").finally(() => {
        this.passes.delete(run);
        if (this.pollingAll === run) this.pollingAll = null;
      });
      this.pollingAll = run;
      this.passes.add(run);
    }
    return this.pollingAll;
  }

  /** A refresh from the board: the poll reads every repo and takes a while, so it runs in the background and the list as it stands is the answer. */
  refreshAll(): PrSnapshot {
    this.pollAllOnce().catch((error: unknown) => console.warn("github prs: refresh of all failed", error));
    return this.all;
  }

  private async whoAmI(on: On): Promise<{ login: string; teams: string[] }> {
    if (!this.me) {
      const me = await on.github.viewer();
      on.pass.check();
      this.me = me;
    }
    return this.me;
  }

  private async poll(feed: Feed): Promise<PrSnapshot> {
    const polledAt = this.now().toISOString();
    const label = feed === "inbox" ? "github prs" : "github prs (all)";
    let prs: PullRequest[];
    let error: string | null = null;
    const pass = this.fence.pass();
    const on: On = { pass, github: pass.guard(this.options.github) };
    let delay = feed === "inbox" ? this.options.intervalMs : this.options.allIntervalMs;
    try {
      prs = await this.fetchAll(feed, on);
    } catch (thrown) {
      // Stopped, or the account is another one by now: what it found or failed on is not this run's.
      if (pass.ended) return this.listOf(feed);
      error = messageOf(thrown);
      prs = this.listOf(feed).prs;
      if (/rate limit|RATE_LIMITED|\(403\)/i.test(error)) delay = RATE_LIMIT_BACKOFF_MS;
      if (/auth|credentials|token|401/i.test(error)) {
        if (!this.warnedAuth) console.warn(`${label}: ${error}`);
        this.warnedAuth = true;
      } else {
        console.warn(`${label}: ${error}`);
      }
    }
    if (pass.ended) return this.listOf(feed);
    if (feed === "inbox") this.nextDelayMs = delay;
    else this.allNextDelayMs = delay;
    return this.replace(feed, { prs, polledAt, error });
  }

  private listOf(feed: Feed): PrSnapshot {
    return feed === "inbox" ? this.snapshot : this.all;
  }

  /** The clones to show: running ones first as they started, then the finished ones that are not yet ten minutes old. */
  private cloneList(): CloneStatus[] {
    const at = this.now().getTime();
    for (const [dest, c] of this.clones) {
      if (c.finishedAt !== null && at - Date.parse(c.finishedAt) >= CLONE_KEPT_MS) this.clones.delete(dest);
    }
    return [...this.clones.values()];
  }

  /** Whether `path` is a clone's folder, or inside one, that is still being made. */
  isCloning(path: string): boolean {
    for (const c of this.clones.values()) if (c.state === "cloning" && (path === c.dest || path.startsWith(`${c.dest}/`))) return true;
    return false;
  }

  /** Stores the snapshot, with the clones and without a checkout that is still being made, and publishes it when the PRs, the error or the clones changed. */
  private replace(feed: Feed, given: PrSnapshot): PrSnapshot {
    const before = this.listOf(feed);
    const clones = this.cloneList();
    const was = new Map(before.prs.map((pr) => [key(pr.repo, pr.number), pr]));
    // What can be done follows the checkout and the task, so it is worked out again whenever either may have moved.
    const prs = given.prs.map((pr) => {
      const split = carriedSplit(pr, was.get(key(pr.repo, pr.number)));
      return withActions({ ...pr, split, ...(pr.localPath !== null && this.isCloning(pr.localPath) ? { localPath: null } : {}) });
    });
    const next: PrSnapshot = { ...given, prs, ...(feed === "inbox" ? { digest: digestOf({ ...given, prs }) } : {}), clones };
    const changed =
      JSON.stringify(next.prs) !== JSON.stringify(before.prs) || next.error !== before.error || JSON.stringify(clones) !== JSON.stringify(before.clones ?? []);
    if (feed === "inbox") this.snapshot = next;
    else this.all = next;
    if (changed) (feed === "inbox" ? this.options.publish : this.options.publishAll)(next);
    // Only a fresh poll that succeeded is told: a republish for a clone carries the same PRs, and a failed poll knows nothing new.
    if (feed === "inbox" && given.polledAt !== before.polledAt && next.polledAt !== null && next.error === null) this.tell(next, next.polledAt);
    return next;
  }

  /** Says what changed since the last poll that succeeded, and keeps this one as the next to compare with. */
  private tell(next: PrSnapshot, at: string): void {
    const told = this.told;
    if (told) {
      const activity = activityOf(told.snapshot, next, at, told.red, told.unread);
      if (activity.length > 0) this.options.publishActivity?.(activity);
    }
    // Only what has never been read since the first poll stays quiet: a PR that turns up unread later is news once it reads.
    const unread = told ? new Set([...told.unread].filter((k) => this.unread.has(k))) : this.unread;
    this.told = { snapshot: next, unread, red: redAfter(told?.red ?? new Set(), next.prs) };
  }



  /** The PR's node: the cached one while `updatedAt` stands, else read from GitHub (and kept when it has settled). */
  private async nodeOf(hit: PrSearchHit, on: On): Promise<PrNode | null> {
    const k = key(hit.repo, hit.number);
    const kept = this.facts.get(k);
    const at = this.now().getTime();
    if (kept && kept.updatedAt === hit.updatedAt && at - kept.at < FACTS_MAX_AGE_MS) return kept.node;
    const node = await on.github.prFacts(hit.repo, hit.number);
    on.pass.check();
    // Running checks and a merge GitHub is still computing change without touching `updatedAt`, so those are read again next time.
    if (node && node.mergeable !== "UNKNOWN" && summarizeChecks(node.commits.nodes[0]?.commit.statusCheckRollup?.contexts.nodes ?? []).state !== "pending") {
      this.facts.set(k, { node, updatedAt: hit.updatedAt, at });
    } else {
      this.facts.delete(k);
    }
    return node;
  }

  /** The PR the board shows for a node: its facts, split, checkout and task. */
  private async build(node: PrNode, repo: string, me: { login: string; teams: string[] }): Promise<PullRequest> {
    const facts = fromGraphQl(node, repo, me.login, me.teams);
    const [localPath, task] = await Promise.all([
      this.options.resolveRepo(repo).catch(() => null),
      this.options.findTask(repo, node.number).catch(() => null),
    ]);
    return withActions({ ...facts, split: splitOf(facts), localPath, task });
  }

  /** A PR as it was read, with its checkout and task looked up again. */
  private async relinked(pr: PullRequest): Promise<PullRequest> {
    const [localPath, task] = await Promise.all([
      this.options.resolveRepo(pr.repo).catch(() => null),
      this.options.findTask(pr.repo, pr.number).catch(() => pr.task),
    ]);
    return { ...pr, localPath, task };
  }

  /** The all-list: every open PR in the repos you reach, read in bulk (a call covers many PRs), so no PR costs a call of its own. */
  private async fetchEvery(on: On): Promise<PullRequest[]> {
    const me = await this.whoAmI(on);
    const { prs, capped, calls } = await on.github.listOpenPrs();
    // A repo with more open PRs than the adapter pages through lists the newest ones; say which, instead of dropping the rest quietly.
    const note = capped.map((c) => `${c.repo} has ${c.open} open PRs, only the newest are listed`).join("; ");
    if (note && note !== this.warnedCapped) console.warn(`github prs (all): ${note}`);
    this.warnedCapped = note;
    console.log(`github prs (all): ${prs.length} PRs in ${calls} GraphQL calls`);
    return mapLimit(prs, FETCH_AT_ONCE, async ({ repo, node }) => {
      const built = await this.build(node, repo, me);
      // The bulk read lists fewer threads than a PR may have. Only your own PR's split and menu turn on them, so only that one is read again, alone, where they are all paged.
      if (!built.mine || built.threadsComplete) return built;
      const alone = await on.github.prFacts(repo, node.number).catch(() => null);
      return alone ? this.build(alone, repo, me) : built;
    });
  }

  private async fetchAll(feed: Feed, on: On): Promise<PullRequest[]> {
    if (feed === "all") return this.fetchEvery(on);
    const me = await this.whoAmI(on);
    const hits = await on.github.searchMyPrs();
    // One GraphQL call per PR, a few at a time: a long list otherwise takes half a minute.
    let limited: string | null = null;
    const kept = new Map(this.snapshot.prs.map((pr) => [key(pr.repo, pr.number), pr]));
    const unread = new Set<string>();
    const found = await mapLimit(hits, FETCH_AT_ONCE, async (hit): Promise<PullRequest | null> => {
      let node;
      try {
        node = await this.nodeOf(hit, on);
      } catch (error) {
        if (isFenced(error)) throw error;
        const said = messageOf(error);
        // A spent GraphQL budget fails every PR alike: that is the poll failing (below), not forty PRs gone.
        if (RATE_LIMITED.test(said)) {
          limited ??= said;
          return null;
        }
        console.warn(`github prs: ${hit.repo}#${hit.number}: ${said}`);
        // GitHub saying it is not there is an answer; anything else is a read that failed, and the PR stays as it was last read.
        if (error instanceof GitHubError && error.graphqlType === "NOT_FOUND") return null;
        const previous = kept.get(key(hit.repo, hit.number));
        if (previous) return this.relinked(previous);
        unread.add(key(hit.repo, hit.number));
        return null;
      }
      return node ? this.build(node, hit.repo, me) : null;
    });
    this.dropStaleFacts();
    // The poll fails as a whole: the last list stays, the snapshot says why, and the next poll waits (`poll`), so the budget gets the quiet it needs.
    // Search and GraphQL have separate budgets, so the search can succeed while every PR's facts are refused.
    if (limited) throw new Error(limited);
    on.pass.check();
    this.unread = unread;
    return found.filter((pr): pr is PullRequest => pr !== null);
  }

  /** The PR as the last poll saw it: the inbox first, then the all-list, so a PR the All repos tab shows can be acted on too. */
  find(repo: string, number: number): PullRequest | null {
    const wanted = key(repo, number);
    return this.snapshot.prs.find((p) => key(p.repo, p.number) === wanted) ?? this.all.prs.find((p) => key(p.repo, p.number) === wanted) ?? null;
  }

  /** Squash-merges a PR the snapshot shows as ready, then polls so it drops off the list. */
  async merge(repo: string, number: number): Promise<void> {
    const pr = this.find(repo, number);
    if (!pr || pr.split !== "ready_to_merge") throw new NotReadyError(repo, number);
    await this.options.github.mergePr(repo, number);
    await this.pollAfterChange();
  }

  /** Closes a PR without merging, unless a task is working on it, then polls so it drops off the list. */
  async close(repo: string, number: number): Promise<void> {
    const pr = this.find(repo, number);
    if (!pr) throw new NoPullError(repo, number);
    if (!pr.mine) throw new NotYoursError(repo, number);
    // A card only watching the PR (`pr_watch`) runs nothing: it hears the close and ends, as the menu says.
    if (pr.task && worksOnPr(pr.task.state)) throw new PrBusyError(repo, number, pr.task.id);
    await this.options.github.closePr(repo, number);
    await this.pollAfterChange();
  }

  /** A merge or a close changed GitHub: the inbox is read before answering, the all-list (if it was ever read) in the background, since it is slow. */
  private async pollAfterChange(): Promise<void> {
    if (this.all.polledAt !== null) void this.pollAllOnce();
    await this.pollOnce();
  }

  /** A clone landed: the inbox polls as before, and the all-list only re-resolves its checkouts, which needs no call to GitHub. */
  private async pollAfterClone(): Promise<void> {
    await Promise.all([this.pollOnce(), this.relinkAll()]);
  }

  private async relinkAll(): Promise<void> {
    const paths = new Map(await Promise.all(this.all.prs.map(async (pr) => [pr.repo, await this.options.resolveRepo(pr.repo).catch(() => null)] as const)));
    // Applied to the list as it is now, so a task heard of meanwhile is not put back.
    this.replace("all", { ...this.all, prs: this.all.prs.map((pr) => (paths.has(pr.repo) ? { ...pr, localPath: paths.get(pr.repo)! } : pr)) });
  }

  /** Both lists as they are, republished with the clones as they stand now: a clone started, landed or failed. */
  private republish(): void {
    this.replace("inbox", this.snapshot);
    this.replace("all", this.all);
  }

  /**
   * A PR's task was created, moved or deleted: both lists are republished with that PR's task and actions worked out again, with
   * no call to GitHub. A poll in flight may have looked the task up before it moved, so it is looked up again once that ends.
   */
  async taskChanged(change: TaskChange): Promise<void> {
    await this.relinkTask(change);
    const inFlight = [...this.passes];
    if (inFlight.length === 0) return;
    await Promise.allSettled(inFlight);
    await this.relinkTask(change);
  }

  private relinkTask(change: TaskChange): Promise<void> {
    const named = change.pr ? key(change.pr.repo, change.pr.number) : null;
    this.relinking = this.relinking
      .then(async () => {
        for (const feed of ["inbox", "all"] as const) {
          const found = new Map<string, PrTaskRef | null>();
          for (const pr of this.listOf(feed).prs) {
            const k = key(pr.repo, pr.number);
            if (k === named || pr.task?.id === change.id) found.set(k, await this.options.findTask(pr.repo, pr.number));
          }
          if (found.size === 0) continue;
          // The list as it is now: a poll may have replaced it during the lookups.
          const list = this.listOf(feed);
          this.replace(feed, { ...list, prs: list.prs.map((pr) => (found.has(key(pr.repo, pr.number)) ? { ...pr, task: found.get(key(pr.repo, pr.number))! } : pr)) });
        }
      })
      .catch((error: unknown) => console.warn(`github prs: could not follow task ${change.id}`, error));
    return this.relinking;
  }

  /** Forgets facts older than they may be reused, so PRs that left both lists do not pile up. */
  private dropStaleFacts(): void {
    const at = this.now().getTime();
    for (const [k, kept] of this.facts) if (at - kept.at >= FACTS_MAX_AGE_MS) this.facts.delete(k);
  }

  /**
   * Clones `owner/name` into `dest` in the background: an absolute path whose parent exists
   * and which does not exist yet. Once it lands, both lists show the checkout.
   */
  async clone(repo: string, dest: string): Promise<void> {
    if (!isAbsolute(dest)) throw new CloneError(`dest must be an absolute path, got "${dest}"`);
    const parent = await stat(dirname(dest)).catch(() => null);
    if (!parent?.isDirectory()) throw new CloneError(`the parent of "${dest}" does not exist`);
    const exec = this.options.exec ?? realExec;
    if (this.isCloning(dest)) throw new CloneError(`already cloning into "${dest}"`);
    if (await stat(dest).catch(() => null)) {
      // A clone of the same folder may have started while we looked; its half-made folder is no checkout to link.
      if (this.isCloning(dest)) throw new CloneError(`already cloning into "${dest}"`);
      // The folder you picked already holds the repo (a renamed remote, a checkout the scan
      // never looked in): link it rather than refuse, and never clone over it.
      if (!(await isCheckoutRoot(exec, dest))) throw new CloneError(`"${dest}" already exists and is not a git checkout`);
      this.options.rememberRepo?.(repo, dest);
      this.cloning = this.cloning.then(() => this.pollAfterClone());
      return;
    }
    // Looked at again right before registering, with nothing awaited between: another request for this folder may have registered meanwhile.
    if (this.isCloning(dest)) throw new CloneError(`already cloning into "${dest}"`);
    const started = this.now();
    this.clones.set(dest, { repo, dest, state: "cloning", startedAt: started.toISOString(), finishedAt: null, error: null });
    console.log(`clone: ${repo} into ${dest} started`);
    this.republish();
    this.cloning = this.cloning.then(async () => {
      let failure: string | null = null;
      try {
        // A clone is git with your own credentials, like every push the machine makes.
        const cloned = await exec("git", [...HOST_GIT, "clone", `https://github.com/${repo}.git`, dest]);
        if (cloned.code !== 0) failure = (cloned.stderr || cloned.stdout).trim() || `git exited with ${cloned.code}`;
      } catch (error) {
        failure = messageOf(error);
      }
      const finished = this.now();
      const seconds = Math.round((finished.getTime() - started.getTime()) / 1000);
      const entry = this.clones.get(dest);
      if (entry) this.clones.set(dest, { ...entry, state: failure === null ? "done" : "failed", finishedAt: finished.toISOString(), error: failure });
      if (failure !== null) {
        console.warn(`clone: ${repo} into ${dest} failed after ${seconds}s: ${lastLine(failure)}`);
        this.republish();
        return;
      }
      console.log(`clone: ${repo} into ${dest} done in ${seconds}s`);
      this.options.rememberRepo?.(repo, dest);
      // The board hears it landed at once; the poll then shows the checkout.
      this.republish();
      await this.pollAfterClone();
    });
  }
}

/** The PR with its menu worked out from what it is now. */
const withActions = (pr: Omit<PullRequest, "actions">): PullRequest => ({ ...pr, actions: actionsOf(pr) });

/** True when `dir` is itself the top of a git working tree (not just a folder inside one). */
async function isCheckoutRoot(exec: typeof realExec, dir: string): Promise<boolean> {
  const top = await exec("git", ["-C", dir, "rev-parse", "--show-toplevel"]);
  if (top.code !== 0) return false;
  const [a, b] = await Promise.all([realpath(top.stdout.trim()), realpath(dir)]).catch(() => [null, null]);
  return a !== null && a === b;
}

/** How many PRs are read from GitHub at once. */
const FETCH_AT_ONCE = 6;

/** `fn` over `items`, at most `limit` at a time, results in the order of `items`. */
async function mapLimit<T, R>(items: readonly T[], limit: number, fn: (item: T) => Promise<R>): Promise<R[]> {
  const out = new Array<R>(items.length);
  let next = 0;
  const worker = async (): Promise<void> => {
    while (next < items.length) {
      const at = next++;
      out[at] = await fn(items[at]!);
    }
  };
  await Promise.all(Array.from({ length: Math.min(limit, items.length) }, worker));
  return out;
}
