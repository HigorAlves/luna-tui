import { Fence } from "@hardness/application/ops";
import { describe, expect, it } from "vitest";

import { later } from "../later.ts";

describe("later", () => {
  it("reads the part's method at each call, so a part built after the holder still answers", async () => {
    let part: { ping(): Promise<string> } | null = null;
    const port = later(() => part!);
    part = { ping: async () => "pong" };
    expect(await port.ping()).toBe("pong");
  });

  it("can be guarded by a fence pass: a symbol key is not a method of the part", async () => {
    // A pass reads a hot port's hidden symbol off what it guards; a later() port once answered it with a wrapper and every guarded call failed.
    const port = later(() => ({ ping: async () => "pong" }));
    const guarded = new Fence().pass().guard(port);
    expect(await guarded.ping()).toBe("pong");
  });
});
