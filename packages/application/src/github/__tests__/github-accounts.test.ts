import { describe, expect, it } from "vitest";

import { heardPicks, memoryPicks } from "../github-accounts.ts";

describe("heardPicks: forgetting an account's choices", () => {
  it("is heard only when it took a choice away: a change of what the routing is, and nothing else", async () => {
    const picks = heardPicks(memoryPicks());
    let heard = 0;
    picks.onChange(() => void heard++);
    await picks.forget("c1");
    expect(heard).toBe(0);
    await picks.setOwner("github.com", "acme", "c2");
    heard = 0;
    await picks.forget("c1");
    expect(heard).toBe(0);
    await picks.setRepo("github.com", "acme", "web", "c1");
    heard = 0;
    await picks.forget("c1");
    expect(heard).toBe(1);
    expect((await picks.all()).repos).toEqual({});
    expect((await picks.all()).owners).toEqual({ "github.com/acme": "c2" });
  });
});
