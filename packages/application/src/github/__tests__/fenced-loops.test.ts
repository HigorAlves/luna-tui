// A credential change, a disable or a restart during a pass of a GitHub loop: what the pass was about to write is not written, by the old account or the new one,
// and the loop that starts again does once what was left.
import { describe, expect, it, vi } from "vitest";

import { type FakeGitHub, fakeGitHub } from "@hardness/testing/github";
import type { EventRow } from "@hardness/domain/tasks";
import { FencedError } from "@application/ops/fence.ts";
import { type GitHubAccount, memoryPicks } from "../github-accounts.ts";
import { GitHubIntake, intakeMemory } from "../intake.ts";
import { PrWatch } from "../pr-watch.ts";
import { GitHubPulls } from "../pulls.ts";
import { RoutedGitHub, onePassOf } from "../routed-github.ts";
import { ThreadReplies } from "@application/slack/threads.ts";

const gate = () => {
  let open!: () => void;
  const wait = new Promise<void>((resolve) => (open = resolve));
  return { wait, open };
};
/** Lets everything that can run, run. */
const turn = () => new Promise<void>((resolve) => setImmediate(resolve));

const issue = (number: number) => ({ number, title: `Issue ${number}`, body: "b", url: `https://github.com/o/a/issues/${number}` });
const question = { kind: "question", area: "machine", ready: false, size: 1, confidence: 0.99, at: "2026-11-03T12:00:00.000Z", model: "jev" };

/** An intake over one repository; `classify` answers a sure question when `asks` says so. */
function intake(github: FakeGitHub | RoutedGitHub["github"], over: Partial<ConstructorParameters<typeof GitHubIntake>[0]> = {}) {
  const created: unknown[] = [];
  const pipeline = { findBySource: async () => null, createTask: async (input: unknown) => (created.push(input), { id: "t" }) };
  const loop = new GitHubIntake({ pipeline: pipeline as never, repos: ["o/a"], label: "ready", intervalMs: 60_000, github: github as never, ...over } as never);
  return { loop, created, pipeline };
}
const declining = (classify: () => Promise<unknown>) => ({ classifier: { classify } }) as never;

describe("GitHubIntake", () => {
  it("rotated during a pass: neither the old account nor the new one comments, and the next pass does it once", async () => {
    const slow = gate();
    const told = { old: [] as number[], fresh: [] as number[] };
    const client = (into: number[]) => fakeGitHub({ listReadyIssues: async () => [issue(1)], commentOnIssue: async (_s, n) => void into.push(n) });
    const accounts: GitHubAccount[] = [{ id: "a", host: "github.com", login: "a", token: () => token }];
    let token = "old";
    const routed = new RoutedGitHub({ store: { list: () => accounts }, picks: memoryPicks(), connect: (t) => (t === "old" ? client(told.old) : client(told.fresh)) });
    let first = true;
    const { loop } = intake(routed.github, declining(async () => (first ? ((first = false), await slow.wait, question) : question)));
    loop.start();
    await turn();
    token = "fresh";
    loop.stop();
    slow.open();
    await loop.settled();
    expect(told).toEqual({ old: [], fresh: [] });
    loop.start();
    await loop.settled();
    loop.stop();
    expect(told).toEqual({ old: [], fresh: [1] });
  });

  it("disabled during a pass: no card, no ticket, no comment", async () => {
    const slow = gate();
    const github = fakeGitHub({ listReadyIssues: async () => [issue(1), issue(2)], commentOnIssue: async () => {} });
    const ingest = vi.fn(async () => {});
    const { loop, created } = intake(github, { resolveRepo: async () => (await slow.wait, "/r"), tickets: { ingest } as never });
    const plain = intake(github, { resolveRepo: async () => (await slow.wait, "/r") });
    for (const l of [loop, plain.loop]) l.start();
    await turn();
    for (const l of [loop, plain.loop]) l.stop();
    slow.open();
    await Promise.all([loop.settled(), plain.loop.settled()]);
    expect([created, plain.created, ingest.mock.calls, github.commentOnIssue.mock.calls]).toEqual([[], [], [], []]);
  });

  it("three toggles give one comment, whether the loop is the same or built again over the same memory", async () => {
    for (const rebuilt of [false, true]) {
      const github = fakeGitHub({ listReadyIssues: async () => [issue(1)], commentOnIssue: async () => {} });
      const memory = intakeMemory();
      const build = () => intake(github, { memory, ...(declining(async () => question) as object) }).loop;
      let loop = build();
      for (let i = 0; i < 3; i++) {
        loop.start();
        await loop.settled();
        loop.stop();
        if (rebuilt) loop = build();
      }
      expect(github.commentOnIssue).toHaveBeenCalledTimes(1);
    }
  });

  it("toggled while a comment is on its way: the pass that follows does not send a second one", async () => {
    const slow = gate();
    const github = fakeGitHub({ listReadyIssues: async () => [issue(1)], commentOnIssue: async () => void (await slow.wait) });
    const { loop } = intake(github, declining(async () => question));
    for (let i = 0; i < 3; i++) {
      loop.start();
      await turn();
      loop.stop();
    }
    slow.open();
    await loop.settled();
    expect(github.commentOnIssue).toHaveBeenCalledTimes(1);
  });

  it("toggled while a card is being made: no second card of the issue", async () => {
    const slow = gate();
    const github = fakeGitHub({ listReadyIssues: async () => [issue(1)] });
    const createTask = vi.fn(async () => (await slow.wait, { id: "t" }));
    const { loop } = intake(github, { pipeline: { findBySource: async () => null, createTask } as never });
    for (let i = 0; i < 3; i++) {
      loop.start();
      await turn();
      loop.stop();
    }
    slow.open();
    await loop.settled();
    expect(createTask).toHaveBeenCalledTimes(1);
  });

  it("holds an issue as a ticket once over three toggles, and asks again for one whose assessment failed", async () => {
    const github = fakeGitHub({ listReadyIssues: async () => [issue(1)] });
    let fail = true;
    const ingest = vi.fn(async () => {
      if (fail) throw new Error("no model");
    });
    const { loop } = intake(github, { tickets: { ingest } as never });
    const toggle = async () => {
      loop.start();
      await loop.settled();
      loop.stop();
    };
    await toggle();
    fail = false;
    for (let i = 0; i < 3; i++) await toggle();
    expect(ingest).toHaveBeenCalledTimes(2);
  });
});

const prNode = (number: number) => ({ number, title: "t", url: "u", isDraft: false, updatedAt: "t", baseRefName: "main", headRefName: "h", author: { login: "me" }, headRepository: { nameWithOwner: "o/a" }, reviewDecision: "APPROVED", mergeable: "MERGEABLE", reviewRequests: { nodes: [] }, reviewThreads: { nodes: [] }, commits: { nodes: [{ commit: { statusCheckRollup: null } }] } });

describe("GitHubPulls", () => {
  const setup = () => {
    const slow = gate();
    let held = true;
    let number = 1;
    const github = fakeGitHub({
      viewer: async () => ({ login: "me", teams: [] }),
      searchMyPrs: async () => [{ repo: "o/a", number: number++, updatedAt: "t" }],
      listOpenPrs: async () => ({ prs: [{ repo: "o/a", node: prNode(number++) as never }], capped: [], calls: 1 }),
      prFacts: async (_r, n) => (held && (await slow.wait), prNode(n) as never),
    });
    const published: number[][] = [];
    const pulls = new GitHubPulls({ process: { exec: async () => ({ code: 0, stdout: "", stderr: "" }) }, github, intervalMs: 60_000, allIntervalMs: 60_000, resolveRepo: async () => null, findTask: async () => null, publish: (s) => void published.push(s.prs.map((p) => p.number)), publishAll: () => {} });
    return { slow, github, pulls, published, release: () => ((held = false), slow.open()) };
  };

  it("stores and publishes nothing a poll read once it was stopped, and the poll of the next start is another one", async () => {
    const { pulls, published, release, github } = setup();
    pulls.start();
    await turn();
    pulls.stop();
    pulls.start();
    release();
    await pulls.settled();
    pulls.stop();
    expect(published).toEqual([[2]].map(() => [expect.any(Number)]));
    expect(published).toHaveLength(1);
    expect(github.calls.filter((c) => c[0] === "searchMyPrs")).toHaveLength(2);
    expect(pulls.snapshot.prs).toHaveLength(1);
    expect(pulls.snapshot.error).toBeNull();
  });

  it("is told of a changed account: the poll under way keeps nothing, and another one reads as it is now", async () => {
    const { pulls, published, release, github } = setup();
    const poll = pulls.pollOnce();
    await turn();
    const changed = pulls.accountsChanged();
    release();
    await Promise.all([poll, changed]);
    expect(github.calls.filter((c) => c[0] === "searchMyPrs")).toHaveLength(2);
    expect(published).toHaveLength(1);
  });

  it("answers a poll that was stopped with the list as it stands, as no failure", async () => {
    const { pulls, release } = setup();
    const poll = pulls.pollOnce();
    await turn();
    pulls.stop();
    release();
    expect(await poll).toMatchObject({ prs: [], error: null, polledAt: null });
  });

  it("settled() waits for the polls under way", async () => {
    const { pulls, release } = setup();
    void pulls.pollOnce();
    await turn();
    let done = false;
    const settled = pulls.settled().then(() => (done = true));
    await turn();
    expect(done).toBe(false);
    release();
    await settled;
  });
});

describe("PrWatch", () => {
  const setup = (prMerged: () => Promise<unknown>) => {
    const sent: string[] = [];
    const warned: string[] = [];
    const github = fakeGitHub({ prMerged: prMerged as never });
    const watch = new PrWatch({
      github,
      watching: async () => [1, 2].map((n) => ({ id: `t${n}`, route: "review" as const, repoPath: null, source: { repo: "o/a", number: n }, since: new Date(0) })),
      send: async (id, what) => void sent.push(`${id} ${what}`),
      policy: async () => ({ auto_rereview: "on", quiet_minutes: 0 }),
      warn: (message) => void warned.push(message),
    });
    return { watch, sent, warned, github };
  };
  const merged = { merged: true, mergedSha: null, state: "closed", mergedAt: null };

  it("sends no card its event once it was stopped, reads no other, and reports no failure", async () => {
    const slow = gate();
    const { watch, sent, warned, github } = setup(async () => (await slow.wait, merged));
    watch.start();
    await turn();
    watch.stop();
    slow.open();
    await watch.settled();
    expect([sent, warned]).toEqual([[], []]);
    expect(github.prMerged).toHaveBeenCalledTimes(1);
  });

  it("a start while the stopped pass is still under way runs a pass of its own, and each card hears once", async () => {
    const slow = gate();
    let first = true;
    const { watch, sent } = setup(async () => (first ? ((first = false), await slow.wait, merged) : merged));
    watch.start();
    await turn();
    watch.stop();
    watch.start();
    slow.open();
    await watch.settled();
    watch.stop();
    expect(sent).toEqual(["t1 merged", "t2 merged"]);
  });
});

describe("ThreadReplies: a reaction to a card's event", () => {
  const event = (over: Partial<EventRow> = {}) => ({ taskId: "t", kind: "transition", payload: { from: "shipping", to: "closed" }, ...over }) as EventRow;
  const setup = () => {
    const slow = gate();
    const github = fakeGitHub({ commentOnIssue: async () => {} });
    const replies = new ThreadReplies({ pipeline: { get: async () => (await slow.wait, { id: "t", title: "T", repoPath: null, source: { kind: "github", repo: "o/a", number: 5, url: "u" } }), events: async () => [], record: async () => {} } as never, enabled: true, github });
    return { slow, github, replies };
  };

  it("posts nothing by itself once it was fenced", async () => {
    const { slow, github, replies } = setup();
    const run = replies.handle(event());
    replies.renew();
    slow.open();
    await run;
    expect(github.commentOnIssue).not.toHaveBeenCalled();
  });

  it("posts the next one, and settled() waits for what is under way", async () => {
    const { slow, github, replies } = setup();
    replies.renew();
    void replies.handle(event());
    slow.open();
    await replies.settled();
    expect(github.commentOnIssue).toHaveBeenCalledTimes(1);
  });

  it("does post what a person tapped: a tap is not a loop's write", async () => {
    const { slow, github, replies } = setup();
    const run = replies.handle(event({ kind: "task.reply", payload: { body: "Thanks", by: "person" } }));
    replies.renew();
    slow.open();
    await run;
    expect(github.commentOnIssue).toHaveBeenCalledTimes(1);
  });
});

describe("onePassOf: a port that does not change account half-way", () => {
  it("keeps the accounts, the picks and the tokens a pass began with; a port that is not routed is itself", async () => {
    let token = "old";
    let accounts: GitHubAccount[] = [{ id: "a", host: "github.com", login: "a", token: () => token }];
    const picks = memoryPicks();
    const asked: string[] = [];
    const routed = new RoutedGitHub({ store: { list: () => accounts }, picks, connect: (t) => fakeGitHub({ prDiff: async () => (asked.push(t), t) }) });
    const pass = onePassOf(routed.github, { ended: false });
    expect(await pass.prDiff("o/a", 1)).toBe("old");
    token = "fresh";
    accounts = [...accounts, { id: "b", host: "github.com", login: "b", token: () => "b" }];
    await picks.setRepo("github.com", "o", "a", "b");
    expect(await pass.prDiff("o/a", 1)).toBe("old");
    expect(await routed.github.prDiff("o/a", 1)).toBe("b");
    const bare = fakeGitHub();
    expect(onePassOf(bare, { ended: false })).toBe(bare);
  });
});

it("FencedError is what a stopped pass ends with", () => {
  expect(new FencedError().name).toBe("FencedError");
});
