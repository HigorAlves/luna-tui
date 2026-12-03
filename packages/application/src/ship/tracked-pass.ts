// A pass of a loop that does more than one thing with what it reads (the ship watch, the CI watch): its ports through the fence, what it did reach, and whether
// anything was refused. A refusal may be swallowed on its way (a `.catch` that reads it as "nothing there"), so a pass that had one is not believed: its result is
// dropped and the next pass reads again. What did reach a service stays counted, so it is not done twice.
import type { GitExec_from_worktree as GitExec } from "@hardness/adapters/git";
import { type Pass, isFenced } from "@application/ops/fence.ts";

export class TrackedPass {
  /** Calls the fence refused. */
  refused = 0;
  private readonly reached = new Map<string, number>();

  constructor(readonly pass: Pass) {}

  /** How many calls of these names went out. */
  did(...names: string[]): number {
    return names.reduce((sum, name) => sum + (this.reached.get(name) ?? 0), 0);
  }

  guard<T extends object>(port: T): T {
    const held = this.pass.guard(port);
    return new Proxy({} as T, {
      get: (_, key) => {
        const value = Reflect.get(held, key) as unknown;
        if (typeof value !== "function") return value;
        return this.counted(String(key), value as (...args: unknown[]) => Promise<unknown>);
      },
      has: (_, key) => Reflect.has(held, key),
    });
  }

  call<A extends unknown[], R>(name: string, fn: (...args: A) => Promise<R>): (...args: A) => Promise<R> {
    return this.counted(name, this.pass.call(fn));
  }

  /** Git on the host: a push is refused, as a failed command, once the pass has ended; what is local still runs, so a branch that could not be pushed is put back. */
  git(run: GitExec): GitExec {
    return async (...call) => {
      const [command, args] = call;
      if (command !== "git" || !args.includes("push")) return run(...call);
      if (this.pass.ended) {
        this.refused++;
        return { code: 1, stdout: "", stderr: "this pass was stopped: nothing is pushed" };
      }
      const pushed = await run(...call);
      if (pushed.code === 0) this.count("push");
      return pushed;
    };
  }

  private counted<A extends unknown[], R>(name: string, fn: (...args: A) => R): (...args: A) => R {
    return (...args) => {
      const ended = this.pass.ended;
      if (ended) this.refused++;
      else this.count(name);
      const answer = fn(...args);
      // Refused where it was about to go out, after it waited its turn: it never did.
      if (!ended && answer instanceof Promise) {
        answer.catch((error: unknown) => {
          if (!isFenced(error)) return;
          this.refused++;
          this.count(name, -1);
        });
      }
      return answer;
    };
  }

  private count(name: string, by = 1): void {
    this.reached.set(name, (this.reached.get(name) ?? 0) + by);
  }
}
