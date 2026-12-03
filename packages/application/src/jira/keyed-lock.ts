// One at a time per key: what keeps two requests in this process (an import and the intake, a double click) from acting on one thing at once.
export class KeyedLock {
  private readonly tails = new Map<string, Promise<unknown>>();

  /** Runs `fn` after everything already queued under `key`. A failure before it does not stop it. */
  run<T>(key: string, fn: () => Promise<T>): Promise<T> {
    const out = (this.tails.get(key) ?? Promise.resolve()).then(fn, fn);
    const tail = out.then(
      () => {},
      () => {},
    );
    this.tails.set(key, tail);
    void tail.then(() => {
      if (this.tails.get(key) === tail) this.tails.delete(key);
    });
    return out;
  }
}
