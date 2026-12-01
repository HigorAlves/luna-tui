import { describe, expect, it } from "vitest";

import { sessionPrReader } from "./session-prs.ts";

const reader = (pr: { merged: boolean; state: "open" | "closed" }) => {
  const asked: string[] = [];
  return { asked, reader: sessionPrReader({ prMerged: async (slug, number) => (asked.push(`${slug}#${number}`), { ...pr, mergedSha: null, mergedAt: null }) }) };
};

describe("sessionPrReader", () => {
  it.each([
    [{ merged: true, state: "closed" }, "merged"],
    [{ merged: false, state: "closed" }, "closed"],
    [{ merged: false, state: "open" }, "open"],
  ] as const)("says %o is %s, asked by its owner and name", async (pr, state) => {
    const { asked, reader: r } = reader(pr);
    expect(await r.state("github.com/acme/web", 7)).toBe(state);
    expect(asked).toEqual(["acme/web#7"]);
  });

  it("asks nothing of a repository of another host", async () => {
    const { asked, reader: r } = reader({ merged: true, state: "closed" });
    await expect(r.state("ghe.acme.dev/acme/web", 7)).rejects.toThrow(/not on github.com/);
    expect(asked).toEqual([]);
  });
});
