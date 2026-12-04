/** A part's methods, read from it at each call: it may be built later than what holds this. */
export function later<T extends object>(part: () => T): T {
  return new Proxy({} as T, {
    // A symbol is never one of the part's methods: a fence pass asks for a hot port's hidden one, and must be told there is none.
    get: (_, key) =>
      typeof key === "symbol"
        ? undefined
        : (...args: unknown[]) => {
            const target = part();
            return Reflect.apply(Reflect.get(target, key, target) as (...given: unknown[]) => unknown, target, args);
          },
  });
}
