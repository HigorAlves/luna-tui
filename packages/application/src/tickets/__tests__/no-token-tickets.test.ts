import { describe, expect, it } from "vitest";

import { noTokenTickets } from "../tickets.ts";

describe("the port with no token", () => {
  it("fails every call with one clear reason", async () => {
    const port = noTokenTickets();
    const origin = { tool: "jira", key: "A-1", type: "Story", permalink: "https://x" } as never;
    await expect(port.listInScope({})).rejects.toThrow(/token/i);
    await expect(port.comment("A-1", "x")).rejects.toThrow(/token/i);
    await expect(port.create(origin, { title: "t", body: "b" })).rejects.toThrow(/token/i);
  });
});
