// A GitHub loop that is stopped, disabled or given another credential while a pass is under way: the pass writes nothing more, and the next run does its work once.
import { describe, expect, it } from "vitest";

import { fakeGitHub } from "@hardness/testing/github";
import { hotPort } from "@application/ops/hot-port.ts";
import { GitHubIntake } from "../intake.ts";
import { PrWatch } from "../pr-watch.ts";
import { GitHubPulls } from "../pulls.ts";

const tick = (ms = 15) => new Promise((resolve) => setTimeout(resolve, ms));
/** A call that hangs while held, and can be let go. */
function gate() {
  let open!: () => void;
  let held = Promise.resolve();
  return { hold: () => void (held = new Promise((resolve) => (open = resolve))), release: () => open(), wait: () => held };
}

describe("GitHubIntake", () => {
  function github(kind: "question" | "feature") {
    const slow = gate();
    const made: number[] = [];
    const comments: number[] = [];
    let read = 0;
    const intake = new GitHubIntake({
      pipeline: { findBySource: async (_: string, n: number) => (made.includes(n) ? { id: "t" } : null), createTask: async (input: { source: { number: number } }) => (made.push(input.source.number), { id: "t" }) },
      github: fakeGitHub({ listReadyIssues: async () => [{ number: 7, title: "q?", body: "", url: "u", labels: [] }] as never, commentOnIssue: async (_: string, n: number) => void comments.push(n) }),
      repos: ["o/a"], label: "l", intervalMs: 20,
      classifier: { classify: async () => (read++, await slow.wait(), { kind, area: "x", ready: false, size: 1, confidence: 0.99, at: "", model: "jev" }) },
    } as never);
    return { intake, slow, made, comments, read: () => read };
  }

  it("rotated while an issue is classified: one read, one card", async () => {
    const { intake, slow, made, read } = github("feature");
    slow.hold();
    intake.start();
    await tick();
    intake.stop();
    intake.start();
    await tick(60);
    expect(read()).toBe(1);
    slow.release();
    await tick(80);
    intake.stop();
    expect(made).toEqual([7]);
  });

  it("disabled while an issue is classified: no card and no comment", async () => {
    for (const kind of ["feature", "question"] as const) {
      const { intake, slow, made, comments } = github(kind);
      slow.hold();
      intake.start();
      await tick();
      intake.stop();
      slow.release();
      await intake.settled();
      expect([made, comments], kind).toEqual([[], []]);
    }
  });

  it("declines an issue once, however often it is turned off and on, and one poll is under way at a time", async () => {
    const { intake, comments, slow, read } = github("question");
    for (let i = 0; i < 4; i++) {
      intake.start();
      await tick(30);
      intake.stop();
      await intake.settled();
    }
    expect(comments).toEqual([7]);
    const fresh = github("feature");
    fresh.slow.hold();
    fresh.intake.start();
    await tick(90);
    expect(fresh.read()).toBe(1);
    fresh.slow.release();
    fresh.intake.stop();
    void slow;
    void read;
  });
});

describe("PrWatch", () => {
  it("stopped while a PR is read: no card is moved and no workspace is synced", async () => {
    const slow = gate();
    const sent: string[] = [];
    const watch = new PrWatch({
      github: fakeGitHub({ prMerged: async () => (await slow.wait(), { state: "closed", merged: true }) as never }), intervalMs: 20,
      watching: async () => [{ id: "c1", route: "review", repoPath: null, source: { repo: "o/a", number: 1 }, since: new Date(0) }], sync: async () => void sent.push("sync"), send: async () => void sent.push("send"), onMerged: async () => void sent.push("merged"), policy: async () => ({}), warn: (line: string) => void sent.push(line),
    } as never);
    slow.hold();
    watch.start();
    await tick();
    watch.stop();
    slow.release();
    await watch.settled();
    expect(sent).toEqual([]);
  });
});

describe("GitHubPulls", () => {
  it("stopped while the inbox is read: what it found is neither kept nor told, and the next run asks GitHub as who it is now", async () => {
    const slow = gate();
    const published: string[] = [];
    const build = (login: string) => fakeGitHub({ viewer: async () => ({ login, teams: [] }), searchMyPrs: async () => (login === "old" && (await slow.wait()), [{ repo: "o/a", number: 1, updatedAt: login }]) as never, prFacts: async () => Promise.reject(new Error(`facts of ${login}`)) });
    const hot = hotPort(build("old"));
    const pulls = new GitHubPulls({ process: { exec: async () => ({ code: 0, stdout: "", stderr: "" }) }, github: hot.port, intervalMs: 60_000, allIntervalMs: 60_000, resolveRepo: async () => null, rememberRepo: async () => {}, findTask: async () => null, publish: () => void published.push("inbox"), publishAll: () => {} });
    slow.hold();
    pulls.start();
    await tick();
    pulls.stop();
    // As `DomainLoops.swap` does it.
    pulls.forget();
    hot.swap(build("new"));
    slow.release();
    await pulls.settled();
    expect(published).toEqual([]);
    expect(pulls.snapshot.polledAt).toBeNull();
    pulls.start();
    await tick();
    pulls.stop();
    expect([...(pulls as unknown as { viewers: Map<string, { me: { login: string } }> }).viewers.values()].map(({ me }) => me.login)).toEqual(["new"]);
  });
});

describe("GitHubPulls, the list of all", () => {
  it("stopped while every PR is read: the list is neither kept nor told", async () => {
    const slow = gate();
    const published: string[] = [];
    const pulls = new GitHubPulls({ process: { exec: async () => ({ code: 0, stdout: "", stderr: "" }) }, github: fakeGitHub({ viewer: async () => ({ login: "ada", teams: [] }), searchMyPrs: async () => [], listOpenPrs: async () => (await slow.wait(), { prs: [], capped: [], calls: 1 }) }), intervalMs: 60_000, allIntervalMs: 60_000, resolveRepo: async () => null, rememberRepo: async () => {}, findTask: async () => null, publish: () => {}, publishAll: () => void published.push("all") });
    slow.hold();
    pulls.start();
    await tick();
    pulls.stop();
    slow.release();
    await pulls.settled();
    expect([pulls.all.polledAt, published]).toEqual([null, []]);
  });
});
