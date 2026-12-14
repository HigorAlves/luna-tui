// The PR watch: a PR card that has posted its review or fixed its CI waits in Ship (`pr_watch`) until its PR is merged or closed. On the PR poller's
// interval this loop reads each watched PR through the GitHub port and sends the card one event: `merged` or `closed` ends it, `responded` sends it back
// to the stage its route started with (a re-review, a CI watch, addressing the threads). A response fires only after the PR has been quiet for
// `review.quiet_minutes`, and once per key (the head and the last activity it saw), so a loop-back that changes nothing is not repeated.
import type { TaskRoute } from "@hardness/contracts";

import { summarizeChecks, type CheckRunNode, type StatusContextNode } from "@hardness/domain/github";
import { isSelf, selfOf } from "@hardness/domain/shared";
import { CI_WAIT_KEY } from "@hardness/domain/tasks";
import { Fence, type Pass, isFenced } from "@application/ops/fence.ts";
import { type GitHub, messageOf } from "@application/shared/github.ts";
import { onePassOf } from "./routed-github.ts";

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
  github: Pick<GitHub, "selfLogins" | "prMerged" | "prFacts" | "prReviews" | "prThreads">;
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
  /** Whether the card's project is on; a card of one that is off is left alone. Absent, always. */
  active?: (repoPath: string | null) => Promise<boolean>;
  intervalMs?: number;
  now?: () => Date;
  warn?: (message: string, error?: unknown) => void;
}

const ms = (iso: string | null | undefined): number | null => {
  const t = iso ? Date.parse(iso) : NaN;
  return Number.isNaN(t) ? null : t;
};

/** What a pass calls: the ports, held to it. */
type Through = Pick<PrWatchOptions, "github" | "send" | "sync" | "onMerged">;

export class PrWatch {
  private timer: NodeJS.Timeout | undefined;
  /** Moves on each start and stop: a loop of an earlier start ends at its next turn. */
  private generation = 0;
  private looping = false;
  readonly fence = new Fence();
  /** The pass that may be shared: one that was stopped is not. */
  private running: { pass: Pass; done: Promise<void> } | null = null;
  /** Every pass under way, a stopped one included. */
  private readonly underWay = new Set<Promise<void>>();
  private readonly now: () => Date;
  private readonly warn: (message: string, error?: unknown) => void;

  constructor(private readonly options: PrWatchOptions) {
    this.now = options.now ?? (() => new Date());
    this.warn = options.warn ?? ((message, error) => console.warn(message, error));
  }

  /** Ticks now, then after each interval; may be called again after `stop`. Never throws. */
  start(): void {
    if (this.looping) return;
    this.looping = true;
    this.fence.renew();
    const generation = ++this.generation;
    const run = () => {
      void this.tick()
        .catch((error: unknown) => this.warn("pr watch: tick failed", error))
        .finally(() => {
          if (this.generation !== generation) return;
          this.timer = setTimeout(run, this.options.intervalMs ?? 60_000);
          this.timer.unref();
        });
    };
    run();
  }

  stop(): void {
    this.looping = false;
    this.generation++;
    this.fence.renew();
    if (this.timer) clearTimeout(this.timer);
    this.timer = undefined;
  }

  /** Resolves once the passes under way have ended. */
  async settled(): Promise<void> {
    while (this.underWay.size > 0) await Promise.allSettled([...this.underWay]);
  }

  /** One pass over the watched cards; a pass already running is shared. A card whose read fails is skipped, the others go on; a stopped pass sends nothing more. */
  tick(): Promise<void> {
    if (this.running && !this.running.pass.ended) return this.running.done;
    const pass = this.fence.pass();
    const done = this.pass(pass).finally(() => {
      this.underWay.delete(done);
      if (this.running?.done === done) this.running = null;
    });
    this.underWay.add(done);
    this.running = { pass, done };
    return done;
  }

  private async pass(pass: Pass): Promise<void> {
    const { options } = this;
    const through: Through = {
      github: pass.guard(onePassOf(options.github as GitHub, pass)),
      send: pass.call(options.send),
      ...(options.sync ? { sync: pass.call(options.sync) } : {}),
      ...(options.onMerged ? { onMerged: pass.call(options.onMerged) } : {}),
    };
    for (const card of await options.watching()) {
      if (pass.ended) return;
      if (!card.source) continue;
      if (options.active && !(await options.active(card.repoPath).catch(() => true))) continue;
      try {
        await this.watch(card, card.source, through);
      } catch (error) {
        if (isFenced(error)) return;
        this.warn(`pr watch: ${card.source.repo}#${card.source.number}: ${messageOf(error)}`);
      }
    }
  }

  private async watch(card: WatchedCard, source: { repo: string; number: number }, through: Through): Promise<void> {
    const { github } = through;
    const state = await github.prMerged(source.repo, source.number);
    if (state.state === "closed") {
      if (state.merged)
        await through.onMerged?.(card, source).catch((error) => {
          if (isFenced(error)) throw error;
          this.warn(`pr watch: merge hook of ${card.id} failed`, error);
        });
      await through.send(card.id, state.merged ? "merged" : "closed");
      return;
    }
    const policy = await this.options.policy(card.repoPath);
    const waitsForCi = card.route === "review" && card.watchKey === CI_WAIT_KEY;
    if (card.route === "review" && policy.auto_rereview === "off" && !waitsForCi) return;
    const node = await github.prFacts(source.repo, source.number);
    if (!node) return;
    const commit = node.commits.nodes[0]?.commit;
    const head = commit?.oid ?? null;
    // A review that waits for the PR's checks waits for nothing else: it goes back the moment they are green (or the PR has none), with no quiet
    // time, and whatever `auto_rereview` says, for a person asked for this review.
    if (waitsForCi) {
      const state = summarizeChecks((commit?.statusCheckRollup?.contexts.nodes ?? []) as Array<CheckRunNode | StatusContextNode>).state;
      if (state !== "success" && state !== "none") return;
      await through.sync?.(card);
      await through.send(card.id, "responded", `ci-ok:${head ?? "?"}`);
      return;
    }
    const headAt = ms(commit?.committedDate);
    const seen = await this.activity(github, card, source, { head, headAt, rollup: (commit?.statusCheckRollup?.contexts.nodes ?? []) as Array<CheckRunNode | StatusContextNode> });
    if (seen === null) return;
    // Quiet: nothing newer than the window, so a push in progress or a back-and-forth is let finish first.
    if (this.now().getTime() - seen < policy.quiet_minutes * 60_000) return;
    const key = `${head ?? "?"}:${new Date(seen).toISOString()}`;
    if (key === card.watchKey) return;
    await through.sync?.(card);
    await through.send(card.id, "responded", key);
  }

  /** When the PR last did what the card's route waits for, as epoch ms; null when it did not. */
  private async activity(github: Through["github"], card: WatchedCard, source: { repo: string; number: number }, pr: { head: string | null; headAt: number | null; rollup: Array<CheckRunNode | StatusContextNode> }): Promise<number | null> {
    const since = card.since.getTime();
    if (card.route === "ci_fix") return summarizeChecks(pr.rollup).state === "failure" ? (pr.headAt ?? since) : null;
    // Asked on each pass and never kept: an account added or removed while the watch runs counts at once. A set that cannot be read skips the card.
    const me = selfOf(await github.selfLogins());
    if (card.route === "address") {
      const times = (await github.prThreads(source.repo, source.number)).flatMap((t) => t.comments.filter((c) => !isSelf(me, c.author)).map((c) => ms(c.at) ?? 0)).filter((t) => t > since);
      return times.length > 0 ? Math.max(...times) : null;
    }
    // review: against our latest review of the PR.
    const ours = (await github.prReviews(source.repo, source.number)).filter((r) => isSelf(me, r.author)).sort((a, b) => (ms(a.at) ?? 0) - (ms(b.at) ?? 0)).at(-1);
    if (!ours) return pr.headAt !== null && pr.headAt > since ? pr.headAt : null;
    const reviewedAt = ms(ours.at) ?? since;
    const times: number[] = [];
    if (pr.head && ours.commitId && pr.head !== ours.commitId) times.push(pr.headAt ?? reviewedAt);
    for (const thread of await github.prThreads(source.repo, source.number)) {
      if (!thread.comments[0] || !isSelf(me, thread.comments[0].author)) continue;
      for (const c of thread.comments) if (!isSelf(me, c.author) && (ms(c.at) ?? 0) > reviewedAt) times.push(ms(c.at)!);
    }
    return times.length > 0 ? Math.max(...times) : null;
  }
}
