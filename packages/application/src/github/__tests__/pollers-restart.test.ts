// The pollers are stopped and started again when a credential changes. A pass of the run before may still be under way then: it must not go on as a second poller.
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import { fakeGitHub } from "@hardness/testing/github";
import { PrWatch } from "../pr-watch.ts";
import { GitHubPulls } from "../pulls.ts";

beforeEach(() => {
  vi.useFakeTimers();
});
afterEach(() => {
  vi.useRealTimers();
});

interface Poller {
  start(): void;
  stop(): void;
}

/** Starts, restarts while the first pass hangs, and counts the passes of the ten intervals after it ends. */
async function restarted(poller: Poller, passes: () => number, release: () => void): Promise<number> {
  poller.start();
  poller.stop();
  poller.start();
  release();
  await vi.advanceTimersByTimeAsync(0);
  const at = passes();
  await vi.advanceTimersByTimeAsync(1_000);
  const during = passes() - at;
  poller.stop();
  const stopped = passes();
  await vi.advanceTimersByTimeAsync(1_000);
  expect(passes()).toBe(stopped);
  return during;
}

describe("a poller restarted while a pass is under way", () => {
  it("the PR inbox polls once an interval, as who it is now", async () => {
    let release!: () => void;
    const held = new Promise<void>((resolve) => (release = resolve));
    let asked = 0;
    const pulls = new GitHubPulls({ process: { exec: async () => ({ code: 0, stdout: "", stderr: "" }) },
      github: fakeGitHub({ viewer: async () => (asked++, await held, { login: "ada", teams: [] }) }),
      intervalMs: 100, allIntervalMs: 60_000_000, resolveRepo: async () => null, rememberRepo: async () => {}, findTask: async () => null, publish: () => {}, publishAll: () => {},
    });
    let passes = 0;
    const pollOnce = pulls.pollOnce.bind(pulls);
    pulls.pollOnce = () => (passes++, pollOnce());
    expect(await restarted(pulls, () => passes, release)).toBe(10);
    const before = asked;
    pulls.start();
    await vi.advanceTimersByTimeAsync(0);
    expect(asked).toBeGreaterThan(before);
    pulls.stop();
  });

  it("the PR watch ticks once an interval", async () => {
    let release!: () => void;
    const held = new Promise<void>((resolve) => (release = resolve));
    const watch = new PrWatch({ github: fakeGitHub({}), intervalMs: 100, watching: async () => (await held, []), sync: async () => {}, send: async () => {}, policy: async () => ({}) as never } as never);
    let passes = 0;
    const tick = watch.tick.bind(watch);
    watch.tick = () => (passes++, tick());
    expect(await restarted(watch, () => passes, release)).toBe(10);
  });
});
