import { describe, expect, it } from "vitest";

import type { TaskRow } from "@hardness/domain/tasks";
import { fakeGitHub } from "@hardness/testing/github";
import type { StageContext } from "@application/shared/ports.ts";
import type { Decide } from "@application/verify/stages/check-decide.ts";
import { prReviewRunner } from "../pr-review.ts";

const node = { number: 12, title: "Export CSV", body: "Adds the export.", url: "https://github.com/o/a/pull/12", isDraft: false, updatedAt: "t", baseRefName: "main", headRefName: "feat/export", author: { login: "them" }, headRepository: { nameWithOwner: "o/a" }, reviewDecision: null, mergeable: "MERGEABLE", reviewRequests: { nodes: [] }, reviewThreads: { nodes: [] }, commits: { nodes: [] } };
const context = { task: { id: "t1", route: "review", branch: "feat/export", worktreePath: "/wt", repoPath: "/r/a", source: { kind: "github_pr", repo: "o/a", number: 12, url: node.url, headRef: "feat/export", baseRef: "main" } } as unknown as TaskRow, stage: "reviewing", attempt: 1, runId: "r1", approvals: [], signal: new AbortController().signal } as StageContext;

const clean = { verdict: "approve", summary: "Fine.", findings: [], comments: [] };
const DIFF = "diff --git a/a.ts b/a.ts\n--- a/a.ts\n+++ b/a.ts\n@@ -1 +1,2 @@\n x\n+route(export)\n";

function setup(match: { choice: string; confidence: number } | null, body: string | null = "Adds the export route and a CSV writer.") {
  const asked: string[] = [];
  const github = fakeGitHub({ prFacts: async () => ({ ...node, body }) as never, prDiff: async () => DIFF, prFiles: async () => [{ path: "a.ts", additions: 1, deletions: 0 }], prComments: async () => [], viewer: async () => ({ login: "luna" }) as never });
  const decide: Decide = async (pack) => (asked.push(pack), pack === "description_met" && match ? { match } : {});
  const run = prReviewRunner({
    github,
    runPack: async () => ({ outcome: "pass", detail: { answer: clean, summary: "Fine." } }),
    helpers: { run: async () => ({ outcome: "pass", detail: { answer: { summary: "looked", findings: [] } } }), decide },
  });
  return { run, asked };
}

const posted = (result: Awaited<ReturnType<ReturnType<typeof setup>["run"]>>) => (result.requested?.[0] as unknown as { payload: { event: string; body: string; comments: unknown[] } }).payload;

describe("reviewing against the description of the pull request", () => {
  it("asks description_met beside the reviewers, and a description the diff matches changes nothing", async () => {
    const { run, asked } = setup({ choice: "matches", confidence: 0.95 });
    const result = await run(context);
    expect(asked).toContain("description_met");
    expect(result.detail).toMatchObject({ verdict: "approve", description: "matches" });
    expect(posted(result).body).toBe("Fine.");
  });

  it("turns a confident mismatch into a question that the body names, with no line comment, so the review comments", async () => {
    const { run } = setup({ choice: "missing", confidence: 0.9 });
    const result = await run(context);
    expect(result.detail).toMatchObject({ verdict: "comment", description: "missing" });
    expect(result.findings).toMatchObject([{ path: "a.ts", line: 2, severity: "question", title: "The diff does not show all that the description says" }]);
    const review = posted(result);
    expect(review.event).toBe("COMMENT");
    expect(review.body).toBe("Fine. Findings: 1 question. Description: it names a change that the diff does not show.");
    expect(review.comments).toEqual([]);
  });

  it("suggests a description when the pull request has none, and asks no decision for it", async () => {
    const { run, asked } = setup({ choice: "matches", confidence: 0.95 }, null);
    const result = await run(context);
    expect(asked).not.toContain("description_met");
    expect(result.detail).toMatchObject({ verdict: "comment", description: "none" });
    expect(posted(result).body).toBe("Fine. Findings: 1 suggestion. Description: the pull request has none.");
  });

  it("leaves the review as it is when the decision is not sure or gives no answer", async () => {
    for (const [match, result] of [[{ choice: "undeclared", confidence: 0.5 }, "unsure"], [null, "unchecked"]] as const) {
      const { run } = setup(match);
      const out = await run(context);
      expect(out.detail).toMatchObject({ verdict: "approve", description: result });
      expect(out.findings).toEqual([]);
    }
  });
});
