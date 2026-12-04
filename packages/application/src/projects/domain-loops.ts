// The loops of one domain, which run only while its settings area is on and it has what it needs (a credential). A change of either starts or stops
// them, and a new credential stops them, swaps the client and starts them again. One step after another, never two.
import type { Fence } from "@application/ops/fence.ts";

export interface DomainLoop {
  name: string;
  /** Whether it can run now (its credential is there, its own switch is on). */
  ready?: () => boolean;
  /** May be called again after `stop`. What the loop remembers (what it answered, what it declined) must survive that. */
  start(): void | Promise<void>;
  /** Starts no further pass. A pass under way may go on reading; with a fence it writes nothing more. */
  stop(): void | Promise<void>;
  /** Resolves once every pass under way has ended, those of a run before included. Without it, `stop` itself must be the end of them. */
  settled?: () => Promise<unknown>;
  /** The credential is another one: drops what is known of the account before. Called at a swap whether the loop runs or not, as a person may refresh it. */
  forget?: () => void;
  /** The fence the loop's passes are taken from (`packages/application/src/ops/fence.ts`): renewed here at each stop, so the passes before it write nothing more. A loop
   *  with no fence is not started again before its last pass has ended. A loop that writes to a service or to the board needs one. The service clients have
   *  no timeout of their own everywhere: a call may hang for as long as its connection does, so a pass must be able to be left alone. */
  fence?: Pick<Fence, "renew">;
}

export interface DomainLoopsOptions {
  name: string;
  enabled: () => boolean;
  loops: readonly DomainLoop[];
  /** How long a stop waits for a pass under way. Past it a fenced loop goes on without it, and one with no fence waits by itself. */
  settleMs?: number;
  /** The same for `close`. */
  closeMs?: number;
  warn?: (line: string, error: unknown) => void;
}

const SETTLE_MS = 10_000;
const CLOSE_MS = 2_000;

export class DomainLoops {
  private readonly running = new Set<DomainLoop>();
  /** Loops with no fence that were stopped and whose last pass has not ended yet. */
  private readonly ending = new Set<DomainLoop>();
  /** The end of each stopped loop's last passes, asked for once at its stop. */
  private readonly ends = new Map<DomainLoop, Promise<unknown>>();
  private tail: Promise<void> = Promise.resolve();
  private closed = false;
  private readonly closing = new AbortController();
  private readonly warn: (line: string, error: unknown) => void;

  constructor(private readonly options: DomainLoopsOptions) {
    this.warn = options.warn ?? ((line, error) => console.warn(line, error));
  }

  get names(): string[] {
    return [...this.running].map((loop) => loop.name);
  }

  /** Starts what should run and stops what should not. Answers once what was stopped has ended, or is fenced and did not end in time. */
  reconcile(): Promise<void> {
    return this.inLine(async () => {
      const off: DomainLoop[] = [];
      for (const loop of this.options.loops) {
        if (this.wanted(loop)) await this.startOne(loop);
        else if (this.running.has(loop)) {
          await this.stopOne(loop);
          off.push(loop);
        }
      }
      await this.settle(off);
    });
  }

  /** Stops every loop, waits for the passes under way, runs `change`, and starts what should run then. */
  swap(change: () => void | Promise<void>): Promise<void> {
    return this.inLine(async () => {
      const were = [...this.running];
      for (const loop of were) await this.stopOne(loop);
      await this.settle(were);
      try {
        await change();
        // Also of a loop that is off: a pass that a person asked for began on the client before.
        for (const loop of this.options.loops) {
          loop.fence?.renew();
          loop.forget?.();
        }
      } finally {
        for (const loop of this.options.loops) if (this.wanted(loop)) await this.startOne(loop);
      }
    });
  }

  /** Stops everything for good. What is waited for now is cut short; the passes under way get `closeMs` to end, so nothing is called after a stop. */
  close(): Promise<void> {
    this.closed = true;
    this.closing.abort();
    return this.inLine(async () => {
      for (const loop of [...this.running]) await this.stopOne(loop);
      let timer: NodeJS.Timeout | undefined;
      await Promise.race([Promise.allSettled([...this.ends.values()]), new Promise((resolve) => (timer = setTimeout(resolve, this.options.closeMs ?? CLOSE_MS)))]);
      clearTimeout(timer);
    });
  }

  private wanted(loop: DomainLoop): boolean {
    return !this.closed && this.options.enabled() && (loop.ready?.() ?? true);
  }

  private async startOne(loop: DomainLoop): Promise<void> {
    // Not beside its own last pass: it is started when that ends (`stopOne`).
    if (this.running.has(loop) || this.ending.has(loop)) return;
    try {
      this.running.add(loop);
      await loop.start();
    } catch (error) {
      this.running.delete(loop);
      this.warn(`${this.options.name}: ${loop.name} did not start`, error);
    }
  }

  private async stopOne(loop: DomainLoop): Promise<void> {
    if (!this.running.delete(loop)) return;
    // The fence first: whatever `stop` does, the passes so far write nothing more.
    loop.fence?.renew();
    try {
      await loop.stop();
    } catch (error) {
      this.warn(`${this.options.name}: ${loop.name} did not stop`, error);
    }
    if (!loop.settled) return;
    const end = loop.settled().catch(() => {});
    this.ends.set(loop, end);
    if (loop.fence) return;
    this.ending.add(loop);
    const ended = () => {
      this.ending.delete(loop);
      if (this.wanted(loop)) void this.reconcile();
    };
    // Left alone here: the caller waits for it by itself, for as long as it does.
    void end.then(ended);
  }

  private async settle(loops: readonly DomainLoop[]): Promise<void> {
    if (loops.length === 0 || this.closing.signal.aborted) return;
    const passes = Promise.allSettled(loops.map((loop) => this.ends.get(loop)));
    let timer: NodeJS.Timeout | undefined;
    let cut: (() => void) | undefined;
    await Promise.race([
      passes,
      new Promise<void>((resolve) => {
        timer = setTimeout(resolve, this.options.settleMs ?? SETTLE_MS);
        cut = resolve;
        this.closing.signal.addEventListener("abort", resolve as () => void, { once: true });
      }),
    ]);
    clearTimeout(timer);
    if (cut) this.closing.signal.removeEventListener("abort", cut);
  }

  private inLine(work: () => Promise<void>): Promise<void> {
    const run = this.tail.then(work, work);
    this.tail = run.catch(() => {});
    return run;
  }
}
