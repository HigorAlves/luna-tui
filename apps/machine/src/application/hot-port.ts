// A port that stays the same object while what is behind it is swapped: everything built over it at boot goes on with the new one. A call already made
// finishes on the delegate it began on; the next call, from whoever held the port or one of its methods, goes to the new one.
export interface HotPort<T extends object> {
  readonly port: T;
  swap(next: T): void;
}

const CAPTURE = Symbol("the delegate behind a hot port");

/** What is behind a hot port now, for a pass that must not change client half-way; any other port is itself. */
export function capture<T extends object>(port: T): T {
  const current = (port as { [CAPTURE]?: () => T })[CAPTURE];
  return typeof current === "function" ? current() : port;
}

export function hotPort<T extends object>(first: T): HotPort<T> {
  let current = first;
  const methods = new Map<PropertyKey, unknown>();
  const port = new Proxy({} as T, {
    get(_, key) {
      if (key === CAPTURE) return () => current;
      const value = Reflect.get(current, key, current) as unknown;
      if (typeof value !== "function") return value;
      // One function per name, so a method taken off the port before a swap follows it too.
      if (!methods.has(key))
        methods.set(key, (...args: unknown[]) => {
          const method = Reflect.get(current, key, current) as unknown;
          if (typeof method !== "function") throw new TypeError(`${String(key)} is not available now`);
          return Reflect.apply(method, current, args) as unknown;
        });
      return methods.get(key);
    },
    has: (_, key) => Reflect.has(current, key),
    set: () => false,
    defineProperty: () => false,
    deleteProperty: () => false,
  });
  return {
    port,
    swap: (next) => {
      current = next;
    },
  };
}
