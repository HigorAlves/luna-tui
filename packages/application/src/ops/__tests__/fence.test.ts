import { describe, expect, it } from "vitest";

import { Fence, FencedError } from "../fence.ts";
import { hotPort } from "../hot-port.ts";

const deferred = () => {
  let resolve!: () => void;
  const promise = new Promise<void>((r) => (resolve = r));
  return { promise, resolve };
};

describe("Fence", () => {
  it("lets a pass call its ports until the fence is renewed, and no call after that reaches them", async () => {
    const calls: string[] = [];
    const port = { write: async (what: string) => void calls.push(what) };
    const fence = new Fence();
    const pass = fence.pass();
    const on = pass.guard(port);
    await on.write("one");
    fence.renew();
    await expect(on.write("two")).rejects.toBeInstanceOf(FencedError);
    expect(pass.ended).toBe(true);
    expect(pass.signal.aborted).toBe(true);
    expect(() => pass.check()).toThrow(FencedError);
    await fence.pass().guard(port).write("three");
    expect(calls).toEqual(["one", "three"]);
  });

  it("gives every pass between two renewals the same end, and a refused call that nobody awaits is no unhandled rejection", async () => {
    const unhandled: unknown[] = [];
    const listen = (error: unknown) => void unhandled.push(error);
    process.on("unhandledRejection", listen);
    const fence = new Fence();
    const [a, b] = [fence.pass(), fence.pass()];
    fence.renew();
    expect([a.ended, b.ended, fence.pass().ended]).toEqual([true, true, false]);
    void a.guard({ write: async () => {} }).write();
    void a.call(async () => {})();
    await new Promise((resolve) => setTimeout(resolve, 10));
    process.off("unhandledRejection", listen);
    expect(unhandled).toEqual([]);
  });

  it("keeps a pass on the delegate a hot port had when it began, though the port was swapped since", async () => {
    const service = (name: string) => ({ who: async () => name });
    const hot = hotPort(service("a"));
    const fence = new Fence();
    const on = fence.pass().guard(hot.port);
    hot.swap(service("b"));
    expect(await on.who()).toBe("a");
    expect(await hot.port.who()).toBe("b");
    expect(await fence.pass().guard(hot.port).who()).toBe("b");
  });

  it("does not call a write that comes after an await the fence was renewed in", async () => {
    const wrote: string[] = [];
    const slow = deferred();
    const port = { read: () => slow.promise, write: async () => void wrote.push("x") };
    const fence = new Fence();
    const on = fence.pass().guard(port);
    const run = (async () => {
      await on.read();
      await on.write();
    })();
    fence.renew();
    slow.resolve();
    await expect(run).rejects.toBeInstanceOf(FencedError);
    expect(wrote).toEqual([]);
  });

  it("refuses while its switch is off, without a renewal", async () => {
    let on = true;
    const port = { write: async () => "done" };
    const guarded = new Fence().pass(() => on).guard(port);
    expect(await guarded.write()).toBe("done");
    on = false;
    await expect(guarded.write()).rejects.toBeInstanceOf(FencedError);
  });

  it("guards a callback as it guards a port, calls a class instance with its own private state, and passes what is no method", async () => {
    class Service {
      #n = 0;
      readonly name = "s";
      async next() {
        return ++this.#n;
      }
    }
    const fence = new Fence();
    const pass = fence.pass();
    const on = pass.guard(new Service());
    expect([await on.next(), await on.next(), on.name]).toEqual([1, 2, "s"]);
    const save = pass.call(async (id: string) => `saved ${id}`);
    expect(await save("a")).toBe("saved a");
    fence.renew();
    await expect(save("b")).rejects.toBeInstanceOf(FencedError);
  });
});
