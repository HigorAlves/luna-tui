// A pass that ends with any of several (the loop's and its Jira site's), or as soon as it is found that it may not go on (its area is off). Once it has
// ended it stays ended, so an area that is turned off and on again does not let a pass from before go on.
import { Fence, type Pass } from "@application/ops/fence.ts";

export function joinedPass(passes: readonly Pass[], holds: () => boolean = () => true): Pass {
  const fence = new Fence();
  const own = fence.pass();
  for (const pass of passes) {
    if (pass.signal.aborted) fence.renew();
    else pass.signal.addEventListener("abort", () => fence.renew(), { once: true });
  }
  const ended = (): boolean => {
    if (!own.ended && (passes.some((pass) => pass.ended) || !holds())) fence.renew();
    return own.ended;
  };
  return {
    signal: own.signal,
    get ended() {
      return ended();
    },
    check: () => {
      ended();
      own.check();
    },
    guard<T extends object>(port: T): T {
      const guarded = own.guard(port);
      return new Proxy(guarded, {
        get: (target, key) => {
          const value = Reflect.get(target, key, target) as unknown;
          if (typeof value !== "function") return value;
          return (...args: unknown[]) => {
            ended();
            return Reflect.apply(value, target, args) as unknown;
          };
        },
      });
    },
    call: (fn) => {
      const guarded = own.call(fn);
      return (...args) => {
        ended();
        return guarded(...args);
      };
    },
  };
}
