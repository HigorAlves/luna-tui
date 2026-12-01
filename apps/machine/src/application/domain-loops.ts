// The loops of one domain, which run only while its settings area is on and it has what it needs (a credential). A change of either starts or stops
// them, and a new credential stops them, waits for the pass under way, swaps the client and starts them again. One step after another, never two.
export interface DomainLoop {
  name: string;
  /** Whether it can run now (its credential is there, its own switch is on). */
  ready?: () => boolean;
  /** May be called again after `stop`. */
  start(): void | Promise<void>;
  stop(): void | Promise<void>;
  /** Resolves once the pass under way has ended. */
  settled?: () => Promise<unknown>;
}

export interface DomainLoopsOptions {
  name: string;
  enabled: () => boolean;
  loops: readonly DomainLoop[];
  /** How long a swap waits for a pass under way before it goes on without it. */
  settleMs?: number;
  warn?: (line: string, error: unknown) => void;
}

const SETTLE_MS = 10_000;

export class DomainLoops {
  private readonly running = new Set<DomainLoop>();
  private tail: Promise<void> = Promise.resolve();
  private closed = false;
  private readonly warn: (line: string, error: unknown) => void;

  constructor(private readonly options: DomainLoopsOptions) {
    this.warn = options.warn ?? ((line, error) => console.warn(line, error));
  }

  get names(): string[] {
    return [...this.running].map((loop) => loop.name);
  }

  /** Starts what should run and stops what should not. */
  reconcile(): Promise<void> {
    return this.inLine(async () => {
      for (const loop of this.options.loops) {
        if (this.wanted(loop)) await this.startOne(loop);
        else await this.stopOne(loop);
      }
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
      } finally {
        for (const loop of this.options.loops) if (this.wanted(loop)) await this.startOne(loop);
      }
    });
  }

  /** Stops everything for good. */
  close(): Promise<void> {
    this.closed = true;
    return this.inLine(async () => {
      for (const loop of [...this.running]) await this.stopOne(loop);
    });
  }

  private wanted(loop: DomainLoop): boolean {
    return !this.closed && this.options.enabled() && (loop.ready?.() ?? true);
  }

  private async startOne(loop: DomainLoop): Promise<void> {
    if (this.running.has(loop)) return;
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
    try {
      await loop.stop();
    } catch (error) {
      this.warn(`${this.options.name}: ${loop.name} did not stop`, error);
    }
  }

  private async settle(loops: readonly DomainLoop[]): Promise<void> {
    const passes = Promise.allSettled(loops.map((loop) => loop.settled?.()));
    let timer: NodeJS.Timeout | undefined;
    await Promise.race([passes, new Promise((resolve) => (timer = setTimeout(resolve, this.options.settleMs ?? SETTLE_MS)))]);
    clearTimeout(timer);
  }

  private inLine(work: () => Promise<void>): Promise<void> {
    const run = this.tail.then(work, work);
    this.tail = run.catch(() => {});
    return run;
  }
}
