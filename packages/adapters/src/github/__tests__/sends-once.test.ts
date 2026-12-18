// The real client, on a wire of its own: a call goes out once, whatever GitHub answers, and not at all once its pass has ended.
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import { Fence, FencedError } from "@hardness/application/ops";
import { GitHubError } from "@hardness/application/shared";
import { refusedBeforeSending } from "@hardness/application/ops";
import { createGitHub } from "../octokit.ts";

beforeEach(() => void vi.stubGlobal("fetch", () => Promise.reject(new Error("the network was asked"))));
afterEach(() => void vi.unstubAllGlobals());

type Answer = { status: number; headers?: Record<string, string>; body?: unknown } | "never" | "reset";
let tokens = 0;
function wire(answer: (url: string, method: string) => Answer, options: Parameters<typeof createGitHub>[3] = {}, token = `token-${++tokens}`) {
  const calls: string[] = [];
  const doFetch = (async (input: unknown, init: RequestInit = {}) => {
    calls.push(`${init.method ?? "GET"} ${new URL(String(input)).pathname}`);
    const said = answer(String(input), init.method ?? "GET");
    if (said === "reset") throw Object.assign(new TypeError("fetch failed"), { cause: new Error("read ECONNRESET") });
    if (said === "never") return new Promise<Response>((_, reject) => init.signal?.addEventListener("abort", () => reject(init.signal!.reason as Error)));
    return new Response(JSON.stringify(said.body ?? {}), { status: said.status, headers: { "content-type": "application/json", ...said.headers } });
  }) as unknown as typeof fetch;
  return { github: createGitHub(token, doFetch, undefined, options), calls };
}
const soon = () => String(Math.floor(Date.now() / 1000) + 3600);
const TROUBLE: Array<[string, Answer]> = [
  ["a 500", { status: 500 }],
  ["a 502", { status: 502 }],
  ["a 503", { status: 503 }],
  ["a 409", { status: 409 }],
  ["a connection that breaks", "reset"],
  ["a spent rate limit that resets in an hour", { status: 403, headers: { "x-ratelimit-remaining": "0", "x-ratelimit-reset": soon() }, body: { message: "API rate limit exceeded" } }],
  ["a secondary rate limit", { status: 403, headers: { "retry-after": "60" }, body: { message: "You have exceeded a secondary rate limit" } }],
  ["a 429", { status: 429, headers: { "retry-after": "60", "x-ratelimit-remaining": "0", "x-ratelimit-reset": soon() }, body: { message: "slow down" } }],
];
const CALLS: Array<[string, (g: ReturnType<typeof createGitHub>) => Promise<unknown>]> = [
  ["a comment", (g) => g.commentOnIssue("o/a", 1, "hi")],
  ["a review", (g) => g.postReview("o/a", 1, { event: "COMMENT", body: "b", comments: [] })],
  ["a thread reply (a GraphQL mutation)", (g) => g.replyToThread("o/a", "T1", "hi")],
];
const READ = (g: ReturnType<typeof createGitHub>) => g.prMerged("o/a", 1);

describe.each(CALLS)("%s", (_name, run) => {
  it.each(TROUBLE)("goes out once when GitHub answers %s, and fails at once", { timeout: 4_000 }, async (_what, answer) => {
    const { github, calls } = wire(() => answer);
    const started = Date.now();
    await expect(run(github)).rejects.toBeInstanceOf(GitHubError);
    expect(calls).toHaveLength(1);
    expect(Date.now() - started).toBeLessThan(3_000);
  });
});

describe("a read (a GET)", () => {
  it.each([["a 500", { status: 500 }], ["a 502", { status: 502 }], ["a 503", { status: 503 }], ["a connection that breaks", "reset"]] as Array<[string, Answer]>)("is asked once more after %s, at once, and answers what the second says", { timeout: 4_000 }, async (_what, answer) => {
    let n = 0;
    const { github, calls } = wire(() => (++n === 1 ? answer : { status: 200, body: { merged: true, state: "closed" } }));
    expect(await READ(github)).toMatchObject({ merged: true });
    expect(calls).toEqual(["GET /repos/o/a/pulls/1", "GET /repos/o/a/pulls/1"]);
  });

  it("is asked twice at most", { timeout: 4_000 }, async () => {
    const { github, calls } = wire(() => ({ status: 502 }));
    await expect(READ(github)).rejects.toBeInstanceOf(GitHubError);
    expect(calls).toHaveLength(2);
  });

  it.each(TROUBLE.filter(([what]) => /rate|409|429/.test(what)))("is not asked again after %s", { timeout: 4_000 }, async (_what, answer) => {
    const { github, calls } = wire(() => answer);
    await expect(READ(github)).rejects.toBeInstanceOf(GitHubError);
    expect(calls).toHaveLength(1);
  });

  it("is not asked again once its pass has ended", { timeout: 4_000 }, async () => {
    let alive = true;
    const { github, calls } = wire(() => ((alive = false), { status: 502 }), { alive: () => alive });
    await expect(READ(github)).rejects.toBeDefined();
    expect(calls).toHaveLength(1);
  });

  it("that got no answer in time is not asked again", { timeout: 4_000 }, async () => {
    const { github, calls } = wire(() => "never", { timeoutMs: 50 });
    await expect(READ(github)).rejects.toThrow(/no answer/);
    expect(calls).toHaveLength(1);
  });
});

it("a GraphQL answer that says the budget is spent is not asked again", { timeout: 4_000 }, async () => {
  const { github, calls } = wire(() => ({ status: 200, headers: { "x-ratelimit-remaining": "0", "x-ratelimit-reset": soon() }, body: { data: null, errors: [{ type: "RATE_LIMITED", message: "API rate limit exceeded" }] } }));
  await expect(github.replyToThread("o/a", "T1", "hi")).rejects.toThrow(/rate limit/i);
  expect(calls).toHaveLength(1);
});

describe("a call GitHub does not answer", () => {
  it("ends after its time, as an outcome nobody knows: it may have been done", { timeout: 4_000 }, async () => {
    const { github, calls } = wire(() => "never", { timeoutMs: 50 });
    const error = await github.commentOnIssue("o/a", 1, "hi").catch((e: unknown) => e);
    expect(error).toBeInstanceOf(GitHubError);
    expect((error as Error).message).toMatch(/no answer/);
    expect(refusedBeforeSending(error)).toBe(false);
    expect(calls).toHaveLength(1);
  });
});

describe("a call whose pass ends while it waits its turn", () => {
  it("is not sent, and says the pass was stopped", { timeout: 8_000 }, async () => {
    const fence = new Fence();
    const pass = fence.pass();
    const { github, calls } = wire(() => ({ status: 201, body: { id: 1, html_url: "u" } }), { alive: () => !pass.ended });
    // GitHub wants a second between writes: the second one waits behind the first.
    const first = github.commentOnIssue("o/a", 1, "one");
    const second = github.commentOnIssue("o/a", 1, "two").catch((e: unknown) => e);
    await first;
    fence.renew();
    expect(await second).toBeInstanceOf(FencedError);
    expect(calls).toHaveLength(1);
  });
});

describe("two accounts", () => {
  it("wait each for its own turn: one that is busy holds no call of the other", { timeout: 4_000 }, async () => {
    const a = wire(() => ({ status: 201, body: { id: 1, html_url: "u" } }));
    const b = wire(() => ({ status: 201, body: { id: 1, html_url: "u" } }));
    void a.github.commentOnIssue("o/a", 1, "one");
    void a.github.commentOnIssue("o/a", 1, "two");
    await b.github.commentOnIssue("o/a", 1, "theirs");
    // a's second write still waits its second; with one queue for both, it would have gone before b's.
    expect(a.calls.length).toBeLessThan(2);
    expect(b.calls).toHaveLength(1);
  });

  it("two clients of one token share its turn", { timeout: 8_000 }, async () => {
    const answer = () => ({ status: 201, body: { id: 1, html_url: "u" } });
    const a = wire(answer, {}, "one-token");
    const b = wire(answer, {}, "one-token");
    const started = Date.now();
    await a.github.commentOnIssue("o/a", 1, "one");
    await b.github.commentOnIssue("o/a", 1, "two");
    expect(Date.now() - started).toBeGreaterThan(900);
  });
});
