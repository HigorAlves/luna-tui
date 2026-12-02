/** A part's methods, read from it at each call: it may be built later than what holds this. */
export function later<T extends object>(part: () => T): T {
  return new Proxy({} as T, {
    get: (_, key) =>
      (...args: unknown[]) => {
        const target = part();
        return Reflect.apply(Reflect.get(target, key, target) as (...given: unknown[]) => unknown, target, args);
      },
  });
}
