import type { ReviewContext } from "@hardness/contracts";
import { mkdtemp } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { describe, expect, it, vi } from "vitest";

import type { TaskRow } from "@hardness/domain/tasks";
import { fakeGitHub } from "@hardness/testing/github";
import { type TruthSink, tagged } from "@application/agents/decision-truth.ts";
import { keepThreadDecisions } from "@application/agents/review-truth.ts";
import type { StageContext } from "@application/shared/ports.ts";
import type { Decide } from "@application/verify/stages/check-decide.ts";
import type { ShipDecide } from "@application/ship/stages/ship-fixes.ts";
import { prReviewRunner } from "../pr-review.ts";

const node = { number: 12, title: "Export CSV", body: "Adds the export.", url: "https://github.com/o/a/pull/12", isDraft: false, updatedAt: "t", baseRefName: "main", headRefName: "feat/export", author: { login: "them" }, headRepository: { nameWithOwner: "o/a" }, reviewDecision: null, mergeable: "MERGEABLE", reviewRequests: { nodes: [] }, reviewThreads: { nodes: [] }, commits: { nodes: [] } };
const context = { task: { id: "t1", route: "review", branch: "feat/export", worktreePath: "/wt", repoPath: "/r/a", source: { kind: "github_pr", repo: "o/a", number: 12, url: node.url, headRef: "feat/export", baseRef: "main" } } as unknown as TaskRow, stage: "reviewing", attempt: 1, runId: "r1", approvals: [], signal: new AbortController().signal } as StageContext;

const SINCE = "abc1234def5678";
const HEAD = "9f8e7d6c5b4a3210";
const FULL = "diff --git a/a.ts b/a.ts\n+whole pr\n";
const DELTA = "diff --git a/a.ts b/a.ts\n+only the delta\n";
const clean = { verdict: "approve", summary: "Fine.", findings: [], comments: [] };
const mine = { author: "luna", state: "COMMENTED", commitId: SINCE, at: "2026-11-24T10:00:00Z", association: "MEMBER" };
const thread = (id: string, over: Record<string, unknown> = {}) => ({
  id,
  path: "a.ts",
  line: 3,
  originalLine: 3,
  originalCommit: "old1234",
  comments: [{ author: "luna", body: `problem ${id}`, at: "2026-11-24T10:00:00Z" }, { author: "them", body: `reply ${id}`, at: "2026-11-24T11:00:00Z", association: "NONE" }],
  ...over,
});
const yes = { value: true, p: 0.97 };
const no = { value: false, p: 0.03 };

function setup(opts: { reviews?: unknown[]; threads?: unknown[]; mainAnswer?: unknown; decide?: Decide | null; delta?: string | null; intent?: ShipDecide | null; intentSeen?: unknown[]; ownCommits?: number | null; truth?: TruthSink; stateDir?: string } = {}) {
  const github = fakeGitHub({
    viewer: async () => ({ login: "Luna", teams: [] }),
    prFacts: async () => node as never,
    prDiff: async () => FULL,
    prFiles: async () => [{ path: "a.ts", additions: 1, deletions: 0 }],
    prComments: async () => [],
    prReviews: async () => (opts.reviews ?? [mine]) as never,
    prThreads: async () => (opts.threads ?? []) as never,
  });
  const seen: { review?: ReviewContext; helperReview?: ReviewContext; asked: Array<{ pack: string; check: Record<string, unknown> }>; since: string[]; packs: number; helpers: number } = { asked: [], since: [], packs: 0, helpers: 0 };
  const run = prReviewRunner({
    github,
    runPack: async (_c, review) => ((seen.packs++, seen.review = review), { outcome: "pass", detail: { answer: opts.mainAnswer ?? clean } }),
    helpers: { run: async (_c, _p, review) => ((seen.helpers++, seen.helperReview = review), { outcome: "pass", detail: { answer: { summary: "ok", findings: [] } } }), decide: null },
    rereview: {
      git: {
        head: async () => HEAD,
        diffSince: async (_w, since) => (seen.since.push(since), opts.delta === undefined ? DELTA : opts.delta),
        fileAt: async (_w, rev, path) => `l1\nl2\nl3 at ${rev}:${path}\nl4`,
        ...(opts.ownCommits === undefined ? {} : { ownCommits: async () => opts.ownCommits! }),
      },
      get decide() {
        const d: Decide = async () => ({ addressed: { value: false, p: 0.5 }, reply_holds: { value: false, p: 0.5 } });
        return opts.decide === undefined ? d : opts.decide;
      },
      readNow: async (_w, path, line) => `now ${path}:${line}`,
      ...(opts.truth && opts.stateDir ? { truth: opts.truth, stateDir: opts.stateDir } : {}),
      get intent() {
        const i = opts.intent;
        return i ? (async (pack, ship, repo) => (opts.intentSeen?.push({ pack, ship }), i(pack, ship, repo))) as ShipDecide : null;
      },
    },
  });
  return { run, seen, github };
}

type Payload = { event: string; body: string; comments: unknown[]; threadReplies: Array<{ threadId: string; body: string; resolve: boolean; by: string }> };
const payload = (result: Awaited<ReturnType<ReturnType<typeof setup>["run"]>>) => (result.requested?.[0] as unknown as { payload: Payload }).payload;

describe("a re-review", () => {
  it("runs the normal review when no review of ours exists: the whole diff, no thread read", async () => {
    const { run, seen } = setup({ reviews: [{ ...mine, author: "someone" }], threads: [thread("T1")] });
    const result = await run(context);
    expect(seen.review!.diff).toBe(FULL);
    expect(seen.review!.rereview).toBeUndefined();
    expect(seen.since).toEqual([]);
    expect(payload(result).threadReplies).toBeUndefined();
  });

  it("reviews only the delta since our latest review (found by the viewer's login, whoever posted it), and hands the helpers the delta without the threads", async () => {
    const older = { ...mine, commitId: "0000000aaaa", at: "2026-11-20T10:00:00Z" };
    const { run, seen } = setup({ reviews: [older, mine, { ...mine, author: "other", commitId: "ffff" }], threads: [thread("T1")] });
    await run(context);
    expect(seen.since).toEqual([SINCE]);
    expect(seen.review!.diff).toBe(DELTA);
    expect(seen.review!.rereview).toMatchObject({ since: SINCE });
    expect(seen.review!.rereview!.note).toBeUndefined();
    expect(seen.helperReview!.diff).toBe(DELTA);
    expect(seen.helperReview!.rereview).toBeUndefined();
  });

  it("falls back to the whole diff with a note when our commit is no longer in the branch", async () => {
    const { run, seen } = setup({ delta: null, threads: [thread("T1")] });
    await run(context);
    expect(seen.review!.diff).toBe(FULL);
    expect(seen.review!.rereview!.note).toMatch(/force-push|no longer/i);
  });

  it("settles a fixed thread with a templated reply and a resolve, and keeps it from the reviewer", async () => {
    const { run, seen } = setup({ threads: [thread("T1")], decide: async () => ({ addressed: yes, reply_holds: no }) });
    const result = await run(context);
    expect(payload(result).threadReplies).toEqual([expect.objectContaining({ threadId: "T1", body: "Fixed in `9f8e7d6`.", resolve: true, by: "decision" })]);
    expect(seen.review!.rereview!.threads).toEqual([expect.objectContaining({ id: "T1", settle: "fixed" })]);
    expect(payload(result).event).toBe("APPROVE");
    expect(payload(result).comments).toEqual([]);
    expect(result.detail).toMatchObject({ verdict: "approve", rereview: { since: SINCE, settled: 1, open: 0 } });
  });

  it("settles a thread whose author reply holds, when it is not fixed", async () => {
    const { run } = setup({ threads: [thread("T1")], decide: async () => ({ addressed: no, reply_holds: yes }) });
    const result = await run(context);
    expect(payload(result).threadReplies).toEqual([expect.objectContaining({ threadId: "T1", body: "Fair point, resolving.", resolve: true })]);
  });

  it("does not settle on a reply nobody wrote: no author reply, no reply_holds", async () => {
    const lonely = thread("T1", { comments: [{ author: "luna", body: "problem", at: "t" }] });
    const { run, seen } = setup({ threads: [lonely], decide: async () => ({ addressed: no, reply_holds: yes }), mainAnswer: { ...clean, threads: [{ threadId: "T1", decision: "open", severity: "bug", body: "Still open because nothing changed." }] } });
    const result = await run(context);
    expect(seen.review!.rereview!.threads[0]!.settle).toBe("unsettled");
    expect(payload(result).threadReplies).toEqual([expect.objectContaining({ threadId: "T1", resolve: false, by: "reviewer" })]);
  });

  it("sends a thread the decision is unsure of, or could not read, to the reviewer, and lets an open one block the verdict at its severity", async () => {
    const unsure = async () => ({ addressed: { value: true, p: 0.6 }, reply_holds: no });
    for (const decide of [unsure, null, async () => { throw new Error("jev down"); }]) {
      const { run, seen } = setup({ threads: [thread("T1")], decide: decide as Decide | null, mainAnswer: { ...clean, threads: [{ threadId: "T1", decision: "open", severity: "bug", body: "Still open because the loop still skips a row." }] } });
      const result = await run(context);
      expect(seen.review!.rereview!.threads[0]!.settle).toBe("unsettled");
      expect(payload(result).event).toBe("REQUEST_CHANGES");
      expect(payload(result).threadReplies).toEqual([expect.objectContaining({ threadId: "T1", body: "Still open because the loop still skips a row.", resolve: false, by: "reviewer" })]);
      expect(result.detail).toMatchObject({ verdict: "request_changes", rereview: { settled: 0, open: 1 } });
    }
  });

  it("approves when the reviewer resolves what the decision left and nothing is new", async () => {
    const { run } = setup({ threads: [thread("T1")], mainAnswer: { ...clean, threads: [{ threadId: "T1", decision: "resolve", severity: "nit", body: "Agreed, thanks." }] } });
    const result = await run(context);
    expect(payload(result).event).toBe("APPROVE");
    expect(payload(result).threadReplies).toEqual([expect.objectContaining({ threadId: "T1", body: "Agreed, thanks.", resolve: true, by: "reviewer" })]);
  });

  it("leaves a thread the reviewer did not answer open, with no reply, and it keeps the review from approving", async () => {
    const { run } = setup({ threads: [thread("T1")] });
    const result = await run(context);
    expect(payload(result).threadReplies).toEqual([]);
    expect(payload(result).event).toBe("COMMENT");
    expect(result.detail).toMatchObject({ rereview: { open: 1 } });
  });

  it("still requests changes for a new finding on the delta even when every thread is settled", async () => {
    const finding = { path: "a.ts", line: 1, severity: "bug", title: "New bug", body: "b", confidence: 0.9 };
    const { run } = setup({ threads: [thread("T1")], decide: async () => ({ addressed: yes, reply_holds: no }), mainAnswer: { verdict: "request_changes", summary: "One.", findings: [finding], comments: [{ path: "a.ts", line: 1, side: "RIGHT", body: "New bug" }] } });
    const result = await run(context);
    expect(payload(result).event).toBe("REQUEST_CHANGES");
    expect(payload(result).comments).toHaveLength(1);
    expect(payload(result).threadReplies).toHaveLength(1);
  });

  it("settles only our threads: a thread someone else started is left alone", async () => {
    const theirs = thread("T9", { comments: [{ author: "them", body: "my own thread", at: "t" }] });
    const { run, seen } = setup({ threads: [theirs, thread("T1")], decide: async () => ({ addressed: yes, reply_holds: no }) });
    const result = await run(context);
    expect(seen.review!.rereview!.threads.map((t) => t.id)).toEqual(["T1"]);
    expect(payload(result).threadReplies.map((r) => r.threadId)).toEqual(["T1"]);
  });

  it("asks thread_settle with the thread as data, the code at the original line, the code now and the delta for that path", async () => {
    const asked: Array<{ pack: string; check: Record<string, unknown> }> = [];
    const { run } = setup({ threads: [thread("T1")], decide: (async (pack, check) => (asked.push({ pack, check: check as never }), { addressed: no, reply_holds: no })) as Decide });
    await run(context);
    asked.splice(0, asked.length, ...asked.filter((a) => a.pack === "thread_settle"));
    expect(asked).toHaveLength(1);
    expect(asked[0]!.pack).toBe("thread_settle");
    const t = (asked[0]!.check as { kind: string; thread: { comments: Array<{ ours: boolean; body: string }>; original: string; current: string; delta: string; path: string } }).thread;
    expect((asked[0]!.check as { kind: string }).kind).toBe("thread");
    expect(t.comments[0]).toMatchObject({ ours: true, body: "problem T1" });
    expect(t.comments[1]!.ours).toBe(false);
    expect(t.comments[1]!.body).not.toMatch(/^\[untrusted/);
    expect(t.comments[1]!.body).toContain("reply T1");
    expect(t.original).toContain("l3 at old1234:a.ts");
    expect(t.current).toBe("now a.ts:3");
    expect(t.delta).toContain("+only the delta");
  });
});

describe("a re-review when the PR has no new commits since our latest review", () => {
  // Our latest review read HEAD itself: the delta is empty, so only our threads can have moved.
  const atHead = { ...mine, commitId: HEAD, at: "2026-11-24T10:00:00Z" };
  const ourReply = { author: "luna", body: "Still open because it still loops.", at: "2026-11-24T10:00:05Z" };
  const theirAgain = { author: "them", body: "Confirmed unchanged.", at: "2026-11-24T10:01:00Z", association: "NONE" };
  const finding = { id: "f1", path: "b.ts", line: 9, severity: "bug", title: "new thing", body: "b", confidence: 0.9 };

  it("runs no review pass and posts no new finding: there is no new code to read", async () => {
    const { run, seen } = setup({ reviews: [atHead], delta: "", threads: [thread("T1")], mainAnswer: { ...clean, findings: [finding], comments: [{ path: "b.ts", line: 9, side: "RIGHT", body: "new" }], threads: [{ threadId: "T1", decision: "open", severity: "question", body: "Still open because the reply does not change it." }] } });
    const result = await run(context);
    expect(seen.helpers).toBe(0);
    expect(seen.packs).toBe(1);
    expect(payload(result).comments).toEqual([]);
    expect(result.findings ?? []).toEqual([]);
    expect(payload(result).threadReplies).toEqual([expect.objectContaining({ threadId: "T1", resolve: false })]);
  });

  it("never answers a thread twice at the same head: one we already replied to since our review is left quiet, so the review and the author's agent cannot ping-pong", async () => {
    const { run, seen } = setup({ reviews: [atHead], delta: "", threads: [thread("T1", { comments: [{ author: "luna", body: "problem", at: "2026-11-24T10:00:00Z" }, { author: "them", body: "reply", at: "2026-11-24T09:59:00Z" }, ourReply, theirAgain] })] });
    const result = await run(context);
    expect(seen.packs).toBe(0);
    expect(seen.helpers).toBe(0);
    expect(result.outcome).toBe("pass");
    expect(result.requested ?? []).toEqual([]);
    expect(result.detail).toMatchObject({ reason: "watching", rereview: { settled: 0, threads: 1 } });
  });

  it("still resolves such a thread when the author's latest reply holds, without asking the reviewer", async () => {
    const { run, seen } = setup({ reviews: [atHead], delta: "", decide: async () => ({ addressed: no, reply_holds: yes }), threads: [thread("T1", { comments: [{ author: "luna", body: "problem", at: "2026-11-24T10:00:00Z" }, ourReply, theirAgain] })] });
    const result = await run(context);
    expect(seen.packs).toBe(0);
    expect(payload(result).threadReplies).toEqual([expect.objectContaining({ threadId: "T1", body: "Fair point, resolving.", resolve: true, by: "decision" })]);
  });

  it("answers a thread again once new commits came in, even if we replied before them", async () => {
    const { run, seen } = setup({ reviews: [atHead], delta: DELTA, threads: [thread("T1", { comments: [{ author: "luna", body: "problem", at: "2026-11-24T09:00:00Z" }, { ...ourReply, at: "2026-11-24T09:30:00Z" }, theirAgain] })] });
    await run(context);
    expect(seen.packs).toBe(1);
    expect(seen.review!.rereview!.threads[0]).toMatchObject({ id: "T1", settle: "unsettled" });
  });
});

describe("a re-review routes an author's reply by its intent", () => {
  const intent = (choice: string, p = 0.95): ShipDecide => async () => ({ intent: { choice, confidence: p } });
  const settleOf = (seen: { review?: ReviewContext }) => seen.review!.rereview!.threads.map((t) => t.settle);

  it("asks comment_intent with the thread (the state carries the data note), only for a thread the settle decision left open", async () => {
    const intentSeen: unknown[] = [];
    const { run } = setup({ threads: [thread("T1"), thread("T2")], intent: intent("change_request"), intentSeen, decide: async (_p, check) => (check.thread?.comments[0]?.body.endsWith("T2") ? { addressed: yes, reply_holds: no } : { addressed: no, reply_holds: no }) });
    await run(context);
    expect(intentSeen).toHaveLength(1);
    const asked = intentSeen[0] as { pack: string; ship: { kind: string; comment: { thread: { id: string; comments: Array<{ author: string; body: string }> } } } };
    expect(asked.pack).toBe("comment_intent");
    expect(asked.ship.kind).toBe("comment");
    expect(asked.ship.comment.thread.id).toBe("T1");
    expect(asked.ship.comment.thread.comments[1]!.body).not.toMatch(/^\[untrusted/);
    expect(asked.ship.comment.thread.comments[0]!.body).toBe("problem T1");
  });

  it("a question is answered by the reviewer directly: the thread stays open at question level, never resolved", async () => {
    const { run, seen } = setup({ threads: [thread("T1")], intent: intent("question"), mainAnswer: { ...clean, threads: [{ threadId: "T1", decision: "resolve", severity: "nit", body: "The export flushes per row, so the last row is written." }] } });
    const result = await run(context);
    expect(settleOf(seen)).toEqual(["question"]);
    expect(payload(result).threadReplies).toEqual([expect.objectContaining({ threadId: "T1", body: "The export flushes per row, so the last row is written.", resolve: false, severity: "question", by: "reviewer" })]);
    expect(payload(result).event).toBe("COMMENT");
  });

  it("a question with no new commit still reaches the reviewer", async () => {
    const atHead = { ...mine, commitId: HEAD };
    const { run, seen } = setup({ reviews: [atHead], delta: "", threads: [thread("T1")], intent: intent("question"), mainAnswer: { ...clean, threads: [{ threadId: "T1", decision: "open", severity: "question", body: "It does." }] } });
    await run(context);
    expect(seen.packs).toBe(1);
  });

  it("an acknowledgement gets no reply and no reviewer run; it keeps the review from approving, and a fix in a later commit resolves it", async () => {
    const atHead = { ...mine, commitId: HEAD };
    const quiet = setup({ reviews: [atHead], delta: "", threads: [thread("T1")], intent: intent("acknowledgement") });
    const a = await quiet.run(context);
    expect(a.detail).toMatchObject({ rereview: { threads: 1, open: 1 } });
    expect(quiet.seen.packs).toBe(0);
    expect(a.detail).toMatchObject({ reason: "watching" });
    const later = setup({ threads: [thread("T1")], intent: intent("acknowledgement"), mainAnswer: clean });
    const b = await later.run(context);
    expect(settleOf(later.seen)).toEqual(["acknowledged"]);
    expect(payload(b).threadReplies).toEqual([]);
    expect(payload(b).event).toBe("COMMENT");
    const fixed = setup({ threads: [thread("T1")], intent: intent("acknowledgement"), decide: async () => ({ addressed: yes, reply_holds: no }) });
    const c = await fixed.run(context);
    expect(payload(c).threadReplies).toEqual([expect.objectContaining({ threadId: "T1", resolve: true, by: "decision", body: expect.stringContaining("Fixed in") })]);
  });

  it("a change request, a disagreement, a nit, an unsure or failed intent all take the old path: unsettled, the reviewer argues", async () => {
    for (const i of [intent("change_request"), intent("disagreement"), intent("nit"), intent("question", 0.55), async () => { throw new Error("no key"); }, null]) {
      const probe = setup({ threads: [thread("T1")], intent: i as ShipDecide | null });
      await probe.run(context);
      expect(settleOf(probe.seen), String(i)).toEqual(["unsettled"]);
    }
  });
});

describe("a re-review asks whether the activity since our review is worth it", () => {
  const noise = { activity: { choice: "noise", confidence: 0.95 } };
  const byPack = (worth: Record<string, unknown>, settle: Record<string, unknown> = { addressed: no, reply_holds: no }, asked: Array<{ pack: string; check: Record<string, unknown> }> = []): Decide =>
    (async (pack, check) => (asked.push({ pack, check: check as never }), pack === "rereview_worth" ? worth : settle)) as Decide;
  const thanks = thread("T1", { comments: [{ author: "luna", body: "problem T1", at: "2026-11-24T10:00:00Z" }, { author: "them", body: "Thanks!", at: "2026-11-24T11:00:00Z", association: "NONE" }] });

  it("runs only thread_settle on noise: no reviewer, no pass, and a thread the code fixed is still resolved at the gate", async () => {
    const { run, seen } = setup({ threads: [thread("T1")], decide: byPack(noise, { addressed: yes, reply_holds: no }) });
    const result = await run(context);
    expect(seen.packs).toBe(0);
    expect(seen.helpers).toBe(0);
    expect(payload(result).threadReplies).toEqual([expect.objectContaining({ threadId: "T1", body: "Fixed in `9f8e7d6`.", resolve: true, by: "decision" })]);
    expect(result.detail).toMatchObject({ rereview: { worth: { by: "jev", activity: "noise" } } });
  });

  it("opens no gate when noise leaves nothing to post: the card keeps watching", async () => {
    const { run, seen } = setup({ threads: [thanks], decide: byPack(noise) });
    const result = await run(context);
    expect(seen.packs).toBe(0);
    expect(result.requested ?? []).toEqual([]);
    expect(result.detail).toMatchObject({ reason: "watching", rereview: { worth: { by: "jev", activity: "noise" } } });
  });

  it("reviews on code, on a discussion, on a noise answer short of the bar, and when no decision can be made", async () => {
    const cases: Array<Decide | null> = [byPack({ activity: { choice: "code", confidence: 0.95 } }), byPack({ activity: { choice: "discussion", confidence: 0.9 } }), byPack({ activity: { choice: "noise", confidence: 0.55 } }), null, async () => { throw new Error("jev down"); }];
    for (const decide of cases) {
      const { run, seen } = setup({ threads: [thanks], decide });
      await run(context);
      expect(seen.packs).toBe(1);
      expect(seen.helpers).toBeGreaterThan(0);
    }
  });

  it("hands the decision the new comments as data, the delta's files and the commits of its own", async () => {
    const asked: Array<{ pack: string; check: Record<string, unknown> }> = [];
    const { run } = setup({ threads: [thanks], ownCommits: 3, decide: byPack(noise, undefined, asked) });
    await run(context);
    const worth = asked.find((a) => a.pack === "rereview_worth")!;
    expect(worth.check.kind).toBe("rereview");
    const activity = worth.check.activity as { comments: Array<{ author: string; path: string; body: string }>; commits: number; files: Array<{ path: string; additions: number }>; delta: string };
    expect(activity.comments).toHaveLength(1);
    expect(activity.comments[0]).toMatchObject({ author: "them", path: "a.ts" });
    expect(activity.comments[0]!.body).toMatch(/^Thanks!/);
    expect(activity.commits).toBe(3);
    expect(activity.files).toEqual([{ path: "a.ts", additions: 1, deletions: 0 }]);
    expect(activity.delta).toContain("+only the delta");
  });

  it("does not ask when nothing happened since our review: no new comment, no new code", async () => {
    const asked: Array<{ pack: string; check: Record<string, unknown> }> = [];
    const atHead = { ...mine, commitId: HEAD };
    const { run } = setup({ reviews: [atHead], delta: "", threads: [thread("T1", { comments: [{ author: "luna", body: "problem", at: "2026-11-24T10:00:00Z" }] })], decide: byPack(noise, undefined, asked) });
    await run(context);
    expect(asked.map((a) => a.pack)).toEqual(["thread_settle"]);
  });

  it("treats a delta of only merges of the base branch as no new code, by git, without asking", async () => {
    const asked: Array<{ pack: string; check: Record<string, unknown> }> = [];
    const { run, seen } = setup({ ownCommits: 0, threads: [{ ...thread("T1"), comments: [{ author: "luna", body: "problem", at: "2026-11-24T10:00:00Z" }] }], decide: byPack(noise, undefined, asked) });
    const result = await run(context);
    expect(asked.map((a) => a.pack)).toEqual(["thread_settle"]);
    expect(seen.packs).toBe(0);
    expect(seen.helpers).toBe(0);
    expect(result.detail).toMatchObject({ reason: "watching", rereview: { worth: { by: "git", activity: "base_merge" } } });
  });

  it("still asks about a comment after a merge of the base, with the base's changes out of the delta", async () => {
    const asked: Array<{ pack: string; check: Record<string, unknown> }> = [];
    const { run } = setup({ ownCommits: 0, threads: [thanks], decide: byPack(noise, undefined, asked) });
    await run(context);
    const worth = asked.find((a) => a.pack === "rereview_worth")!;
    expect((worth.check.activity as { delta: string; files: unknown[] }).delta).toBe("");
    expect((worth.check.activity as { files: unknown[] }).files).toEqual([]);
  });

  it("reviews as before when git cannot count the commits", async () => {
    const { run, seen } = setup({ ownCommits: null, threads: [thread("T1")] });
    await run(context);
    expect(seen.packs).toBe(1);
  });
});

describe("a re-review after the draft was sent back with a note", () => {
  const sentBack = { ...context, approvals: [{ kind: "awaiting_ship", decision: "sent_back", reason: "you missed the off-by-one", requested: {} }] } as unknown as StageContext;
  const atHead = { ...mine, commitId: HEAD, at: "2026-11-24T10:00:00Z" };

  it("runs the reviewer over the whole diff, even with nothing new and every thread settled, and keeps what it finds", async () => {
    const finding = { id: "f1", path: "a.ts", line: 1, severity: "bug", title: "off by one", body: "b", confidence: 0.9 };
    const { run, seen } = setup({ reviews: [atHead], delta: "", threads: [thread("T1")], decide: async () => ({ addressed: yes, reply_holds: no }), mainAnswer: { verdict: "request_changes", summary: "One.", findings: [finding], comments: [{ path: "a.ts", line: 1, side: "RIGHT", body: "Off by one" }], threads: [{ threadId: "T1", decision: "open", severity: "bug", body: "Still open because it is." }] } });
    const result = await run(sentBack);
    expect(seen.packs).toBe(1);
    expect(seen.review!.diff).toContain("whole pr");
    expect(seen.review!.rereview!.threads.map((t) => t.settle)).toEqual(["unsettled"]);
    expect(payload(result).comments).toHaveLength(1);
    expect(payload(result).threadReplies).toEqual([expect.objectContaining({ threadId: "T1", resolve: false, by: "reviewer" })]);
  });

  it("leaves a later round alone once another verdict was answered", async () => {
    const later = { ...context, approvals: [...sentBack.approvals, { kind: "awaiting_ship", decision: "approved", reason: null, requested: {} }] } as unknown as StageContext;
    const { run, seen } = setup({ reviews: [atHead], delta: "", threads: [thread("T1")], decide: async () => ({ addressed: yes, reply_holds: no }) });
    await run(later);
    expect(seen.packs).toBe(0);
  });
});

describe("a draft sent back after the author pushed", () => {
  const sentBack = { ...context, approvals: [{ kind: "awaiting_ship", decision: "sent_back", reason: "say more", requested: {} }] } as unknown as StageContext;
  /** A card whose folder is at `head` until it is moved to the PR's, which the author pushed to since the draft. */
  function card(fails?: string) {
    let head = "old";
    const synced: string[][] = [];
    const seen: string[] = [];
    const run = prReviewRunner({
      github: fakeGitHub({ viewer: async () => ({ login: "Luna", teams: [] }), prFacts: async () => node as never, prComments: async () => [], prReviews: async () => [], prThreads: async () => [] }),
      localDiff: async () => `diff --git a/a.ts b/a.ts\n+read at ${head}\n`,
      syncHead: async (repoPath, headRef, path) => {
        synced.push([repoPath, headRef, path]);
        if (fails) throw new Error(fails);
        head = "new";
      },
      runPack: async (_c, review) => (seen.push(review.diff), { outcome: "pass", detail: { answer: clean } }),
    });
    return { run, synced, seen };
  }

  it("moves the card to the PR's head before the draft is written again", async () => {
    const { run, synced, seen } = card();
    await run(context);
    // The first draft reads the folder as the task or the watch left it.
    expect(synced).toEqual([]);
    await run(sentBack);
    expect(synced).toEqual([["/r/a", "feat/export", "/wt"]]);
    expect(seen.map((d) => d.includes("read at new"))).toEqual([false, true]);
  });

  it("escalates with the reason when the card cannot be moved, and reviews nothing", async () => {
    const { run, seen } = card("the workspace has 1 commit(s) not pushed");
    const result = await run(sentBack);
    expect(result).toMatchObject({ outcome: "escalated", detail: { reason: expect.stringContaining("not pushed") } });
    expect(result.requested).toBeUndefined();
    expect(seen).toEqual([]);
  });
});

describe("what a re-review keeps for the truth of its thread decisions", () => {
  const dir = () => mkdtemp(join(tmpdir(), "rereview-truth-"));
  const settling = (recordId: string): Decide => async () => tagged({ answer: { addressed: yes, reply_holds: no }, recordId });

  it("names the thread_settle record on a thread the decision resolved", async () => {
    const { run } = setup({ threads: [thread("T1")], decide: settling("rec-settle") });
    const result = await run(context);
    expect(payload(result).threadReplies).toEqual([expect.objectContaining({ threadId: "T1", resolve: true, settled: "fixed", settleRecord: "rec-settle" })]);
  });

  it("names the comment_intent record on a thread left open as an acknowledgement", async () => {
    const intent: ShipDecide = async () => tagged({ answer: { intent: { choice: "acknowledgement", confidence: 0.97 } }, recordId: "rec-ack" });
    const { run } = setup({ threads: [thread("T1")], intent });
    const result = await run(context);
    expect((result.requested?.[0] as unknown as { payload: { acknowledged?: unknown } }).payload.acknowledged).toEqual([{ threadId: "T1", recordId: "rec-ack" }]);
  });

  it("labels a thread we resolved that is open again as settled wrongly", async () => {
    const stateDir = await dir();
    await keepThreadDecisions(stateDir, "t1", { resolved: [{ threadId: "T1", recordId: "rec-old", settle: "fixed" }] });
    const truth = { learned: vi.fn(async () => true) } satisfies TruthSink;
    const { run } = setup({ threads: [thread("T1")], truth, stateDir });
    await run(context);
    expect(truth.learned).toHaveBeenCalledWith(expect.objectContaining({ pack: "thread_settle", recordId: "rec-old", label: { addressed: { value: false } }, source: "thread_reopened", taskId: "t1" }));
  });

  it("labels an acknowledgement the later commit addressed as read rightly", async () => {
    const stateDir = await dir();
    await keepThreadDecisions(stateDir, "t1", { acknowledged: [{ threadId: "T1", recordId: "rec-ack" }] });
    const truth = { learned: vi.fn(async () => true) } satisfies TruthSink;
    const { run } = setup({ threads: [thread("T1")], truth, stateDir, decide: async () => ({ addressed: yes, reply_holds: no }) });
    await run(context);
    expect(truth.learned).toHaveBeenCalledWith(expect.objectContaining({ pack: "comment_intent", recordId: "rec-ack", label: { intent: { choice: "acknowledgement" } }, source: "thread_fixed_after_ack" }));
  });
});

describe("a draft written again because its approval was not posted", () => {
  const row = (kind: string, decision: string, reason: string | null = null) => ({ kind, decision, reason, requested: {} });
  const atHead = { ...mine, commitId: HEAD, at: "2026-11-24T10:00:00Z" };
  const approvals = [row("awaiting_ship", "approved"), row("escalated", "sent_back")];
  const synced: string[] = [];
  const run = (rows: unknown[], reviews: unknown[]) => {
    synced.length = 0;
    let packs = 0;
    const runner = prReviewRunner({
      github: fakeGitHub({ viewer: async () => ({ login: "Luna", teams: [] }), prFacts: async () => node as never, prDiff: async () => FULL, prComments: async () => [], prReviews: async () => reviews as never, prThreads: async () => [] }),
      syncHead: async (_r, headRef) => void synced.push(headRef),
      rereview: { git: { head: async () => HEAD, diffSince: async () => "", fileAt: async () => null }, decide: null, readNow: async () => "" },
      runPack: async () => (packs++, { outcome: "pass", detail: { answer: clean } }),
    });
    return runner({ ...context, approvals: rows } as unknown as StageContext).then((result) => ({ result, packs }));
  };

  it("moves the card to the PR's head and makes a new draft, with no comment and nothing new since our last review", async () => {
    const got = await run(approvals, [atHead]);
    expect(synced).toEqual(["feat/export"]);
    expect(got.packs).toBe(1);
    expect(got.result.requested).toHaveLength(1);
  });

  it("still moves it when a retry follows a move that failed", async () => {
    await run([...approvals, row("escalated", "approved")], []);
    expect(synced).toEqual(["feat/export"]);
  });

  it("leaves the folder alone for a plain retry of a post", async () => {
    await run([row("awaiting_ship", "approved"), row("escalated", "approved")], []);
    expect(synced).toEqual([]);
  });
});

describe("a re-review with several accounts", () => {
  it("finds our last review and our threads whichever account wrote them", async () => {
    const { run, seen, github } = setup({ reviews: [{ ...mine, author: "luna-home" }], threads: [thread("T1", { comments: [{ author: "luna-home", body: "problem", at: "2026-11-24T10:00:00Z" }] })] });
    github.selfLogins.mockImplementation(async () => ["Luna", "Luna-Home"]);
    await run(context);
    expect(seen.since).toEqual([SINCE]);
    expect(seen.review!.rereview!.threads).toMatchObject([{ id: "T1", comments: [{ author: "luna-home", ours: true }] }]);
  });
});

describe("a re-review: what comment_intent is told of the PR (RM-045)", () => {
  it("says the PR has no Evidence Pack, so 'pack' never means a Luna pack", async () => {
    const intentSeen: unknown[] = [];
    const { run } = setup({ threads: [thread("T1")], intent: async () => ({ intent: { choice: "change_request", confidence: 0.95 } }), intentSeen, decide: async () => ({ addressed: no, reply_holds: no }) });
    await run(context);
    const asked = intentSeen[0] as { ship: { comment: { pack: { summary: string } } } };
    expect(asked.ship.comment.pack.summary).toBe("This pull request has no Evidence Pack. Another person wrote it. Our review comment opened this thread.");
    expect(asked.ship.comment.pack.summary).not.toContain("Luna pack");
  });
});
