import { describe, expect, it } from "vitest";

import { CI_WAIT_KEY, NO_RETRIES, type TaskRow } from "@hardness/domain/tasks";
import { fakeGitHub } from "@hardness/testing/github";
import type { StageContext } from "@application/shared/ports.ts";
import { prReviewRunner } from "../pr-review.ts";

const node = { number: 12, title: "Export CSV", body: "Adds the export.", url: "https://github.com/o/a/pull/12", isDraft: false, updatedAt: "t", baseRefName: "main", headRefName: "feat/export", author: { login: "them" }, headRepository: { nameWithOwner: "o/a" }, reviewDecision: null, mergeable: "MERGEABLE", reviewRequests: { nodes: [] }, reviewThreads: { nodes: [] }, commits: { nodes: [] } };
const context = { task: { id: "t1", route: "review", branch: "feat/export", worktreePath: "/wt", repoPath: "/r/a", source: { kind: "github_pr", repo: "o/a", number: 12, url: node.url, headRef: "feat/export", baseRef: "main" } } as unknown as TaskRow, stage: "reviewing", attempt: 1, runId: "r1", approvals: [], signal: new AbortController().signal } as StageContext;

type Check = { name: string; status: string; conclusion: string | null };
const run = (name: string, state: "ok" | "red" | "running"): Check => ({ name, status: state === "running" ? "IN_PROGRESS" : "COMPLETED", conclusion: state === "running" ? null : state === "red" ? "FAILURE" : "SUCCESS" });
const clean = { verdict: "approve", summary: "Fine.", findings: [], comments: [] };

function setup(checks: Check[] | null, opts: { wait?: boolean | null; task?: Partial<TaskRow>; approvals?: StageContext["approvals"] } = {}) {
  const commit = { oid: "sha1", committedDate: "t", statusCheckRollup: checks === null ? null : { state: "X", contexts: { nodes: checks.map((c) => ({ __typename: "CheckRun", detailsUrl: null, ...c })) } } };
  const github = fakeGitHub({ prFacts: async () => ({ ...node, commits: { nodes: [{ commit }] } }) as never, prDiff: async () => "diff --git a/a.ts b/a.ts\n+route(export)\n", prFiles: async () => [{ path: "a.ts", additions: 1, deletions: 0 }], prComments: async () => [], viewer: async () => ({ login: "luna" }) as never });
  let reviewed = 0;
  const runner = prReviewRunner({
    github,
    runPack: async () => (reviewed++, { outcome: "pass", detail: { answer: clean, summary: "Fine." } }),
    ...(opts.wait === null ? {} : { waitForCi: async () => opts.wait ?? true }),
  });
  const ctx = { ...context, task: { ...context.task, ...opts.task }, ...(opts.approvals ? { approvals: opts.approvals } : {}) } as StageContext;
  return { result: () => runner(ctx), reviewed: () => reviewed, diffs: () => github.prDiff.mock.calls.length };
}

describe("a review waits for the PR's checks", () => {
  it("does not review while a check runs: the card watches the PR, and the detail says what it waits for", async () => {
    const { result, reviewed, diffs } = setup([run("build", "ok"), run("test", "running"), run("lint", "running")]);
    const out = await result();
    expect(out.outcome).toBe("pass");
    expect(out.detail).toMatchObject({ reason: "ci_wait", posted: false, ci: { state: "pending", head: "sha1", passed: 1, total: 3, failing: [] } });
    expect(out.detail!.summary).toBe("Not reviewed yet: 2 of 3 checks of this pull request are still running. The review starts when they are green. Send the card back to review it now.");
    expect(reviewed()).toBe(0);
    expect(diffs()).toBe(0);
  });

  it("does not review a PR with a red check, and names the checks that failed", async () => {
    const { result, reviewed } = setup([run("build", "ok"), run("test", "red"), run("lint", "red"), run("e2e", "running")]);
    const out = await result();
    expect(out.detail).toMatchObject({ reason: "ci_wait", ci: { state: "failure", passed: 1, total: 4, failing: ["test", "lint"] } });
    expect(out.detail!.summary).toBe("Not reviewed: 2 of 4 checks of this pull request failed (test, lint). The review starts when they are green. Send the card back to review it now.");
    expect(reviewed()).toBe(0);
  });

  it("reviews when every check is green, and when the PR has no checks", async () => {
    for (const checks of [[run("build", "ok")], [], null]) {
      const { result, reviewed } = setup(checks);
      const out = await result();
      expect(out.detail).toMatchObject({ reason: "verdict" });
      expect(reviewed()).toBe(1);
    }
  });

  it("reviews whatever the checks say when the repository turned the wait off, and when nothing says to wait", async () => {
    for (const wait of [false, null]) {
      const { result, reviewed } = setup([run("test", "red")], { wait });
      expect((await result()).detail).toMatchObject({ reason: "verdict" });
      expect(reviewed()).toBe(1);
    }
  });

  it("reviews at once when a person sent the waiting card back: the card still carries the wait's mark", async () => {
    const { result, reviewed } = setup([run("test", "running")], { task: { retries: { ...NO_RETRIES, watchKey: CI_WAIT_KEY } } });
    expect((await result()).detail).toMatchObject({ reason: "verdict" });
    expect(reviewed()).toBe(1);
  });

  it("waits again when the watch sent the card back and a check is running once more", async () => {
    const { result, reviewed } = setup([run("test", "running")], { task: { retries: { ...NO_RETRIES, watchKey: "ci-ok:sha1" } } });
    expect((await result()).detail).toMatchObject({ reason: "ci_wait" });
    expect(reviewed()).toBe(0);
  });
});
