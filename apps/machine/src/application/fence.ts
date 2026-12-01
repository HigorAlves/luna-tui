// What keeps a loop that was stopped from writing. A pass of a loop (one poll, one reaction) takes a `Pass` as it begins and calls its ports through it.
// When the loop is stopped, disabled, or its credential changes, the fence is renewed: the passes so far have ended, and none of their calls reaches a port
// any more. A call already made is not undone; everything after its await is refused.
//
//   private readonly fence = new Fence();                 // one per loop; give it to the loop as `fence`, or renew it in start() and stop()
//   async poll() {
//     const pass = this.fence.pass();
//     const jira = pass.guard(this.options.jira);         // bound to the client a hot port has now, for the whole pass
//     const pipeline = pass.guard(this.options.pipeline);
//     const issue = await jira.issue(key);                // rejects with a FencedError once the pass has ended
//     pass.check();                                       // before state of your own is changed with what was read
//     await pipeline.setJira(id, link);
//   }
import { capture } from "./hot-port.ts";

/** The pass was stopped: what it was about to do is not done. Not a failure to report. */
export class FencedError extends Error {
  constructor() {
    super("this pass was stopped");
    this.name = "FencedError";
  }
}

export const isFenced = (error: unknown): error is FencedError => error instanceof FencedError;

export interface Pass {
  /** Aborted when the pass ends: for a call that can be cut short. */
  readonly signal: AbortSignal;
  readonly ended: boolean;
  /** Throws a `FencedError` once the pass has ended. */
  check(): void;
  /** The port for this pass: bound to the delegate a hot port has now, and refusing every call once the pass has ended. Its methods must be async. */
  guard<T extends object>(port: T): T;
  /** The same for one async callback. */
  call<A extends unknown[], R>(fn: (...args: A) => Promise<R>): (...args: A) => Promise<R>;
}

class FencedPass implements Pass {
  constructor(
    readonly signal: AbortSignal,
    private readonly wanted: () => boolean,
  ) {}

  get ended(): boolean {
    return this.signal.aborted || !this.wanted();
  }

  check(): void {
    if (this.ended) throw new FencedError();
  }

  guard<T extends object>(port: T): T {
    const target = capture(port);
    return new Proxy({} as T, {
      get: (_, key) => {
        const value = Reflect.get(target, key, target) as unknown;
        if (typeof value !== "function") return value;
        return (...args: unknown[]) => (this.ended ? refused() : (Reflect.apply(value, target, args) as unknown));
      },
      has: (_, key) => Reflect.has(target, key),
    });
  }

  call<A extends unknown[], R>(fn: (...args: A) => Promise<R>): (...args: A) => Promise<R> {
    return (...args) => (this.ended ? (refused() as Promise<never>) : fn(...args));
  }
}

/** A rejection, not a throw, so `.catch()` on the call works; marked handled, so one that nobody awaits ends nothing. */
function refused(): Promise<never> {
  const rejection = Promise.reject(new FencedError());
  rejection.catch(() => {});
  return rejection;
}

export class Fence {
  private controller = new AbortController();

  /** A pass that ends at the next `renew`, and while `wanted` says no (an area's switch): asked again before each call. */
  pass(wanted: () => boolean = () => true): Pass {
    return new FencedPass(this.controller.signal, wanted);
  }

  /** Ends every pass taken so far. */
  renew(): void {
    this.controller.abort();
    this.controller = new AbortController();
  }
}
