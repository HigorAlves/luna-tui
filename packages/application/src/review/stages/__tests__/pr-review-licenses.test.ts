import type { ReviewContext } from "@hardness/contracts";
import { describe, expect, it } from "vitest";

import type { TaskRow } from "@hardness/domain/tasks";
import { fakeGitHub } from "@hardness/testing/github";
import type { StageContext } from "@application/shared/ports.ts";
import { prReviewRunner } from "../pr-review.ts";

const node = { number: 12, title: "Export CSV", body: "Adds the export.", url: "https://github.com/o/a/pull/12", isDraft: false, updatedAt: "t", baseRefName: "main", headRefName: "feat/export", author: { login: "them" }, headRepository: { nameWithOwner: "o/a" }, reviewDecision: null, mergeable: "MERGEABLE", reviewRequests: { nodes: [] }, reviewThreads: { nodes: [] }, commits: { nodes: [] } };
const context = { task: { id: "t1", route: "review", branch: "feat/export", worktreePath: "/wt", repoPath: "/r/a", source: { kind: "github_pr", repo: "o/a", number: 12, url: node.url, headRef: "feat/export", baseRef: "main" } } as unknown as TaskRow, stage: "reviewing", attempt: 1, runId: "r1", approvals: [], signal: new AbortController().signal } as StageContext;

const clean = { verdict: "approve", summary: "Fine.", findings: [], comments: [] };

function setup(licenses?: { allow: string[]; deny: string[] }) {
  const github = fakeGitHub({ prFacts: async () => node as never, prDiff: async () => "diff --git a/a.ts b/a.ts\n+route(export)\n", prFiles: async () => [{ path: "a.ts", additions: 1, deletions: 0 }], prComments: async () => [], viewer: async () => ({ login: "luna" }) as never });
  const seen: Record<string, ReviewContext> = {};
  let main: ReviewContext | null = null;
  const run = prReviewRunner({
    github,
    runPack: async (_c, review) => ((main = review), { outcome: "pass", detail: { answer: clean, summary: "Fine." } }),
    helpers: { run: async (_c, pack, review) => ((seen[pack] = review), { outcome: "pass", detail: { answer: { summary: "looked", findings: [] } } }), decide: null },
    limits: async () => ({ shardLines: 4000, maxShards: 25, ...(licenses ? { licenses } : {}) }),
  });
  return { run, seen, main: () => main };
}

describe("the repository's licence policy in a review", () => {
  it("reaches the supply chain pass, and no other reviewer", async () => {
    const policy = { allow: ["MIT", "Apache-2.0"], deny: ["AGPL-3.0"] };
    const { run, seen, main } = setup(policy);
    await run(context);
    expect(seen.review_supply!.licenses).toEqual(policy);
    expect(seen.review_security!.licenses).toBeUndefined();
    expect(main()!.licenses).toBeUndefined();
  });

  it("is left out when the repository names no licence", async () => {
    for (const licenses of [undefined, { allow: [], deny: [] }]) {
      const { run, seen } = setup(licenses);
      await run(context);
      expect(seen.review_supply).toBeDefined();
      expect(seen.review_supply!.licenses).toBeUndefined();
    }
  });
});
