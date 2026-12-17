// The PR inbox's poller: every open PR involving you, from `gh`, classified and kept as one
// snapshot the board reads over HTTP and follows on the event stream. Like GitHubIntake it
// speaks through the GitHub port (Octokit, one token). Merging and cloning
// live here too, since both change what the next poll shows.
import { isAbsolute, dirname } from "node:path";
import { realpath, stat } from "node:fs/promises";

import type { CloneStatus, PrAction, PrActivity, PrSnapshot, PullRequest, StreamMessage } from "@hardness/contracts";

import { HOST_GIT } from "@hardness/domain/shared";
import { type ExecResult, type ProcessPort } from "@application/shared/ports/process.ts";
import { activityOf, digestOf, redAfter } from "@hardness/domain/github";
import { type PrNode, actionsOf, carriedSplit, fromGraphQl, splitOf, summarizeChecks, updatedSinceReview, worksOnPr } from "@hardness/domain/github";
import { GITHUB_HOST, type Route } from "@hardness/domain/github";
import { Fence, type Pass, isFenced } from "@application/ops/fence.ts";
import type { ConnectedAccount } from "./github-accounts.ts";
import { type GitHub, GitHubError, type PrSearchHit, messageOf } from "@application/shared/github.ts";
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
  /** The accounts whose PRs are listed, each with its own client; absent, `github` is the one account. */
  accounts?: (pass: Pick<Pass, "ended">) => Promise<ConnectedAccount[]>;
  /** Which account each repository uses as it stands now; absent, the one account is every repository's. */
  routing?: () => Promise<(target: string) => Route>;
  /** Runs git for the clone; tests inject a fake. */
  process: Pick<ProcessPort, "exec">;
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

/** A clone into this folder is under way: asking again is not a failure. */
export class AlreadyCloningError extends CloneError {
  constructor(dest: string) {
    super(`already cloning into "${dest}"`);
    this.name = "AlreadyCloningError";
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

type Viewer = { login: string; teams: string[] };

/** What a list knows of one account between polls. */
/** A pass makes its own clients, so the token (`key`) says whether the account is the same; a port without one has the client itself. */
const clientOf = (account: ConnectedAccount): object | string => account.key ?? account.github;

interface AccountState {
  error: string | null;
  polledAt: string | null;
  /** A spent budget: the account is not asked before this, while another one can be. */
  restUntil: number;
  /** What the state is about (see `clientOf`): another one (a new token) starts afresh. */
  client: object | string;
}

/** One account's part of a poll: what it sees now, or (`fresh: false`) what it saw when it was last read. */
interface AccountRead<T> {
  id: string;
  github: GitHub;
  me: Viewer | null;
  fresh: boolean;
  found: T[];
}

/** One PR of a poll: the accounts that see it, in order, those read now first. */
interface Seen<T> {
  repo: string;
  number: number;
  item: T | null;
  readers: Array<AccountRead<T>>;
  account: string | null;
}

/** The environment's account when nothing else says which there are. */
const ONLY_ACCOUNT = "env-github";

/** The two lists the poller keeps; they differ only in where the PRs come from. */
type Feed = "inbox" | "all";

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
  /** Moves on each start and stop: a loop of an earlier start ends at its next turn. */
  private generation = 0;
  private running = false;
  /** The task lookups in line: each reads, then writes, before the next one reads. */
  private relinking: Promise<void> = Promise.resolve();
  readonly fence = new Fence();
  /** The poll that may be shared, with its pass: one that was stopped is not. */
  private readonly polling: Record<Feed, { pass: Pass; result: Promise<PrSnapshot> } | null> = { inbox: null, all: null };
  /** Every poll under way, a stopped one included. */
  private readonly underWay = new Set<Promise<PrSnapshot>>();
  private warnedAuth = false;
  private warnedCapped = "";
  /** Who each account is, asked once per client. */
  private readonly viewers = new Map<string, { client: object | string; me: Viewer }>();
  private readonly states: Record<Feed, Map<string, AccountState>> = { inbox: new Map(), all: new Map() };
  /** Which accounts saw each PR at the last poll that read them. */
  private readonly seenBy: Record<Feed, Map<string, string[]>> = { inbox: new Map(), all: new Map() };
  /** Why no account acts on a repository (lower case), for its PRs' actions. */
  private readonly noAccount = new Map<string, string>();
  /** PRs that came with an account's first read: no news, as a first poll's are not. */
  private arrived: ReadonlySet<string> = new Set();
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

  /** Polls now, then again after each poll's delay; may be called again after `stop`. Never throws. */
  start(): void {
    if (this.running) return;
    this.running = true;
    this.fence.renew();
    const generation = ++this.generation;
    // What happened while it was off was told by whoever was on, and the account may be another person's.
    this.forget();
    const tick = () => {
      void this.pollOnce()
        .catch((error: unknown) => console.warn("github prs: poll failed", error))
        .finally(() => {
          if (this.generation !== generation) return;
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
          if (this.generation !== generation) return;
          this.allTimer = setTimeout(tickAll, this.allNextDelayMs);
          this.allTimer.unref();
        });
    };
    tickAll();
  }

  /** An account may be another person's now, under the same id: nothing read as the old one is told or reused. */
  forget(): void {
    this.viewers.clear();
    this.told = null;
    this.facts.clear();
  }

  stop(): void {
    this.running = false;
    this.generation++;
    // What a poll under way goes on to read is not kept.
    this.fence.renew();
    if (this.timer) clearTimeout(this.timer);
    if (this.allTimer) clearTimeout(this.allTimer);
    this.timer = undefined;
    this.allTimer = undefined;
  }

  /** Resolves once the polls under way have ended. */
  async settled(): Promise<void> {
    while (this.underWay.size > 0) await Promise.allSettled([...this.underWay]);
  }

  /** One poll; a poll already running is shared rather than doubled. */
  pollOnce(): Promise<PrSnapshot> {
    return this.share("inbox");
  }

  /** One poll of the all-list; a poll already running is shared rather than doubled. */
  pollAllOnce(): Promise<PrSnapshot> {
    return this.share("all");
  }

  private share(feed: Feed): Promise<PrSnapshot> {
    const running = this.polling[feed];
    if (running && !running.pass.ended) return running.result;
    const pass = this.fence.pass();
    const result = this.poll(feed, pass).finally(() => {
      this.underWay.delete(result);
      if (this.polling[feed]?.result === result) this.polling[feed] = null;
    });
    this.underWay.add(result);
    this.polling[feed] = { pass, result };
    return result;
  }

  /** A refresh from the board: the poll reads every repo and takes a while, so it runs in the background and the list as it stands is the answer. */
  refreshAll(): PrSnapshot {
    this.pollAllOnce().catch((error: unknown) => console.warn("github prs: refresh of all failed", error));
    return this.all;
  }

  /** The accounts or the picks changed: a poll under way keeps nothing it read, and both lists are read again (the all-list only if it ever was). */
  async accountsChanged(): Promise<void> {
    this.fence.renew();
    if (this.all.polledAt !== null) void this.pollAllOnce();
    await this.pollOnce();
  }

  loginOf(id: string): string | null {
    return this.viewers.get(id)?.me.login ?? null;
  }

  private async accounts(pass: Pass): Promise<ConnectedAccount[]> {
    if (!this.options.accounts) return [{ id: ONLY_ACCOUNT, host: GITHUB_HOST, login: null, github: this.options.github }];
    const accounts = await this.options.accounts(pass);
    // With none, the port says so in its own words.
    if (accounts.length === 0) await this.options.github.searchMyPrs();
    return accounts;
  }

  private async whoIs(account: ConnectedAccount, pass: Pass): Promise<Viewer> {
    const { id, github } = account;
    const kept = this.viewers.get(id);
    if (kept?.client === clientOf(account)) return kept.me;
    const me = await pass.guard(github).viewer("");
    pass.check();
    this.viewers.set(id, { client: clientOf(account), me });
    return me;
  }

  /**
   * Asks every account for its PRs. One that fails keeps what it saw before and its own error, and one whose budget is spent rests while another can be
   * asked; the poll fails as a whole only when none could be read.
   */
  private async readAccounts<T>(feed: Feed, pass: Pass, ask: (account: ConnectedAccount) => Promise<T[]>): Promise<Array<AccountRead<T>>> {
    const accounts = await this.accounts(pass);
    pass.check();
    const states = this.states[feed];
    const ids = new Set(accounts.map((a) => a.id));
    for (const id of states.keys()) if (!ids.has(id)) states.delete(id);
    for (const id of this.viewers.keys()) if (!ids.has(id)) this.viewers.delete(id);
    const at = this.now().getTime();
    const stateOf = (a: ConnectedAccount): AccountState => {
      const kept = states.get(a.id);
      if (kept?.client === clientOf(a)) return kept;
      const state = { error: null, polledAt: kept?.polledAt ?? null, restUntil: 0, client: clientOf(a) };
      states.set(a.id, state);
      return state;
    };
    const resting = (a: ConnectedAccount) => stateOf(a).restUntil > at;
    const allRest = accounts.every(resting);
    const reads = await Promise.all(
      accounts.map(async (account): Promise<AccountRead<T>> => {
        const { id, github } = account;
        if (allRest || !resting(account)) {
          try {
            const me = await this.whoIs(account, pass);
            return { id, github: pass.guard(github), me, fresh: true, found: await ask({ ...account, github: pass.guard(github) }) };
          } catch (error) {
            // A pass that was stopped learned nothing about the account.
            pass.check();
            this.failed(feed, account, messageOf(error));
          }
        }
        return { id, github, me: this.viewers.get(id)?.me ?? null, fresh: false, found: [] };
      }),
    );
    pass.check();
    this.refuseIfNone(feed, reads);
    return reads;
  }

  private failed(feed: Feed, account: Pick<ConnectedAccount, "id" | "login">, error: string): void {
    const state = this.states[feed].get(account.id);
    if (!state) return;
    const before = state.error;
    state.error = error;
    if (/rate limit|RATE_LIMITED|\(403\)/i.test(error)) state.restUntil = this.now().getTime() + RATE_LIMIT_BACKOFF_MS;
    if (error !== before && this.states[feed].size > 1) console.warn(`github prs${feed === "all" ? " (all)" : ""}: account ${account.login ?? account.id}: ${error}`);
  }

  /** Throws what the accounts failed with when none was read: the poll failed. */
  private refuseIfNone(feed: Feed, reads: ReadonlyArray<AccountRead<unknown>>): void {
    if (reads.some((r) => r.fresh)) return;
    const errors = [...new Set(reads.map((r) => this.states[feed].get(r.id)?.error).filter((e): e is string => !!e))];
    throw new Error(errors.join("; ") || "no GitHub account could be read");
  }

  /** The accounts that were read in this poll, once it succeeded. */
  private settleAccounts(feed: Feed, reads: ReadonlyArray<AccountRead<unknown>>, at: string): Set<string> {
    const first = new Set<string>();
    for (const read of reads) {
      const state = this.states[feed].get(read.id);
      if (!state || !read.fresh) continue;
      if (state.polledAt === null) first.add(read.id);
      Object.assign(state, { error: null, polledAt: at, restUntil: 0 });
    }
    return first;
  }

  /**
   * The PRs of a poll, once each, with the accounts that see them. A repository's chosen account is the only one its PRs are read as; with none chosen, every
   * account that sees one has a say, and the repository's actions are off with the reason. An account that was not read now still sees what it saw before.
   */
  private async merged<T>(feed: Feed, pass: Pass, reads: Array<AccountRead<T>>, of: (item: T) => { repo: string; number: number }): Promise<Array<Seen<T>>> {
    const route = await this.options.routing?.();
    pass.check();
    const found = new Map<string, Seen<T>>();
    const see = (repo: string, number: number, read: AccountRead<T>, item: T | null) => {
      const k = key(repo, number);
      const entry = found.get(k) ?? { repo, number, item, readers: [], account: null };
      entry.item ??= item;
      entry.readers.push(read);
      found.set(k, entry);
    };
    for (const read of reads) for (const item of read.found) see(of(item).repo, of(item).number, read, item);
    const stale = new Map(reads.filter((r) => !r.fresh).map((r) => [r.id, r]));
    for (const pr of this.listOf(feed).prs) {
      for (const id of this.seenBy[feed].get(key(pr.repo, pr.number)) ?? []) if (stale.has(id)) see(pr.repo, pr.number, stale.get(id)!, null);
    }
    const out: Array<Seen<T>> = [];
    this.seenBy[feed].clear();
    for (const [k, entry] of found) {
      const routed = route?.(entry.repo) ?? { ok: true as const, account: reads[0]!.id };
      if (routed.ok) this.noAccount.delete(entry.repo.toLowerCase());
      else this.noAccount.set(entry.repo.toLowerCase(), routed.why);
      const readers = routed.ok ? entry.readers.filter((r) => r.id === routed.account) : entry.readers;
      // Kept for every account that sees it, so a pick changed later still knows.
      this.seenBy[feed].set(k, entry.readers.map((r) => r.id));
      if (readers.length === 0) continue;
      out.push({ ...entry, readers, account: routed.ok ? routed.account : readers.length === 1 ? readers[0]!.id : null });
    }
    return out;
  }

  private async poll(feed: Feed, pass: Pass): Promise<PrSnapshot> {
    const polledAt = this.now().toISOString();
    const label = feed === "inbox" ? "github prs" : "github prs (all)";
    let prs: PullRequest[];
    let error: string | null = null;
    let delay = feed === "inbox" ? this.options.intervalMs : this.options.allIntervalMs;
    try {
      prs = await (feed === "all" ? this.fetchEvery(polledAt, pass) : this.fetchInbox(polledAt, pass));
      pass.check();
    } catch (thrown) {
      // Stopped: the list stays as it stands, and nothing failed.
      if (isFenced(thrown) || pass.ended) return this.listOf(feed);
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
    if (feed === "inbox") this.nextDelayMs = delay;
    else this.allNextDelayMs = delay;
    const accounts = [...this.states[feed]].map(([id, s]) => ({ id, error: s.error, polledAt: s.polledAt }));
    return this.replace(feed, { prs, polledAt, error, accounts });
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
      return this.withActions({ ...pr, split, ...(pr.localPath !== null && this.isCloning(pr.localPath) ? { localPath: null } : {}) });
    });
    const next: PrSnapshot = { ...given, prs, ...(feed === "inbox" ? { digest: digestOf({ ...given, prs }) } : {}), clones };
    const told = (s: PrSnapshot) => JSON.stringify((s.accounts ?? []).map((a) => [a.id, a.error]));
    const changed =
      JSON.stringify(next.prs) !== JSON.stringify(before.prs) || (before.polledAt !== null && told(next) !== told(before)) || next.error !== before.error || JSON.stringify(clones) !== JSON.stringify(before.clones ?? []);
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
      const activity = activityOf(told.snapshot, next, at, told.red, new Set([...told.unread, ...this.arrived]));
      if (activity.length > 0) this.options.publishActivity?.(activity);
    }
    // Only what has never been read since the first poll stays quiet: a PR that turns up unread later is news once it reads.
    const unread = told ? new Set([...told.unread].filter((k) => this.unread.has(k))) : this.unread;
    this.told = { snapshot: next, unread, red: redAfter(told?.red ?? new Set(), next.prs) };
  }



  /** The PR with its menu worked out from what it is now. */
  private withActions(pr: Omit<PullRequest, "actions">): PullRequest {
    return { ...pr, actions: actionsOf(pr, this.noAccount.get(pr.repo.toLowerCase()) ?? null) };
  }

  /** The PR's node as one account reads it: the cached one while `updatedAt` stands, else read from GitHub (and kept when it has settled). */
  private async nodeOf(hit: PrSearchHit, reader: Pick<ConnectedAccount, "id" | "github">, pass: Pass): Promise<PrNode | null> {
    const k = `${reader.id} ${key(hit.repo, hit.number)}`;
    const kept = this.facts.get(k);
    const at = this.now().getTime();
    if (kept && kept.updatedAt === hit.updatedAt && at - kept.at < FACTS_MAX_AGE_MS) return kept.node;
    const node = await reader.github.prFacts(hit.repo, hit.number);
    pass.check();
    // Running checks and a merge GitHub is still computing change without touching `updatedAt`, so those are read again next time.
    if (node && node.mergeable !== "UNKNOWN" && summarizeChecks(node.commits.nodes[0]?.commit.statusCheckRollup?.contexts.nodes ?? []).state !== "pending") {
      this.facts.set(k, { node, updatedAt: hit.updatedAt, at });
    } else {
      this.facts.delete(k);
    }
    return node;
  }

  /** The PR the board shows for a node: its facts as the accounts that see it read them, split, checkout and task. */
  private async build(node: PrNode, seen: Seen<unknown>): Promise<PullRequest> {
    const [first, ...others] = seen.readers.flatMap((r) => (r.me ? [fromGraphQl(node, seen.repo, r.me.login, r.me.teams)] : []));
    const merged = others.reduce((all, one) => ({ ...all, mine: all.mine || one.mine, reviewRequested: all.reviewRequested || one.reviewRequested, reviewRequestedAt: later(all.reviewRequestedAt, one.reviewRequestedAt) }), first!);
    const facts = { ...merged, updatedSinceMyReview: updatedSinceReview(merged) };
    const [localPath, task] = await Promise.all([
      this.options.resolveRepo(seen.repo).catch(() => null),
      this.options.findTask(seen.repo, node.number).catch(() => null),
    ]);
    return this.withActions({ ...facts, host: GITHUB_HOST, account: seen.account, split: splitOf(facts), localPath, task });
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
  private async fetchEvery(at: string, pass: Pass): Promise<PullRequest[]> {
    const capped = new Map<string, number>();
    let calls = 0;
    const reads = await this.readAccounts("all", pass, async ({ github }) => {
      const answer = await github.listOpenPrs();
      for (const c of answer.capped) capped.set(c.repo, c.open);
      calls += answer.calls;
      return answer.prs;
    });
    // A repo with more open PRs than the adapter pages through lists the newest ones; say which, instead of dropping the rest quietly.
    const note = [...capped].map(([repo, open]) => `${repo} has ${open} open PRs, only the newest are listed`).join("; ");
    if (note && note !== this.warnedCapped) console.warn(`github prs (all): ${note}`);
    this.warnedCapped = note;
    const before = new Map(this.all.prs.map((pr) => [key(pr.repo, pr.number), pr]));
    const seen = await this.merged("all", pass, reads, (p) => ({ repo: p.repo, number: p.node.number }));
    console.log(`github prs (all): ${seen.length} PRs in ${calls} GraphQL calls`);
    const prs = await mapLimit(seen, FETCH_AT_ONCE, async (entry): Promise<PullRequest | null> => {
      const reader = entry.readers.find((r) => r.fresh);
      const previous = before.get(key(entry.repo, entry.number));
      if (!reader || !entry.item) return previous ? this.relinked({ ...previous, account: entry.account }) : null;
      const { node } = entry.item;
      const built = await this.build(node, entry);
      // The bulk read lists fewer threads than a PR may have. Only your own PR's split and menu turn on them, so only that one is read again, alone, where they are all paged.
      if (!built.mine || built.threadsComplete) return built;
      const alone = await reader.github.prFacts(entry.repo, node.number).catch(() => null);
      return alone ? this.build(alone, entry) : built;
    });
    pass.check();
    this.settleAccounts("all", reads, at);
    return prs.filter((pr): pr is PullRequest => pr !== null);
  }

  private async fetchInbox(at: string, pass: Pass): Promise<PullRequest[]> {
    const reads = await this.readAccounts("inbox", pass, ({ github }) => github.searchMyPrs());
    // One GraphQL call per PR, a few at a time: a long list otherwise takes half a minute.
    const limited = new Map<string, string>();
    const kept = new Map(this.snapshot.prs.map((pr) => [key(pr.repo, pr.number), pr]));
    const unread = new Set<string>();
    const seen = await this.merged("inbox", pass, reads, (hit) => hit);
    const found = await mapLimit(seen, FETCH_AT_ONCE, async (entry): Promise<PullRequest | null> => {
      const { repo, number, item: hit } = entry;
      const previous = kept.get(key(repo, number));
      const asBefore = () => (previous ? this.relinked({ ...previous, account: entry.account }) : null);
      const reader = entry.readers.find((r) => r.fresh);
      if (!reader || !hit) return asBefore();
      let node;
      try {
        node = await this.nodeOf(hit, reader, pass);
      } catch (error) {
        pass.check();
        const said = messageOf(error);
        // A spent GraphQL budget fails every PR of an account alike: that is the account failing (below), not forty PRs gone.
        if (RATE_LIMITED.test(said)) {
          if (!limited.has(reader.id)) limited.set(reader.id, said);
          return asBefore();
        }
        console.warn(`github prs: ${repo}#${number}: ${said}`);
        // GitHub saying it is not there is an answer; anything else is a read that failed, and the PR stays as it was last read.
        if (error instanceof GitHubError && error.graphqlType === "NOT_FOUND") return null;
        if (previous) return asBefore();
        unread.add(key(repo, number));
        return null;
      }
      return node ? this.build(node, entry) : null;
    });
    pass.check();
    this.dropStaleFacts();
    // An account whose search went through while its facts were refused (the two have separate budgets) failed too: it rests, and what it sees stays. When that
    // was every account, the poll fails as a whole: the last list stays, the snapshot says why, and the next poll waits (`poll`).
    for (const read of reads) {
      const said = limited.get(read.id);
      if (said === undefined) continue;
      read.fresh = false;
      this.failed("inbox", { id: read.id, login: read.me?.login ?? null }, said);
    }
    this.refuseIfNone("inbox", reads);
    const first = this.settleAccounts("inbox", reads, at);
    this.arrived = new Set(seen.filter((s) => s.readers.every((r) => first.has(r.id))).map((s) => key(s.repo, s.number)));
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
    const inFlight = [...this.underWay];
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
    const exec = this.options.exec ?? ((command, args) => this.options.process.exec(command, args));
    if (this.isCloning(dest)) throw new AlreadyCloningError(dest);
    if (await stat(dest).catch(() => null)) {
      // A clone of the same folder may have started while we looked; its half-made folder is no checkout to link.
      if (this.isCloning(dest)) throw new AlreadyCloningError(dest);
      // The folder you picked already holds the repo (a renamed remote, a checkout the scan
      // never looked in): link it rather than refuse, and never clone over it.
      if (!(await isCheckoutRoot(exec, dest))) throw new CloneError(`"${dest}" already exists and is not a git checkout`);
      this.options.rememberRepo?.(repo, dest);
      this.cloning = this.cloning.then(() => this.pollAfterClone());
      return;
    }
    // Looked at again right before registering, with nothing awaited between: another request for this folder may have registered meanwhile.
    if (this.isCloning(dest)) throw new AlreadyCloningError(dest);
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

/** The later of two ISO times, either of which may be missing. */
const later = (a: string | null, b: string | null): string | null => (a === null ? b : b === null ? a : a > b ? a : b);

/** True when `dir` is itself the top of a git working tree (not just a folder inside one). */
async function isCheckoutRoot(exec: (command: string, args: string[]) => Promise<ExecResult>, dir: string): Promise<boolean> {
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
