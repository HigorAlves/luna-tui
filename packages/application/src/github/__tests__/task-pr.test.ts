import type { PrFacts } from "@hardness/contracts";
import { describe, expect, it } from "vitest";

import { LivePr, type LiveReader, type TaskPrFacts, localPr } from "../task-pr.ts";

const facts = (over: Partial<PrFacts> = {}): PrFacts =>
  ({
    url: "https://github.com/acme/app/pull/7",
    isDraft: false,
    headRef: "luna/14",
    baseRef: "main",
    reviewDecision: "APPROVED",
    mergeable: "MERGEABLE",
    checks: { state: "failure", passed: 3, total: 5, failed: [{ name: "unit", state: "FAILURE", url: null }, { name: "lint", state: "FAILURE", url: null }], all: [] },
    unresolvedThreads: 2,
    ...over,
  }) as PrFacts;

interface Fake extends LiveReader {
  asked: string[];
  looked: string[];
  running: number;
  peak: number;
}
/** A reader that answers after `delay` ms (never, when `hang`), and counts what it was asked and how many reads ran at once. */
const reader = (over: { state?: "open" | "merged" | "closed"; delay?: number; hang?: boolean; fail?: Error; found?: number | null } = {}): Fake => {
  const fake: Fake = {
    asked: [],
    looked: [],
    running: 0,
    peak: 0,
    facts: async (repo, number) => {
      fake.asked.push(`${repo}#${number}`);
      fake.running += 1;
      fake.peak = Math.max(fake.peak, fake.running);
      try {
        if (over.hang) return await new Promise<never>(() => {});
        if (over.delay) await new Promise((resolve) => setTimeout(resolve, over.delay));
        if (over.fail) throw over.fail;
        return { state: over.state ?? "open", facts: facts() };
      } finally {
        fake.running -= 1;
      }
    },
    lookup: async (repo, branch) => {
      fake.looked.push(`${repo}#${branch}`);
      return over.found === null || over.found === undefined ? null : { url: "u", number: over.found, isDraft: false };
    },
  };
  return fake;
};

const base = (over: Partial<TaskPrFacts> = {}): TaskPrFacts => ({ task: { repo: "github.com/acme/app", branch: "luna/14", session: null, state: "awaiting_ship" }, events: [], ship: null, ...over });
const ship = { pr: { slug: "acme/app", number: 7, url: "https://github.com/acme/app/pull/7" }, autoMerge: { allowed: true, reason: "ok" }, fixRounds: 2 };
const opened = (number: number) => ({ kind: "stage.pr.opened", payload: { url: `https://github.com/acme/app/pull/${number}`, number } });

describe("the pull request a task holds locally", () => {
  it("is the ship watch's, else the session's, else the last one the machine opened, and is null with none", () => {
    expect(localPr(base({ ship }))).toEqual({ repo: "acme/app", number: 7, url: "https://github.com/acme/app/pull/7", state: "open", headRef: "luna/14", baseRef: null });
    const session = { pr: { repo: "github.com/acme/app", number: 9, state: "closed" } } as unknown as TaskPrFacts["task"]["session"];
    expect(localPr(base({ task: { ...base().task, session } }))).toMatchObject({ number: 9, state: "closed", url: "https://github.com/acme/app/pull/9" });
    expect(localPr(base({ events: [opened(4), opened(7)] }))).toMatchObject({ number: 7, state: "open", url: "https://github.com/acme/app/pull/7" });
    expect(localPr(base())).toBeNull();
  });

  it("is merged once the log says it merged, and never a pull request of a host other than github.com", () => {
    expect(localPr(base({ events: [opened(7), { kind: "ship.merged", payload: {} }] }))).toMatchObject({ number: 7, state: "merged" });
    expect(localPr(base({ task: { ...base().task, repo: "git.example.com/acme/app" }, events: [opened(7)] }))).toBeNull();
    const session = { pr: { repo: "git.example.com/acme/app", number: 9, state: "open" } } as unknown as TaskPrFacts["task"]["session"];
    expect(localPr(base({ task: { ...base().task, session } }))).toBeNull();
  });
});

describe("the live pull request of a task", () => {
  const live = (r: LiveReader | undefined, over: Partial<ConstructorParameters<typeof LivePr>[1]> = {}, clock = { at: 0 }) => new LivePr(r, { now: () => clock.at, ...over });

  it("has the contract's words for the light facts, and the ship watch's auto merge and fix rounds", async () => {
    const r = reader();
    expect(await live(r).read(base({ ship }))).toEqual({
      at: new Date(0).toISOString(),
      pr: {
        repo: "acme/app", number: 7, url: "https://github.com/acme/app/pull/7", state: "open", draft: false, headRef: "luna/14", baseRef: "main",
        checks: { state: "failing", passed: 3, total: 5, failed: ["unit", "lint"] },
        reviewDecision: "approved", mergeable: "mergeable", unresolvedThreads: 2, autoMerge: true, fixRounds: 2,
      },
      problems: [],
    });
  });

  it("still shows a merged PR, with no review decision and unknown mergeability", async () => {
    const r = reader({ state: "merged" });
    const answer = await live(r).read(base({ events: [opened(7)] }));
    expect(answer.pr).toMatchObject({ state: "merged", autoMerge: null, fixRounds: null });
  });

  it("says nothing of age for facts it has just read or still holds fresh, and when they are from", async () => {
    const clock = { at: 5000 };
    const l = live(reader(), {}, clock);
    expect(await l.read(base({ ship }))).toMatchObject({ at: new Date(5000).toISOString(), problems: [] });
    clock.at = 20_000;
    expect(await l.read(base({ ship }))).toMatchObject({ at: new Date(5000).toISOString(), problems: [] });
  });

  it("asks GitHub once for a pull request read again within the minute, and again after the open one's 45 s", async () => {
    const r = reader();
    const clock = { at: 0 };
    const l = live(r, {}, clock);
    await l.read(base({ ship }));
    clock.at = 44_000;
    await l.read(base({ ship }));
    expect(r.asked).toHaveLength(1);
    clock.at = 46_000;
    await l.read(base({ ship }));
    expect(r.asked).toHaveLength(2);
  });

  it("keeps a merged or closed pull request for minutes", async () => {
    const r = reader({ state: "merged" });
    const clock = { at: 0 };
    const l = live(r, {}, clock);
    await l.read(base({ ship }));
    clock.at = 4 * 60_000;
    await l.read(base({ ship }));
    expect(r.asked).toHaveLength(1);
    clock.at = 6 * 60_000;
    await l.read(base({ ship }));
    expect(r.asked).toHaveLength(2);
  });

  it("shares one read between callers that ask for the same pull request at once", async () => {
    const r = reader({ delay: 30 });
    const l = live(r);
    const answers = await Promise.all(Array.from({ length: 6 }, () => l.read(base({ ship }))));
    expect(r.asked).toHaveLength(1);
    expect(new Set(answers.map((a) => a.pr?.number))).toEqual(new Set([7]));
  });

  it("runs at most four reads at once, whatever is asked", async () => {
    const r = reader({ delay: 20 });
    const l = live(r, { timeoutMs: 5000 });
    await Promise.all(Array.from({ length: 12 }, (_, i) => l.read(base({ ship: { ...ship, pr: { ...ship.pr, number: 100 + i } } }))));
    expect(r.asked).toHaveLength(12);
    expect(r.peak).toBe(4);
  });

  it("answers null and a pr_unreadable problem when GitHub hangs, within the time it is given", async () => {
    const r = reader({ hang: true });
    const started = Date.now();
    const answer = await live(r, { timeoutMs: 60 }).read(base({ ship }));
    expect(Date.now() - started).toBeLessThan(1000);
    expect(answer.pr).toBeNull();
    expect(answer.problems).toEqual([{ code: "pr_unreadable", message: expect.stringContaining("did not answer") }]);
  });

  it("answers the last value it has when GitHub hangs or fails after it, and null with a problem when it never had one", async () => {
    const clock = { at: 0 };
    const good = reader();
    const hung = reader({ hang: true });
    const failing = reader({ fail: new Error("rate limited") });
    let current: LiveReader = good;
    const l = live({ facts: (a, b) => current.facts(a, b), lookup: (a, b) => current.lookup(a, b) }, { timeoutMs: 60 }, clock);
    expect((await l.read(base({ ship }))).pr?.number).toBe(7);
    clock.at = 100_000;
    current = hung;
    const stale = await l.read(base({ ship }));
    expect(stale.pr?.number).toBe(7);
    // It says it is the old one, and when its facts are from.
    expect(stale.at).toBe(new Date(0).toISOString());
    expect(stale.problems).toEqual([{ code: "pr_stale", message: expect.stringContaining("last read") }]);
    clock.at = 200_000;
    current = failing;
    expect((await l.read(base({ ship }))).problems).toMatchObject([{ code: "pr_stale" }]);
    const fresh = await live(failing).read(base({ ship }));
    expect(fresh).toEqual({ pr: null, at: null, problems: [{ code: "pr_unreadable", message: "the pull request could not be read: rate limited" }] });
  });

  it("frees its place after a read that never answers, so a hung GitHub does not stop the others", async () => {
    const hung = reader({ hang: true });
    const l = live(hung, { timeoutMs: 30, readMs: 40, concurrency: 1 });
    await l.read(base({ ship }));
    await l.read(base({ ship: { ...ship, pr: { ...ship.pr, number: 8 } } }));
    expect(hung.asked).toEqual(["acme/app#7", "acme/app#8"]);
  });

  it("is null, with no problem, for a task with none; and a problem on a machine with no GitHub connection that knows one", async () => {
    expect(await live(reader()).read(base())).toEqual({ pr: null, at: null, problems: [] });
    expect(await live(undefined).read(base({ ship }))).toMatchObject({ pr: null, problems: [{ code: "pr_unreadable" }] });
  });

  it("looks the branch up only for a task that is not over, has a branch and no pull request, and keeps the answer", async () => {
    const r = reader({ found: 7 });
    const clock = { at: 0 };
    const l = live(r, {}, clock);
    expect((await l.read(base())).pr?.number).toBe(7);
    await l.read(base());
    expect(r.looked).toEqual(["acme/app#luna/14"]);
    const none = reader({ found: null });
    const l2 = live(none, {}, clock);
    await l2.read(base());
    await l2.read(base());
    expect(none.looked).toHaveLength(1);

    const over = reader({ found: 7 });
    expect((await live(over).read(base({ task: { ...base().task, state: "closed" } }))).pr).toBeNull();
    expect((await live(over).read(base({ task: { ...base().task, branch: null } }))).pr).toBeNull();
    expect((await live(over).read(base({ task: { ...base().task, repo: "git.example.com/acme/app" } }))).pr).toBeNull();
    expect(over.looked).toEqual([]);
    expect(over.asked).toEqual([]);
  });
});
