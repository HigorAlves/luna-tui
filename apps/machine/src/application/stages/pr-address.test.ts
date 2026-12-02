import { at } from "../../adapters/git/machine-repo.ts";
import { HOST_GIT } from "../../adapters/git/worktree.ts";
import { describe, expect, it } from "vitest";

import type { ExecResult } from "../../adapters/process/exec.ts";
import type { TaskRow } from "../../domain/task.ts";
import { fakeGitHub } from "../../test/github.ts";
import type { StageContext, StageResult } from "../ports.ts";
import { followUp, prAddressRunner, prFollowUpRunner } from "./pr-address.ts";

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

describe("addressing", () => {
  it("hands the pack the PR and its unresolved threads and returns the pack's answer", async () => {
    const github = fakeGitHub({ prFacts: async () => node as never, prThreads: async () => threads });
    let seen: unknown;
    const runPack = async (_c: StageContext, ctx: unknown): Promise<StageResult> => {
      seen = ctx;
      return { outcome: "pass", detail: { answer: { kind: "done", summary: "done", replies: [] } } };
    };
    const result = await prAddressRunner({ github, runPack })(context());
    expect(result.outcome).toBe("pass");
    expect(seen).toMatchObject({
      pr: { repo: "o/a", number: 12, author: "me" },
      threads: [
        { id: "T1", path: "a.ts", line: 4, comments: [{ author: "them", body: "why?" }] },
        { id: "T2", path: "b.ts", line: 9 },
      ],
    });
  });

  it("fails when the PR has nothing left to address", async () => {
    const github = fakeGitHub({ prFacts: async () => node as never, prThreads: async () => [] });
    const result = await prAddressRunner({ github, runPack: async () => ({ outcome: "pass" }) })(context());
    expect(result.outcome).toBe("fail");
    expect(String(result.detail?.error)).toMatch(/no unresolved/);
  });
});

describe("the follow-up: push, reply, resolve", () => {
  function setup(opts: { resolvedAlready?: string[]; pushFails?: boolean; replyFails?: string[] } = {}) {
    const calls: string[][] = [];
    const exec = async (command: string, args: string[]) => {
      calls.push([command, ...args]);
      return opts.pushFails ? bad("rejected") : ok();
    };
    const github = fakeGitHub({
      threadResolved: async (_slug, threadId) => opts.resolvedAlready?.includes(threadId) ?? false,
      replyToThread: async (_slug, threadId) => {
        if (opts.replyFails?.includes(threadId)) throw new Error("thread locked");
      },
      resolveThread: async () => {},
    });
    const answer = { kind: "done", summary: "s", replies: [{ threadId: "T1", body: "Fixed in abc.", resolve: true }, { threadId: "T2", body: "Kept as is.", resolve: false }] };
    const run = prFollowUpRunner({ github, exec, latestAnswer: async () => answer });
    return { run, calls, github };
  }

  it("pushes the branch, replies to each thread and resolves the ones the agent marked", async () => {
    const { run, calls, github } = setup();
    const result = await run(context({ stage: "delivering" }));
    expect(result.outcome).toBe("pass");
    expect(calls[0]).toEqual(["git", ...HOST_GIT, ...at("/wt"), "push", "-u", "origin", "feat/export"]);
    expect(github.replyToThread.mock.calls).toEqual([["o/a", "T1", "Fixed in abc."], ["o/a", "T2", "Kept as is."]]);
    expect(github.resolveThread.mock.calls).toEqual([["o/a", "T1"]]);
    expect(result.detail).toMatchObject({ replied: 2, resolved: 1, skipped: [] });
  });

  it("skips a thread someone resolved meanwhile, and fails on a push or a refused reply", async () => {
    const skipped = setup({ resolvedAlready: ["T1"] });
    const result = await skipped.run(context({ stage: "delivering" }));
    expect(result.detail).toMatchObject({ replied: 1, resolved: 0, skipped: ["T1"] });

    const pushed = setup({ pushFails: true });
    expect((await pushed.run(context({ stage: "delivering" }))).outcome).toBe("fail");

    const refused = setup({ replyFails: ["T2"] });
    const failed = await refused.run(context({ stage: "delivering" }));
    expect(failed.outcome).toBe("fail");
    expect(String(failed.detail?.error)).toMatch(/T2/);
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

describe("a push that git was refused an account for", () => {
  it("stops as the environment's, with the reason, and posts nothing", async () => {
    const github = fakeGitHub({});
    const exec = async () => ({ code: 128, stdout: "", stderr: "luna: no GitHub account is chosen for o/a: choose one for it or for o\nfatal: credential helper '!node x' told us to quit" });
    const run = prFollowUpRunner({ github, exec, latestAnswer: async () => ({ kind: "done", summary: "s", replies: [] }) });
    expect(await run(context({ stage: "delivering" }))).toMatchObject({ outcome: "fail", detail: { escalation: "env_broken", envBroken: true, error: expect.stringContaining("no GitHub account is chosen") } });
    expect(github.calls).toEqual([]);
  });
});
