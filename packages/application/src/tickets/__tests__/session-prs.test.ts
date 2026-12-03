import { describe, expect, it } from "vitest";

import { GitHubError } from "@application/shared/github.ts";
import { sessionPrReader } from "../session-prs.ts";

const reader = (pr: { merged: boolean; state: "open" | "closed" }, base = "main", dflt: string | null = "main") => {
  const asked: string[] = [];
  return { asked, reader: sessionPrReader({ defaultBranch: async () => dflt, prFacts: async () => ({ headRefName: "luna/14", baseRefName: base, headRepository: { nameWithOwner: "acme/web" } }) as never, prMerged: async (slug, number) => (asked.push(`${slug}#${number}`), { ...pr, mergedSha: null, mergedAt: null }) }) };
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

  it("says merged only of a merge into the default branch: one into another branch closes nothing", async () => {
    expect(await reader({ merged: true, state: "closed" }, "Main", "main").reader.state("github.com/acme/web", 7)).toBe("merged");
    expect(await reader({ merged: true, state: "closed" }, "release/2", "main").reader.state("github.com/acme/web", 7)).toBe("closed");
  });

  it("says nothing of a merge whose default branch cannot be read: the ticket waits", async () => {
    await expect(reader({ merged: true, state: "closed" }, "main", null).reader.state("github.com/acme/web", 7)).rejects.toThrow(/default branch/);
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
    const failing = (error: Error) => sessionPrReader({ defaultBranch: async () => "main", prMerged: async () => Promise.reject(new Error("not asked")), prFacts: async () => Promise.reject(error) });
    expect(await failing(new GitHubError("no such PR", undefined, "NOT_FOUND")).facts("github.com/acme/web", 7)).toBeNull();
    await expect(failing(new GitHubError("bad gateway", 502)).facts("github.com/acme/web", 7)).rejects.toThrow("bad gateway");
  });
});
