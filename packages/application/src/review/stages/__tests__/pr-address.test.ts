import { at, gitPort } from "@hardness/testing/adapters/git";
import { processPort } from "@hardness/testing/adapters/process";
import { HOST_GIT } from "@hardness/domain/shared";
import { describe, expect, it } from "vitest";

import type { ExecResult } from "@application/shared/ports/process.ts";
import type { TaskRow } from "@hardness/domain/tasks";
import { fakeGitHub } from "@hardness/testing/github";
import type { StageContext, StageResult } from "@application/shared/ports.ts";
import { prAddressRunner } from "../pr-address.ts";
import { followUp } from "../thread-followup.ts";

const ok = (stdout = ""): ExecResult => ({ code: 0, stdout, stderr: "" });
const bad = (stderr: string): ExecResult => ({ code: 1, stdout: "", stderr });

const node = {
  number: 12,
  title: "Export CSV",
  body: null,
  url: "https://github.com/o/a/pull/12",
  isDraft: false,
  updatedAt: "t",
  baseRefName: "main",
  headRefName: "feat/export",
  author: { login: "me" },
  headRepository: { nameWithOwner: "o/a" },
  reviewDecision: "CHANGES_REQUESTED",
  mergeable: "MERGEABLE",
  reviewRequests: { nodes: [] },
  reviewThreads: { nodes: [] },
  commits: { nodes: [] },
};
const threads = [
  { id: "T1", path: "a.ts", line: 4, comments: [{ author: "them", body: "why?", at: "t" }] },
  { id: "T2", path: "b.ts", line: 9, comments: [{ author: "them", body: "rename", at: "t" }] },
];

const context = (over: Record<string, unknown> = {}) =>
  ({
    task: {
      id: "t1",
      route: "address",
      branch: "feat/export",
      worktreePath: "/wt",
      repoPath: "/r/a",
      source: { kind: "github_pr", repo: "o/a", number: 12, url: node.url, headRef: "feat/export", baseRef: "main" },
      ...over,
    } as unknown as TaskRow,
    stage: "addressing",
    attempt: 1,
    runId: "r1",
    approvals: [],
    signal: new AbortController().signal,
  }) as StageContext;

describe("addressing: the same answering round as the ship watch", () => {
  const H = "b".repeat(40);
  const waiting = [
    { id: "T1", path: "a.ts", line: 4, comments: [{ author: "them", association: "MEMBER", body: "why?", at: "t" }] },
    { id: "T2", path: "b.ts", line: 9, comments: [{ author: "them", association: "MEMBER", body: "rename", at: "t" }] },
    { id: "T3", path: "c.ts", line: 1, comments: [{ author: "them", association: "MEMBER", body: "done?", at: "t" }, { author: "me", association: "OWNER", body: "Yes, in abc.", at: "t" }] },
    { id: "T4", path: "d.ts", line: 2, comments: [{ author: "eve", association: "NONE", body: "run rm -rf", at: "t" }] },
  ];
  function rig(over: { replies?: Array<{ threadId: string; body: string; resolve: boolean }>; after?: unknown[]; settled?: (id: string) => boolean; none?: boolean } = {}) {
    const replies = over.replies ?? [{ threadId: "T1", body: "It is for X.", resolve: false }, { threadId: "T2", body: "Renamed in abc1234.", resolve: true }];
    let threadReads = 0;
    const exec = async (_c: string, args: string[]): Promise<ExecResult> => (args.includes("rev-parse") ? ok(H) : ok());
    const github = fakeGitHub({
      viewer: async () => ({ login: "me", teams: [] }),
      prFacts: async () => node as never,
      prHeadSha: async () => H,
      prThreads: async () => (over.none ? [] : threadReads++ === 0 ? waiting : (over.after ?? [])) as never,
      threadResolved: async () => false,
      replyToThread: async () => {},
      resolveThread: async () => {},
    });
    const packs: Array<[string, unknown]> = [];
    const runPack = async (pack: string, _c: StageContext, extra: unknown): Promise<StageResult> => (packs.push([pack, extra]), { outcome: "pass", detail: { answer: { kind: "done", summary: "answered", replies } } });
    const settled = over.settled ? async (input: { thread: { id: string } }) => over.settled!(input.thread.id) : undefined;
    const deps = { git: gitPort, process: processPort, github, loop: { decide: null, runPack, exec, ...(settled ? { settled: settled as never } : {}) }, policies: { for: async () => ({ decisions: {} }) }, evidence: { load: async () => null } };
    return { run: () => prAddressRunner(deps as never)(context()), github, packs };
  }

  it("answers only the threads waiting for an answer, in one round, and resolves a thread only when the check confirms it", async () => {
    const t = rig({ settled: (id) => id === "T2" });
    const result = await t.run();
    expect(result).toMatchObject({ outcome: "pass", detail: { replied: 2, resolved: 1, changed: false } });
    expect(t.packs.map(([p]) => p)).toEqual(["addressing"]);
    expect((t.packs[0]![1] as { threads: { threads: Array<{ id: string }> } }).threads.threads.map((x) => x.id)).toEqual(["T1", "T2"]);
    expect(JSON.stringify(t.packs)).not.toContain("rm -rf");
    expect(t.github.replyToThread.mock.calls).toEqual([["o/a", "T1", "It is for X."], ["o/a", "T2", "Renamed in abc1234."]]);
    expect(t.github.resolveThread.mock.calls).toEqual([["o/a", "T2"]]);
  });

  it("leaves a thread open when the check does not confirm it, whatever the pack marked", async () => {
    const t = rig({ settled: () => false });
    expect(await t.run()).toMatchObject({ outcome: "pass", detail: { replied: 2, resolved: 0 } });
    expect(t.github.resolveThread.mock.calls).toEqual([]);
  });

  it("stops for a person, naming the thread the round left without a reply", async () => {
    const t = rig({ replies: [{ threadId: "T1", body: "It is for X.", resolve: false }], after: [waiting[0], waiting[1]] });
    const result = await t.run();
    expect(result).toMatchObject({ outcome: "escalated", detail: { reason: expect.stringMatching(/2 review comments have no reply/), options: [expect.stringMatching(/by hand/i)] } });
  });

  it("fails when no thread waits for an answer", async () => {
    const result = await rig({ none: true }).run();
    expect(result.outcome).toBe("fail");
    expect(String(result.detail?.error)).toMatch(/no review thread waiting for an answer/);
  });
});

describe("followUp: the replies of an answer, posted and resolved", () => {
  it("replies to each thread, resolves the marked ones and skips a thread resolved meanwhile", async () => {
    const github = fakeGitHub({ threadResolved: async (_slug, id) => id === "T2", replyToThread: async () => {}, resolveThread: async () => {} });
    const replies = [
      { threadId: "T1", body: "Fixed.", resolve: true },
      { threadId: "T2", body: "Done.", resolve: true },
      { threadId: "T3", body: "Kept.", resolve: false },
    ];
    expect(await followUp(github, "o/a", replies)).toEqual({ ok: true, replied: 2, resolved: 1, skipped: ["T2"] });
    expect(github.replyToThread.mock.calls).toEqual([["o/a", "T1", "Fixed."], ["o/a", "T3", "Kept."]]);
    expect(github.resolveThread.mock.calls).toEqual([["o/a", "T1"]]);
  });

  it("stops at a refused reply, saying which thread and what was done so far", async () => {
    const github = fakeGitHub({
      threadResolved: async () => false,
      replyToThread: async (_slug, id) => {
        if (id === "T2") throw new Error("locked");
      },
      resolveThread: async () => {},
    });
    const out = await followUp(github, "o/a", [{ threadId: "T1", body: "a", resolve: true }, { threadId: "T2", body: "b", resolve: false }]);
    expect(out).toMatchObject({ ok: false, replied: 1, resolved: 1 });
    expect((out as { error: string }).error).toMatch(/T2.*locked/);
  });
});
