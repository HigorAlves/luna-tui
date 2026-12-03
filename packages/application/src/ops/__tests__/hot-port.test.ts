import { describe, expect, it } from "vitest";

import { hotPort } from "../hot-port.ts";

class Service {
  #calls = 0;
  constructor(readonly name: string, private readonly wait: Promise<void> = Promise.resolve()) {}
  async who(suffix = ""): Promise<string> {
    this.#calls++;
    await this.wait;
    return `${this.name}${suffix}${this.#calls}`;
  }
}

describe("hotPort", () => {
  it("is one object whose next call goes to the new delegate, a method taken before included", async () => {
    const hot = hotPort(new Service("a"));
    const { port } = hot;
    const { who } = port;
    expect(await port.who("-")).toBe("a-1");
    hot.swap(new Service("b"));
    expect(await port.who("-")).toBe("b-1");
    expect(await who()).toBe("b2");
    expect(hot.port).toBe(port);
    expect(port.name).toBe("b");
  });

  it("lets a call in flight finish on the delegate it began on", async () => {
    let go!: () => void;
    const hot = hotPort(new Service("a", new Promise((resolve) => (go = resolve))));
    const inFlight = hot.port.who();
    hot.swap(new Service("b"));
    expect(await hot.port.who()).toBe("b1");
    go();
    expect(await inFlight).toBe("a1");
  });

  it("is not a promise, and nothing is written through it", async () => {
    const hot = hotPort(new Service("a"));
    expect(await Promise.resolve(hot.port)).toBe(hot.port);
    expect(() => {
      (hot.port as unknown as Record<string, unknown>).name = "x";
    }).toThrow();
  });
});
