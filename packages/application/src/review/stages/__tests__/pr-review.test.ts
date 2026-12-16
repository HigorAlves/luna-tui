import { describe, expect, it, vi } from "vitest";

import type { ApprovalRow, TaskRow } from "@hardness/domain/tasks";
import { fakeGitHub } from "@hardness/testing/github";
import { fakeJira } from "@hardness/testing/jira";
import type { TruthSink } from "@application/agents/decision-truth.ts";
import type { Jira } from "@application/jira/jira.ts";
import { GitHubError, type ReviewPost } from "@application/shared/github.ts";
import type { LinkableCard, PrLinkDeps } from "../../pr-link.ts";
import type { StageContext, StageResult } from "@application/shared/ports.ts";
import { MAX_INLINE_COMMENTS, type PrReviewDeps, capComments, postVerdictRunner, prReviewRunner } from "../pr-review.ts";

const node = {
  number: 12,
  title: "Export CSV",
  body: "Adds the export.",
  url: "https://github.com/o/a/pull/12",
  isDraft: false,
  updatedAt: "t",
  baseRefName: "main",
  headRefName: "feat/export",
  author: { login: "them" },
  headRepository: { nameWithOwner: "o/a" },
  reviewDecision: null,
  mergeable: "MERGEABLE",
  reviewRequests: { nodes: [] },
  reviewThreads: { nodes: [] },
  commits: { nodes: [] },
};

function setup(answer: Record<string, unknown> | null, opts: { postFails?: boolean; title?: string; jira?: Jira; projects?: () => Promise<string[]>; links?: PrReviewDeps["links"]; localDiff?: PrReviewDeps["localDiff"]; githubDiff?: () => Promise<string> } = {}) {
  const github = fakeGitHub({
    prFacts: async () => (opts.title ? { ...node, title: opts.title } : node) as never,
    prDiff: opts.githubDiff ?? (async () => "diff --git a/a.ts b/a.ts\n+export const x = 1;\n"),
    prFiles: async () => [{ path: "a.ts", additions: 1, deletions: 0 }],
    prComments: async () => [{ path: "a.ts", line: 1, author: "x", body: "old" }],
    postReview: async () => {
      if (opts.postFails) throw new Error("posting a review failed (422): Unprocessable");
    },
  });
  let seen: unknown;
  const runPack = async (_context: StageContext, review: unknown): Promise<StageResult> => {
    seen = review;
    return answer ? { outcome: "pass", detail: { answer, summary: String(answer.summary) } } : { outcome: "escalated", detail: { reason: "unclear" } };
  };
  const context = {
    task: {
      id: "t1",
      route: "review",
      branch: "feat/export",
      worktreePath: "/wt",
      repoPath: "/r/a",
      source: { kind: "github_pr", repo: "o/a", number: 12, url: node.url, headRef: "feat/export", baseRef: "main" },
    } as unknown as TaskRow,
    stage: "reviewing",
    attempt: 1,
    runId: "r1",
    approvals: [],
    signal: new AbortController().signal,
  } as StageContext;
  return { run: prReviewRunner({ github, runPack, ...(opts.localDiff ? { localDiff: opts.localDiff } : {}), ...(opts.jira ? { jira: opts.jira } : {}), ...(opts.projects ? { projects: opts.projects } : {}), ...(opts.links ? { links: opts.links } : {}) }), context, github, review: () => seen };
}

const posted = (github: ReturnType<typeof fakeGitHub>) => github.postReview.mock.calls;

describe("reviewing", () => {
  it("hands the pack the diff, files and existing comments, posts nothing, and waits for you with the whole review", async () => {
    const { run, context, github, review } = setup({
      verdict: "comment",
      summary: "Two nits.",
      findings: [{ path: "a.ts", line: 1, severity: "nit", title: "nit", body: "nit", confidence: 0.9 }],
      comments: [{ path: "a.ts", line: 1, side: "RIGHT", body: "nit" }],
    });
    const result = await run(context);
    expect(review()).toMatchObject({
      pr: { repo: "o/a", number: 12, title: "Export CSV", body: "Adds the export.", author: "them", baseRef: "main", headRef: "feat/export" },
      files: [{ path: "a.ts", additions: 1, deletions: 0 }],
      existingComments: [{ path: "a.ts", line: 1, author: "x", body: "old" }],
    });
    expect(String((review() as { diff: string }).diff)).toContain("+export const x = 1;");
    expect(posted(github)).toHaveLength(0);
    // Nits alone approve, whatever the model said, and each comment says it is one.
    expect(result).toMatchObject({ outcome: "pass", detail: { verdict: "approve", modelVerdict: "comment", posted: false, reason: "verdict", comments: 1 } });
    expect(result.requested).toEqual([
      { kind: "pr_review_post", target: node.url, payload: { event: "APPROVE", body: "Two nits. Findings: 1 nit.", comments: [{ path: "a.ts", line: 1, side: "RIGHT", body: "[Nit] nit" }] } },
    ]);
  });

  it("waits for you with the verdict and its comments when it is approve or request changes", async () => {
    const { run, context, github } = setup({ verdict: "request_changes", summary: "Blocking.", findings: [{ path: "a.ts", line: 1, severity: "bug", title: "bug", body: "bug", confidence: 0.9 }], comments: [{ path: "a.ts", line: 1, body: "bug" }] });
    const result = await run(context);
    expect(posted(github)).toHaveLength(0);
    expect(result).toMatchObject({ outcome: "pass", detail: { reason: "verdict", verdict: "request_changes", posted: false } });
    expect(result.requested).toEqual([
      { kind: "pr_review_post", target: node.url, payload: { event: "REQUEST_CHANGES", body: "Blocking. Findings: 1 bug.", comments: [{ path: "a.ts", line: 1, side: "RIGHT", body: "[Bug] bug" }] } },
    ]);
  });

  it("waits for you even with no comment, and passes an escalation through", async () => {
    const quiet = setup({ verdict: "approve", summary: "Looks fine.", findings: [], comments: [] });
    const result = await quiet.run(quiet.context);
    expect(posted(quiet.github)).toHaveLength(0);
    expect(result.detail).toMatchObject({ posted: false, reason: "verdict" });
    const escalated = setup(null);
    expect((await escalated.run(escalated.context)).outcome).toBe("escalated");
  });
});

describe("reviewing against the Jira tickets the PR names", () => {
  const answer = { verdict: "approve", summary: "Fine.", findings: [], comments: [] };
  const issues = [{ key: "DISC-939", summary: "Stale feedback", issueType: "Bug", status: "In Review", description: "Do it.\n\n## Acceptance criteria\n- removes rows" }];

  it("hands the pack the tickets the title names and puts their keys and summaries in the stage detail", async () => {
    const { run, context, review } = setup(answer, { title: "Export CSV (DISC-939)", jira: fakeJira({ issues }) });
    const result = await run(context);
    expect((review() as { tickets: unknown[] }).tickets).toEqual([
      expect.objectContaining({ key: "DISC-939", url: "https://acme.atlassian.net/browse/DISC-939", type: "Bug", status: "In Review", summary: "Stale feedback", acceptanceCriteria: "- removes rows" }),
    ]);
    expect(result.detail).toMatchObject({ tickets: [{ key: "DISC-939", url: "https://acme.atlassian.net/browse/DISC-939", summary: "Stale feedback" }] });
  });

  it("skips a ticket Jira fails on without failing the review", async () => {
    const jira = fakeJira({ issues });
    const base = jira.issue.bind(jira);
    const flaky: Jira = { ...jira, issue: async (key) => (key === "DISC-1" ? Promise.reject(new Error("boom")) : base(key)) };
    const { run, context, review } = setup(answer, { title: "DISC-1 Export", jira: flaky });
    const first = await run(context);
    expect(first.outcome).toBe("pass");
    expect((review() as { tickets: unknown[] }).tickets).toEqual([]);
    expect(first.detail).not.toHaveProperty("tickets");
  });

  it("gives no tickets without a Jira port, and none outside the repo's projects", async () => {
    const bare = setup(answer, { title: "Export CSV (DISC-939)" });
    await bare.run(bare.context);
    expect((bare.review() as { tickets?: unknown[] }).tickets ?? []).toEqual([]);
    const other = setup(answer, { title: "Export CSV (DISC-939)", jira: fakeJira({ issues }), projects: async () => ["PLAT"] });
    await other.run(other.context);
    expect((other.review() as { tickets?: unknown[] }).tickets ?? []).toEqual([]);
  });
});

describe("reviewing against the board cards and tickets the PR is linked to", () => {
  const answer = { verdict: "approve", summary: "Fine.", findings: [], comments: [] };
  const issues = [
    { key: "DISC-939", summary: "Stale feedback", issueType: "Bug", status: "In Review", description: "Do it." },
    { key: "DISC-12", summary: "Export to CSV", issueType: "Story", status: "To Do", description: "Users want a CSV." },
  ];
  const jiraLink = (key: string) => ({ key, url: `https://acme.atlassian.net/browse/${key}`, issueType: "Story", status: "To Do", priority: null, dueAt: null, syncedAt: null, blocked: null });
  const card = (over: Partial<LinkableCard> & { id: string }): LinkableCard => ({ title: `Card ${over.id}`, description: "", criteria: [], state: "implementing", route: "feature", repoPath: "/r/a", branch: null, source: null, jira: null, stateSince: null, ...over });
  const links = (cards: LinkableCard[], extra: Partial<PrLinkDeps> = {}) => {
    const record = vi.fn(async (_taskId: string, _links: unknown, _pr: unknown) => {});
    return { record, deps: { cards: async () => cards, prUrls: async () => [] as string[], record, ...extra } satisfies PrReviewDeps["links"] };
  };
  const decision = (answer: Record<string, unknown>) => {
    const decide = vi.fn(async (_context: unknown) => answer);
    return { decide, decision: { available: async () => true, decide, overrides: async () => ({}) } };
  };

  it("hands the pack a card matched by its branch, with its criteria and description, and records the link on the review and the card", async () => {
    const board = [card({ id: "c1", title: "Export CSV", description: "Add the export.", criteria: ["rows are exported"], branch: "feat/export" }), card({ id: "c2", branch: "feat/other" })];
    const { record, deps } = links(board);
    const { run, context, review } = setup(answer, { links: deps });
    const result = await run(context);
    expect((review() as { cards: unknown[] }).cards).toEqual([{ id: "c1", title: "Export CSV", criteria: ["rows are exported"], description: "Add the export." }]);
    const expected = { at: expect.any(String), jira: [], cards: [{ id: "c1", title: "Export CSV", how: "fact", fact: "branch" }] };
    expect(result.detail).toMatchObject({ links: expected });
    expect(record).toHaveBeenCalledTimes(1);
    expect(record).toHaveBeenCalledWith("t1", expected, { url: node.url, number: 12, repo: "o/a" });
  });

  it("fetches the Jira ticket of a linked card that the PR did not name and reads it like a named one", async () => {
    const { deps } = links([card({ id: "c1", branch: "feat/export", jira: jiraLink("DISC-12") })]);
    const { run, context, review } = setup(answer, { jira: fakeJira({ issues }), links: deps });
    const result = await run(context);
    expect((review() as { tickets: Array<{ key: string }> }).tickets.map((t) => t.key)).toEqual(["DISC-12"]);
    expect(result.detail).toMatchObject({
      tickets: [{ key: "DISC-12" }],
      links: { jira: [{ key: "DISC-12", url: "https://acme.atlassian.net/browse/DISC-12", summary: "Export to CSV", how: "fact" }], cards: [{ id: "c1", how: "fact", fact: "branch" }] },
    });
  });

  it("marks a ticket the PR names as `key`, and never asks the decision", async () => {
    const asked = decision({ match: { choice: "slot1", confidence: 0.99 } });
    const { deps } = links([], { decision: asked.decision });
    const { run, context } = setup(answer, { title: "Export (DISC-939)", jira: fakeJira({ issues }), links: deps });
    const result = await run(context);
    expect(result.detail).toMatchObject({ links: { jira: [{ key: "DISC-939", how: "key" }], cards: [] } });
    expect(asked.decide).not.toHaveBeenCalled();
  });

  it("links what the decision picks above its bar, and the reviewer reads it like a named ticket", async () => {
    const asked = decision({ match: { choice: "slot2", confidence: 0.9 } });
    const board = [card({ id: "c1", title: "Export the table", description: "Add a CSV.", criteria: ["a"] })];
    const { record, deps } = links(board, { decision: asked.decision });
    const { run, context, review } = setup(answer, { jira: fakeJira({ issues: [issues[1]!] }), projects: async () => ["DISC"], links: deps });
    const result = await run(context);
    expect(asked.decide).toHaveBeenCalledTimes(1);
    expect((review() as { cards: Array<{ id: string }> }).cards.map((c) => c.id)).toEqual(["c1"]);
    expect(result.detail).toMatchObject({ links: { jira: [], cards: [{ id: "c1", how: "decision" }] } });
    expect(result.detail).not.toHaveProperty("links.suggestion");
    expect(record).toHaveBeenCalledTimes(1);
  });

  it("under the bar it links nothing, hands the reviewer nothing and keeps the suggestion", async () => {
    const asked = decision({ match: { choice: "slot1", confidence: 0.55 } });
    const { record, deps } = links([], { decision: asked.decision });
    const { run, context, review } = setup(answer, { jira: fakeJira({ issues: [issues[1]!] }), projects: async () => ["DISC"], links: deps });
    const result = await run(context);
    expect((review() as { tickets: unknown[]; cards?: unknown[] }).tickets).toEqual([]);
    expect((review() as { cards?: unknown[] }).cards ?? []).toEqual([]);
    const expected = { at: expect.any(String), jira: [], cards: [], suggestion: { kind: "jira", id: "DISC-12", title: "Export to CSV", confidence: 0.55, url: "https://acme.atlassian.net/browse/DISC-12" } };
    expect(result.detail).toMatchObject({ links: expected });
    expect(record).toHaveBeenCalledWith("t1", expected, expect.anything());
  });

  it("records nothing and puts no links in the detail when nothing linked and nothing was suggested", async () => {
    const { record, deps } = links([card({ id: "c1", branch: "feat/other" })]);
    const { run, context, review } = setup(answer, { links: deps });
    const result = await run(context);
    expect(result.detail).not.toHaveProperty("links");
    expect((review() as { cards?: unknown[] }).cards).toBeUndefined();
    expect(record).not.toHaveBeenCalled();
  });

  it("never fails the review when recording the links fails, and records nothing when the review did not pass", async () => {
    const board = [card({ id: "c1", branch: "feat/export" })];
    const bad = links(board);
    bad.record.mockRejectedValue(new Error("db down"));
    const ok = setup(answer, { links: bad.deps });
    expect((await ok.run(ok.context)).outcome).toBe("pass");
    const failed = links(board);
    const escalated = setup(null, { links: failed.deps });
    expect((await escalated.run(escalated.context)).outcome).toBe("escalated");
    expect(failed.record).not.toHaveBeenCalled();
  });

  it("still reads the cards when Jira is not configured", async () => {
    const { deps } = links([card({ id: "c1", branch: "feat/export", jira: jiraLink("DISC-12") })]);
    const { run, context, review } = setup(answer, { links: deps });
    const result = await run(context);
    expect((review() as { tickets?: unknown[] }).tickets).toBeUndefined();
    expect((review() as { cards: unknown[] }).cards).toHaveLength(1);
    expect(result.detail).toMatchObject({ links: { jira: [], cards: [{ id: "c1" }] } });
  });
});

describe("the verdict, computed from the findings (orc review-contract)", () => {
  const finding = (severity: string) => ({ path: "a.ts", line: 1, severity, title: severity, body: "b", confidence: 0.9 });
  it.each([
    [[], "approve", "APPROVE"],
    [["suggestion"], "comment", "COMMENT"],
    [["question", "nit"], "comment", "COMMENT"],
    [["nit"], "approve", "APPROVE"],
    [["nit", "nit"], "approve", "APPROVE"],
    [["test"], "request_changes", "REQUEST_CHANGES"],
    [["api-surface"], "request_changes", "REQUEST_CHANGES"],
    [["bug", "suggestion"], "request_changes", "REQUEST_CHANGES"],
    [["security"], "request_changes", "REQUEST_CHANGES"],
  ])("%j gives %s whatever the model said", async (severities, verdict, event) => {
    const { run, context } = setup({ verdict: "approve", summary: "Looks good.", findings: (severities as string[]).map(finding), comments: [] });
    const result = await run(context);
    expect(result.detail).toMatchObject({ verdict });
    expect((result.requested?.[0]?.payload as { event: string }).event).toBe(event);
  });

  it("records when the model's own verdict contradicted the findings", async () => {
    const { run, context } = setup({ verdict: "approve", summary: "LGTM.", findings: [finding("bug")], comments: [] });
    const result = await run(context);
    expect(result.detail).toMatchObject({ verdict: "request_changes", modelVerdict: "approve" });
  });
});

describe("posting the verdict", () => {
  const approval = (actions: unknown[], decision: ApprovalRow["decision"] = "approved"): ApprovalRow =>
    ({ id: "a1", taskId: "t1", kind: "awaiting_ship", requested: { actions }, decision, reason: null, response: null, createdAt: new Date(), decidedAt: new Date() }) as ApprovalRow;

  it("posts the review the gate carried, as its event, with its line comments", async () => {
    const github = fakeGitHub({ postReview: async () => {} });
    const run = postVerdictRunner({ github });
    const { context } = setup(null);
    const comments = [{ path: "a.ts", line: 1, side: "RIGHT", body: "nit" }];
    for (const event of ["APPROVE", "REQUEST_CHANGES", "COMMENT"]) {
      const result = await run({ ...context, stage: "shipping", approvals: [approval([{ kind: "pr_review_post", target: node.url, payload: { event, body: "LGTM", comments } }])] });
      expect(result.outcome, event).toBe("pass");
      expect(github.postReview).toHaveBeenLastCalledWith("o/a", 12, { event, body: "LGTM", comments });
    }
  });

  describe("what the person's word at the gate says about finding_confirm", () => {
    const withRecords = (comments: unknown[], extra: Record<string, unknown> = {}): ApprovalRow =>
      ({ ...approval([{ kind: "pr_review_post", target: node.url, payload: { event: "COMMENT", body: "s", comments } }]), requested: { actions: [{ kind: "pr_review_post", target: node.url, payload: { event: "COMMENT", body: "s", comments } }], decisions: { finding_confirm: { "a.ts:1": "rec-a", "b.ts:2": "rec-b" } }, ...extra } }) as ApprovalRow;
    const kept = { path: "a.ts", line: 1, side: "RIGHT", body: "x" };
    const run = (truth: TruthSink, gate: ApprovalRow) => {
      const github = fakeGitHub({ postReview: async () => {} });
      return postVerdictRunner({ github, truth })({ ...setup(null).context, stage: "shipping", approvals: [gate] });
    };

    it("labels a comment that was posted real, and one deleted before posting not real", async () => {
      const truth = { learned: vi.fn(async () => true) } satisfies TruthSink;
      await run(truth, withRecords([kept]));
      expect(truth.learned).toHaveBeenCalledWith(expect.objectContaining({ pack: "finding_confirm", recordId: "rec-a", label: { real: { value: true } }, kind: "person", source: "review_comment_kept", taskId: "t1" }));
      expect(truth.learned).toHaveBeenCalledWith(expect.objectContaining({ pack: "finding_confirm", recordId: "rec-b", label: { real: { value: false } }, kind: "person", source: "review_comment_deleted", taskId: "t1" }));
    });

    it("labels nothing when the post fails, and nothing for a gate that carried no record ids", async () => {
      const truth = { learned: vi.fn(async () => true) } satisfies TruthSink;
      const failing = fakeGitHub({ postReview: async () => { throw new Error("422"); } });
      await postVerdictRunner({ github: failing, truth })({ ...setup(null).context, stage: "shipping", approvals: [withRecords([kept])] });
      await run(truth, approval([{ kind: "pr_review_post", target: node.url, payload: { event: "COMMENT", body: "s", comments: [kept] } }]));
      expect(truth.learned).not.toHaveBeenCalled();
    });
  });

  it("posts a gate stored before the comments rode on it with no comments", async () => {
    const github = fakeGitHub({ postReview: async () => {} });
    const run = postVerdictRunner({ github });
    const { context } = setup(null);
    await run({ ...context, stage: "shipping", approvals: [approval([{ kind: "pr_review_post", target: node.url, payload: { event: "APPROVE", body: "LGTM" } }])] });
    expect(github.postReview).toHaveBeenCalledWith("o/a", 12, { event: "APPROVE", body: "LGTM", comments: [] });
  });

  it("posts a re-review's review first, then replies on each thread and resolves the ones marked", async () => {
    const order: string[] = [];
    const github = fakeGitHub({
      postReview: async () => void order.push("review"),
      threadResolved: async () => false,
      replyToThread: async (_slug, id) => void order.push(`reply ${id}`),
      resolveThread: async (_slug, id) => void order.push(`resolve ${id}`),
    });
    const { context } = setup(null);
    const threadReplies = [
      { threadId: "T1", body: "Fixed in `abc1234`.", resolve: true, by: "decision" },
      { threadId: "T2", body: "Still open because x.", resolve: false, by: "reviewer" },
    ];
    const result = await postVerdictRunner({ github })({ ...context, stage: "shipping", approvals: [approval([{ kind: "pr_review_post", target: node.url, payload: { event: "APPROVE", body: "LGTM", comments: [], threadReplies } }])] });
    expect(result.outcome).toBe("pass");
    expect(order).toEqual(["review", "reply T1", "resolve T1", "reply T2"]);
    expect(github.replyToThread).toHaveBeenCalledWith("o/a", "T1", "Fixed in `abc1234`.");
    expect(result.detail).toMatchObject({ posted: "APPROVE", threads: { replied: 2, resolved: 1, skipped: [] } });
  });

  it("skips a thread someone resolved meanwhile, and says so", async () => {
    const github = fakeGitHub({ postReview: async () => {}, threadResolved: async (_slug, id) => id === "T1", replyToThread: async () => {}, resolveThread: async () => {} });
    const { context } = setup(null);
    const result = await postVerdictRunner({ github })({ ...context, stage: "shipping", approvals: [approval([{ kind: "pr_review_post", target: node.url, payload: { event: "COMMENT", body: "s", comments: [], threadReplies: [{ threadId: "T1", body: "a", resolve: true }, { threadId: "T2", body: "b", resolve: true }] } }])] });
    expect(github.replyToThread).toHaveBeenCalledTimes(1);
    expect(result.detail).toMatchObject({ threads: { replied: 1, resolved: 1, skipped: ["T1"] } });
  });

  it("passes with a note when a thread reply is refused after the review was posted, so a retry never posts the review twice", async () => {
    const github = fakeGitHub({ postReview: async () => {}, threadResolved: async () => false, replyToThread: async (_slug, id) => { if (id === "T2") throw new Error("boom"); }, resolveThread: async () => {} });
    const { context } = setup(null);
    const note = vi.fn(async () => {});
    const result = await postVerdictRunner({ github })({ ...context, note, stage: "shipping", approvals: [approval([{ kind: "pr_review_post", target: node.url, payload: { event: "REQUEST_CHANGES", body: "s", comments: [], threadReplies: [{ threadId: "T1", body: "a", resolve: true }, { threadId: "T2", body: "b", resolve: false }] } }])] });
    expect(result.outcome).toBe("pass");
    expect(github.postReview).toHaveBeenCalledTimes(1);
    expect(result.detail).toMatchObject({ posted: "REQUEST_CHANGES", threads: { replied: 1, resolved: 1 } });
    const said = String(result.detail?.threadsError);
    expect(said).toMatch(/review was posted/);
    expect(said).toMatch(/1 reply posted, 1 thread resolved/);
    expect(said).toMatch(/T2/);
    expect(note).toHaveBeenCalledWith(expect.stringMatching(/next re-review/));
  });

  it("touches no thread for a gate with no thread replies", async () => {
    const github = fakeGitHub({ postReview: async () => {} });
    const { context } = setup(null);
    const result = await postVerdictRunner({ github })({ ...context, stage: "shipping", approvals: [approval([{ kind: "pr_review_post", target: node.url, payload: { event: "APPROVE", body: "s", comments: [] } }])] });
    expect(result.outcome).toBe("pass");
    expect(github.threadResolved).not.toHaveBeenCalled();
    expect(result.detail).not.toHaveProperty("threads");
  });

  it("fails with gh's words when the post is refused", async () => {
    const github = fakeGitHub({ postReview: async () => { throw new Error("posting a review failed (422): Unprocessable"); } });
    const run = postVerdictRunner({ github });
    const { context } = setup(null);
    const result = await run({ ...context, stage: "shipping", approvals: [approval([{ kind: "pr_review_post", target: node.url, payload: { event: "COMMENT", body: "s", comments: [] } }])] });
    expect(result.outcome).toBe("fail");
    expect(String(result.detail?.error)).toMatch(/422/);
  });

  describe("a review GitHub cannot place every line comment of (DISCOVER-313: the base merged in after the draft, and three files left the PR's diff)", () => {
    const unresolved = () => new GitHubError('posting a review on o/a#12 failed (422): Unprocessable Entity: "Path could not be resolved, Path could not be resolved"', 422);
    const comments = [
      { path: "kept.ts", line: 3, side: "RIGHT", body: "a guard is missing" },
      { path: "gone.ts", line: 63, side: "RIGHT", body: "this leaks the org id" },
    ];
    const gateOf = (headSha = "aec4e6c7aec4e6c7") => approval([{ kind: "pr_review_post", target: node.url, payload: { event: "REQUEST_CHANGES", body: "Two problems.", comments, headSha } }]);

    it("posts it again on the same commit: the comments on files still in the PR stay inline, the others go into the body by path and line", async () => {
      const calls: ReviewPost[] = [];
      const github = fakeGitHub({ prFiles: async () => [{ path: "kept.ts", additions: 4, deletions: 0 }], postReview: async (_s: string, _n: number, review: ReviewPost) => { calls.push(review); if (calls.length === 1) throw unresolved(); } });
      const { context } = setup(null);
      const result = await postVerdictRunner({ github })({ ...context, stage: "shipping", approvals: [gateOf()] });
      expect(result.outcome).toBe("pass");
      expect(calls).toHaveLength(2);
      expect(calls[1]).toMatchObject({ event: "REQUEST_CHANGES", commitId: "aec4e6c7aec4e6c7", comments: [comments[0]] });
      expect(calls[1]!.body).toMatch(/^Two problems\./);
      expect(calls[1]!.body).toContain("`gone.ts:63`");
      expect(calls[1]!.body).toContain("this leaks the org id");
      expect(result.detail).toMatchObject({ posted: "REQUEST_CHANGES", movedToBody: 1 });
    });

    it("puts every comment in the body when GitHub still cannot place one (a line outside the file's hunks)", async () => {
      const calls: ReviewPost[] = [];
      const github = fakeGitHub({ prFiles: async () => [{ path: "kept.ts", additions: 4, deletions: 0 }], postReview: async (_s: string, _n: number, review: ReviewPost) => { calls.push(review); if (calls.length < 3) throw unresolved(); } });
      const { context } = setup(null);
      const result = await postVerdictRunner({ github })({ ...context, stage: "shipping", approvals: [gateOf()] });
      expect(result.outcome).toBe("pass");
      expect(calls).toHaveLength(3);
      expect(calls[2]).toMatchObject({ commitId: "aec4e6c7aec4e6c7", comments: [] });
      expect(calls[2]!.body).toContain("`kept.ts:3`");
      expect(calls[2]!.body).toContain("`gone.ts:63`");
      expect(result.detail).toMatchObject({ movedToBody: 2 });
    });

    it("escalates as before for any other refusal, and posts nothing twice", async () => {
      const github = fakeGitHub({ prFiles: async () => [], postReview: async () => { throw new GitHubError("posting a review failed (422): Unprocessable Entity: \"Review body is too long\"", 422); } });
      const { context } = setup(null);
      const result = await postVerdictRunner({ github })({ ...context, stage: "shipping", approvals: [gateOf()] });
      expect(result.outcome).toBe("escalated");
      expect(github.postReview).toHaveBeenCalledTimes(1);
    });
  });

  it("fails when the gate carried no review to post", async () => {
    const run = postVerdictRunner({ github: fakeGitHub() });
    const { context } = setup(null);
    const result = await run({ ...context, stage: "shipping", approvals: [approval([])] });
    expect(result.outcome).toBe("fail");
  });
});

describe("the comment cap", () => {
  it("keeps the gravest fifteen and the pack's order among equals", () => {
    const comments = Array.from({ length: 20 }, (_, i) => ({ path: "a.ts", line: i + 1 }));
    const findings = comments.map((c) => ({ ...c, severity: c.line === 20 ? "security" : c.line === 19 ? "bug" : "suggestion" }));
    const kept = capComments(comments, findings).map((c) => c.line);
    expect(kept).toHaveLength(MAX_INLINE_COMMENTS);
    expect(kept.slice(0, 2)).toEqual([20, 19]);
    expect(kept.slice(2)).toEqual([1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13]);
    expect(capComments(comments.slice(0, 3), findings)).toHaveLength(3);
  });
});

describe("reading the PR's diff", () => {
  const bigGithubError = () => Promise.reject(new Error("reading the diff of o/a#12 failed (406): Sorry, the diff exceeded the maximum number of lines (20000)"));
  const answer = { verdict: "approve", summary: "Fine.", findings: [], comments: [] };

  it("reads it with host git in the card's workspace, never asking GitHub, and says where it came from", async () => {
    const githubDiff = vi.fn(bigGithubError);
    const localDiff = vi.fn(async () => "diff --git a/a.ts b/a.ts\n+local\n");
    const { run, context, review } = setup(answer, { githubDiff, localDiff });
    const result = await run(context);
    expect(localDiff).toHaveBeenCalledWith({ repoPath: "/r/a", baseRef: "main", worktree: "/wt" });
    expect(githubDiff).not.toHaveBeenCalled();
    expect(String((review() as { diff: string }).diff)).toContain("+local");
    expect(result).toMatchObject({ outcome: "pass", detail: { diffSource: "local" } });
  });

  it("falls back to GitHub's diff when host git cannot make one, and says so", async () => {
    const localDiff = vi.fn(async () => {
      throw new Error("git fetch origin main failed: offline");
    });
    const { run, context, review } = setup(answer, { localDiff });
    const result = await run(context);
    expect(String((review() as { diff: string }).diff)).toContain("+export const x = 1;");
    expect(result.detail).toMatchObject({ diffSource: "github", diffNote: expect.stringContaining("offline") });
  });

  it("fails with both reasons when neither can read the diff", async () => {
    const localDiff = async () => {
      throw new Error("no merge base");
    };
    const { run, context } = setup(answer, { githubDiff: bigGithubError, localDiff });
    const result = await run(context);
    expect(result.outcome).toBe("fail");
    expect(String((result.detail as { error: string }).error)).toMatch(/406.*no merge base|no merge base.*406/s);
  });
});

describe("leaving out what nobody reviews", () => {
  const answer = { verdict: "approve", summary: "Fine.", findings: [], comments: [] };
  const sec = (path: string, n: number) => `diff --git a/${path} b/${path}\n--- a/${path}\n+++ b/${path}\n@@ -1 +1,${n} @@\n` + Array.from({ length: n }, (_, i) => `+line ${i}`).join("\n") + "\n";

  it("reads the files of the PR from its diff, hands the reviewers none of the lockfile or generated files, and lists them with their line counts", async () => {
    const githubDiff = async () => sec("src/a.ts", 2) + sec("pnpm-lock.yaml", 500) + sec("dist/app.min.js", 3);
    const { run, context, review } = setup(answer, { githubDiff });
    const result = await run(context);
    const seen = review() as { diff: string; files: Array<{ path: string; additions: number }>; skipped: unknown };
    expect(seen.diff).toContain("src/a.ts");
    expect(seen.diff).not.toContain("pnpm-lock.yaml");
    expect(seen.diff).not.toContain("app.min.js");
    expect(seen.files).toEqual([{ path: "src/a.ts", additions: 2, deletions: 0 }]);
    const skipped = [
      { path: "pnpm-lock.yaml", lines: 504, reason: "lockfile" },
      { path: "dist/app.min.js", lines: 7, reason: "generated" },
    ];
    expect(seen.skipped).toEqual(skipped);
    expect(result.detail).toMatchObject({ skipped });
  });

  it("omits the skipped list when every file is read", async () => {
    const { run, context, review } = setup(answer);
    const result = await run(context);
    expect(review()).not.toHaveProperty("skipped");
    expect(result.detail).not.toHaveProperty("skipped");
  });
});

describe("the commit a review is posted on", () => {
  const answer = { verdict: "approve", summary: "Fine.", findings: [], comments: [] };
  const at = (oid: string) => ({ commits: { nodes: [{ commit: { oid, statusCheckRollup: null } }] } });
  const payloadOf = (result: StageResult) => (result.requested![0] as { payload: Record<string, unknown> }).payload;
  const run = async (opts: { localDiff?: PrReviewDeps["localDiff"]; headOf?: PrReviewDeps["headOf"] }) => {
    const github = fakeGitHub({ prFacts: async () => ({ ...node, ...at("listed1") }) as never, prDiff: async () => "diff --git a/a.ts b/a.ts\n+x\n", prFiles: async () => [], prComments: async () => [] });
    const { context } = setup(null);
    return payloadOf(await prReviewRunner({ github, runPack: async () => ({ outcome: "pass", detail: { answer } }), ...opts })(context));
  };

  it("keeps on the draft the commit that was read: the card's head when host git made the diff", async () => {
    expect(await run({ localDiff: async () => "diff --git a/a.ts b/a.ts\n+x\n", headOf: async (path) => `${path}-head` })).toMatchObject({ headSha: "/wt-head" });
  });

  it("keeps the head GitHub had when it gave the diff itself", async () => {
    expect(await run({ headOf: async () => "stale" })).toMatchObject({ headSha: "listed1" });
  });

  const approval = (payload: Record<string, unknown>): ApprovalRow =>
    ({ id: "a1", taskId: "t1", kind: "awaiting_ship", requested: { actions: [{ kind: "pr_review_post", target: node.url, payload }] }, decision: "approved", reason: null, response: null, createdAt: new Date(), decidedAt: new Date() }) as ApprovalRow;

  it("posts the review on that commit, so a later push is not covered by it", async () => {
    const github = fakeGitHub({ postReview: async () => {}, prHeadSha: async () => "abc1234def" });
    const { context } = setup(null);
    await postVerdictRunner({ github })({ ...context, stage: "shipping", approvals: [approval({ event: "APPROVE", body: "LGTM", comments: [], headSha: "abc1234def" })] });
    expect(github.postReview).toHaveBeenCalledWith("o/a", 12, { event: "APPROVE", body: "LGTM", comments: [], commitId: "abc1234def" });
  });

  it("stops for you with GitHub's words when it refuses that commit, and never posts without it", async () => {
    const github = fakeGitHub({ prHeadSha: async () => "abc1234def", postReview: async () => { throw new Error("posting a review on o/a#12 failed (422): No commit found for SHA"); } });
    const { context } = setup(null);
    const threadReplies = [{ threadId: "T1", body: "a", resolve: true }];
    const result = await postVerdictRunner({ github })({ ...context, stage: "shipping", approvals: [approval({ event: "APPROVE", body: "s", comments: [], threadReplies, headSha: "abc1234def" })] });
    expect(result.outcome).toBe("escalated");
    expect(String(result.detail?.reason)).toMatch(/abc1234.*No commit found/);
    expect(github.postReview).toHaveBeenCalledTimes(1);
    expect(github.calls.map((c) => c[0])).toEqual(["prHeadSha", "postReview"]);
  });
});

describe("an approval of a PR that moved since the draft was read", () => {
  const approval = (payload: Record<string, unknown>): ApprovalRow =>
    ({ id: "a1", taskId: "t1", kind: "awaiting_ship", requested: { actions: [{ kind: "pr_review_post", target: node.url, payload }] }, decision: "approved", reason: null, response: null, createdAt: new Date(), decidedAt: new Date() }) as ApprovalRow;
  const threadReplies = [{ threadId: "T1", body: "a", resolve: true }];
  const post = (github: ReturnType<typeof fakeGitHub>, payload: Record<string, unknown>) =>
    postVerdictRunner({ github })({ ...setup(null).context, stage: "shipping", approvals: [approval({ body: "s", comments: [], ...payload })] });
  /** A GitHub that takes anything it is asked to write, with the PR's head as `head` says. */
  const hub = (head: () => Promise<string | null>) => fakeGitHub({ prHeadSha: head, postReview: async () => {}, threadResolved: async () => false, replyToThread: async () => {}, resolveThread: async () => {} });

  it("posts nothing, replies to nothing, and stops the card as head_moved naming both commits", async () => {
    const github = hub(async () => "def5678abc");
    const result = await post(github, { event: "APPROVE", headSha: "abc1234def", threadReplies });
    expect(result).toMatchObject({ outcome: "escalated", detail: { escalation: "head_moved" } });
    expect(String(result.detail?.reason)).toMatch(/abc1234\b.*def5678\b/);
    expect(github.calls.map((c) => c[0])).toEqual(["prHeadSha"]);
  });

  it("posts nothing when the head cannot be read, and says so without calling it moved", async () => {
    for (const head of [async () => Promise.reject(new Error("502")), async () => null]) {
      const github = hub(head);
      const result = await post(github, { event: "APPROVE", headSha: "abc1234def", threadReplies });
      expect(result.outcome).toBe("escalated");
      expect(String(result.detail?.reason)).toMatch(/could not be read/);
      expect(result.detail).not.toHaveProperty("escalation");
      expect(github.calls.map((c) => c[0])).toEqual(["prHeadSha"]);
    }
  });

  it("holds only an approval of a known commit: the other verdicts and older gates post as before", async () => {
    for (const payload of [{ event: "REQUEST_CHANGES", headSha: "abc1234def" }, { event: "COMMENT", headSha: "abc1234def" }, { event: "APPROVE" }]) {
      const github = hub(async () => "def5678abc");
      expect((await post(github, payload)).outcome, payload.event).toBe("pass");
      expect(github.calls.map((c) => c[0])).toEqual(["postReview"]);
    }
  });
});
