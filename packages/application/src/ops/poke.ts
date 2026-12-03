// Many pokes, one run: a burst of changes becomes one run `waitMs` after its first, runs never overlap, and what was poked while one ran is taken by the next.
export class Poke<T> {
  private waiting = new Set<T>();
  private timer: NodeJS.Timeout | undefined;
  private running: Promise<void> | null = null;

  constructor(
    private readonly run: (what: ReadonlySet<T>) => Promise<void>,
    private readonly waitMs: number,
    private readonly warn: (error: unknown) => void,
  ) {}

  poke(...what: T[]): void {
    for (const one of what) this.waiting.add(one);
    if (this.timer || this.running) return;
    this.timer = setTimeout(() => void this.flush(), this.waitMs);
    this.timer.unref();
  }

  /** Runs what waits now, after a run that is going on. */
  async flush(): Promise<void> {
    clearTimeout(this.timer);
    this.timer = undefined;
    while (this.running) await this.running;
    if (this.waiting.size === 0) return;
    const what = this.waiting;
    this.waiting = new Set();
    this.running = this.run(what)
      .catch(this.warn)
      .finally(() => {
        this.running = null;
        if (this.waiting.size > 0) this.poke();
      });
    await this.running;
  }

  /** Drops what waits and lets a run that is going on end. */
  async stop(): Promise<void> {
    clearTimeout(this.timer);
    this.timer = undefined;
    this.waiting.clear();
    await this.running;
  }
}
