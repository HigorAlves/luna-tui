// The PR watch: a PR card that has posted its review or fixed its CI waits in Ship (`pr_watch`) until its PR is merged or closed. On the PR poller's
// interval this loop reads each watched PR through the GitHub port and sends the card one event: `merged` or `closed` ends it, `responded` sends it back
// to the stage its route started with (a re-review, a CI watch, addressing the threads). A response fires only after the PR has been quiet for
// `review.quiet_minutes`, and once per key (the head and the last activity it saw), so a loop-back that changes nothing is not repeated.
import type { TaskRoute } from "@hardness/contracts";

import { Fence, type Pass, isFenced } from "./fence.ts";
import { summarizeChecks, type CheckRunNode, type StatusContextNode } from "../domain/pull-request.ts";
import { type GitHub, messageOf } from "./github.ts";

/** What the watch needs to know about a card at `pr_watch`. */
export interface WatchedCard {
  id: string;
  route: TaskRoute;
  repoPath: string | null;
  /** The PR the card is about; a card without one is skipped. */
  source: { repo: string; number: number } | null;
  /** When the card entered `pr_watch`: what happened on the PR before it was already dealt with. */
  since: Date;
  /** The key of the last response sent, so the same activity does not fire twice. */
  watchKey?: string;
}

export interface PrWatchPolicy {
  auto_rereview: "on" | "off";
  quiet_minutes: number;
}

export interface PrWatchOptions {
  github: Pick<GitHub, "viewer" | "prMerged" | "prFacts" | "prReviews" | "prThreads">;
  /** The cards waiting at `pr_watch`. */
  watching: () => Promise<WatchedCard[]>;
  /** Brings the card's workspace to the PR's current head; it runs before a `responded` is sent. When it throws the card stays at `pr_watch` and the key is not spent. */
  sync?: (card: WatchedCard) => Promise<void>;
  /** Sends the card its event (the pipeline applies it). `key` goes with `responded`. */
  send: (id: string, what: "merged" | "closed" | "responded", key?: string) => Promise<unknown>;
  /** Told of a merged PR before its card gets the event: what the merge says about the card's earlier decisions. A throw is a warning, never a stop. */
  onMerged?: (card: WatchedCard, source: { repo: string; number: number }) => Promise<void>;
  /** The repository's `review.*` keys. */
  policy: (repoPath: string | null) => Promise<PrWatchPolicy>;
  intervalMs?: number;
  now?: () => Date;
  warn?: (message: string, error?: unknown) => void;
}

const ms = (iso: string | null | undefined): number | null => {
  const t = iso ? Date.parse(iso) : NaN;
  return Number.isNaN(t) ? null : t;
};
const same = (a: string, b: string): boolean => a.toLowerCase() === b.toLowerCase();

/** A pass's own ports: bound to one client, and shut once the pass is stopped. */
type On = Pick<PrWatchOptions, "github" | "send" | "sync" | "onMerged"> & { pass: Pass };

export class PrWatch {
  private timer: NodeJS.Timeout | undefined;
  readonly fence = new Fence();
  private started = false;
  private readonly passes = new Set<Promise<void>>();
  /** Goes up at each start and stop: a pass of an earlier run never schedules the next one. */
  private generation = 0;
  private running: Promise<void> | null = null;
  private me: string | null = null;
  private readonly now: () => Date;
  private readonly warn: (message: string, error?: unknown) => void;

  constructor(private readonly options: PrWatchOptions) {
    this.now = options.now ?? (() => new Date());
    this.warn = options.warn ?? ((message, error) => console.warn(message, error));
  }

  /** Ticks now, then after each interval. Never throws. May be called again after `stop`. */
  start(): void {
    if (this.started) return;
    this.started = true;
    const generation = ++this.generation;
    this.forget();
    const run = () => {
      void this.tick()
        .catch((error: unknown) => this.warn("pr watch: tick failed", error))
        .finally(() => {
          if (generation !== this.generation) return;
          this.timer = setTimeout(run, this.options.intervalMs ?? 60_000);
          this.timer.unref();
        });
    };
    run();
  }

  /** The account may be another one now. */
  forget(): void {
    this.me = null;
  }

  stop(): void {
    this.started = false;
    this.generation++;
    this.fence.renew();
    this.running = null;
    if (this.timer) clearTimeout(this.timer);
    this.timer = undefined;
  }

  /** Resolves once the pass under way has ended. */
  async settled(): Promise<void> {
    while (this.passes.size > 0) await Promise.allSettled([...this.passes]);
  }

  /** One pass over the watched cards; a pass already running is shared. A card whose read fails is skipped, the others go on. */
  tick(): Promise<void> {
    if (!this.running) {
      const pass = this.fence.pass();
      const { github, send, sync, onMerged } = this.options;
      const on: On = { pass, github: pass.guard(github), send: pass.call(async (...args) => send(...args)), ...(sync ? { sync: pass.call(sync) } : {}), ...(onMerged ? { onMerged: pass.call(onMerged) } : {}) };
      const run: Promise<void> = this.pass(on).finally(() => {
        this.passes.delete(run);
        if (this.running === run) this.running = null;
      });
      this.running = run;
      this.passes.add(run);
    }
    return this.running;
  }

  private async pass(on: On): Promise<void> {
    for (const card of await this.options.watching()) {
      if (!card.source) continue;
      try {
        await this.watch(card, card.source, on);
      } catch (error) {
        if (isFenced(error)) return;
        this.warn(`pr watch: ${card.source.repo}#${card.source.number}: ${messageOf(error)}`);
      }
    }
  }

  private async login(on: On): Promise<string> {
    if (!this.me) {
      const { login } = await on.github.viewer();
      on.pass.check();
      this.me = login;
    }
    return this.me;
  }

  private async watch(card: WatchedCard, source: { repo: string; number: number }, on: On): Promise<void> {
    const { github } = on;
    const state = await github.prMerged(source.repo, source.number);
    if (state.state === "closed") {
      if (state.merged) await on.onMerged?.(card, source).catch((error) => isFenced(error) ? undefined : this.warn(`pr watch: merge hook of ${card.id} failed`, error));
      await on.send(card.id, state.merged ? "merged" : "closed");
      return;
    }
    const policy = await this.options.policy(card.repoPath);
    if (card.route === "review" && policy.auto_rereview === "off") return;
    const node = await github.prFacts(source.repo, source.number);
    if (!node) return;
    const commit = node.commits.nodes[0]?.commit;
    const head = commit?.oid ?? null;
    const headAt = ms(commit?.committedDate);
    const seen = await this.activity(on, card, source, { head, headAt, rollup: (commit?.statusCheckRollup?.contexts.nodes ?? []) as Array<CheckRunNode | StatusContextNode> });
    if (seen === null) return;
    // Quiet: nothing newer than the window, so a push in progress or a back-and-forth is let finish first.
    if (this.now().getTime() - seen < policy.quiet_minutes * 60_000) return;
    const key = `${head ?? "?"}:${new Date(seen).toISOString()}`;
    if (key === card.watchKey) return;
    await on.sync?.(card);
    await on.send(card.id, "responded", key);
  }

  /** When the PR last did what the card's route waits for, as epoch ms; null when it did not. */
  private async activity(on: On, card: WatchedCard, source: { repo: string; number: number }, pr: { head: string | null; headAt: number | null; rollup: Array<CheckRunNode | StatusContextNode> }): Promise<number | null> {
    const { github } = on;
    const since = card.since.getTime();
    if (card.route === "ci_fix") return summarizeChecks(pr.rollup).state === "failure" ? (pr.headAt ?? since) : null;
    const me = await this.login(on);
    if (card.route === "address") {
      const times = (await github.prThreads(source.repo, source.number)).flatMap((t) => t.comments.filter((c) => !same(c.author, me)).map((c) => ms(c.at) ?? 0)).filter((t) => t > since);
      return times.length > 0 ? Math.max(...times) : null;
    }
    // review: against our latest review of the PR.
    const ours = (await github.prReviews(source.repo, source.number)).filter((r) => r.author !== null && same(r.author, me)).sort((a, b) => (ms(a.at) ?? 0) - (ms(b.at) ?? 0)).at(-1);
    if (!ours) return pr.headAt !== null && pr.headAt > since ? pr.headAt : null;
    const reviewedAt = ms(ours.at) ?? since;
    const times: number[] = [];
    if (pr.head && ours.commitId && pr.head !== ours.commitId) times.push(pr.headAt ?? reviewedAt);
    for (const thread of await github.prThreads(source.repo, source.number)) {
      if (!thread.comments[0] || !same(thread.comments[0].author, me)) continue;
      for (const c of thread.comments) if (!same(c.author, me) && (ms(c.at) ?? 0) > reviewedAt) times.push(ms(c.at)!);
    }
    return times.length > 0 ? Math.max(...times) : null;
  }
}
