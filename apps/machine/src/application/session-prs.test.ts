import { describe, expect, it } from "vitest";

import { GitHubError } from "./github.ts";
import { sessionPrReader } from "./session-prs.ts";

const reader = (pr: { merged: boolean; state: "open" | "closed" }) => {
  const asked: string[] = [];
  return { asked, reader: sessionPrReader({ prFacts: async () => ({ headRefName: "luna/14", headRepository: { nameWithOwner: "acme/web" } }) as never, prMerged: async (slug, number) => (asked.push(`${slug}#${number}`), { ...pr, mergedSha: null, mergedAt: null }) }) };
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

  it("says all of it, and nothing for one that is not there; any other failure is GitHub's", async () => {
    const { reader: r } = reader({ merged: false, state: "open" });
    expect(await r.facts("github.com/acme/web", 7)).toEqual({ state: "open", head: "luna/14", headRepo: "acme/web" });
    expect(await r.facts("ghe.acme.dev/acme/web", 7)).toBeNull();
    const failing = (error: Error) => sessionPrReader({ prMerged: async () => Promise.reject(new Error("not asked")), prFacts: async () => Promise.reject(error) });
    expect(await failing(new GitHubError("no such PR", undefined, "NOT_FOUND")).facts("github.com/acme/web", 7)).toBeNull();
    await expect(failing(new GitHubError("bad gateway", 502)).facts("github.com/acme/web", 7)).rejects.toThrow("bad gateway");
  });
});
