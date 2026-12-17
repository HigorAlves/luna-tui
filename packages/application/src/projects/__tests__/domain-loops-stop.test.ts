// A domain's loops that are swapped, closed or toggled while a pass hangs: one loop runs, and a pass that was fenced is not waited for.
import { describe, expect, it } from "vitest";

import { fakeGitHub } from "@hardness/testing/github";
import { Fence } from "@application/ops/fence.ts";
import { hotPort } from "@application/ops/hot-port.ts";
import { GitHubPulls } from "@application/github/pulls.ts";
import { DomainLoops } from "../domain-loops.ts";

const tick = (ms = 15) => new Promise((resolve) => setTimeout(resolve, ms));
/** A call that hangs while held, and can be let go. */
function gate() {
  let open!: () => void;
  let held = Promise.resolve();
  return { hold: () => void (held = new Promise((resolve) => (open = resolve))), release: () => open(), wait: () => held };
}

describe("a credential swapped while its loops are off", () => {
  it("is another account for what a person refreshes: nothing known of the old one is used, and a pass under way is fenced", async () => {
    const asked: string[] = [];
    const build = (login: string) => fakeGitHub({ viewer: async () => (asked.push(login), { login, teams: [] }), searchMyPrs: async () => [] });
    const hot = hotPort(build("old"));
    const pulls = new GitHubPulls({ process: { exec: async () => ({ code: 0, stdout: "", stderr: "" }) }, github: hot.port, intervalMs: 60_000, allIntervalMs: 60_000, resolveRepo: async () => null, rememberRepo: async () => {}, findTask: async () => null, publish: () => {}, publishAll: () => {} });
    const loops = new DomainLoops({ name: "github", enabled: () => false, loops: [{ name: "pulls", start: () => pulls.start(), stop: () => pulls.stop(), settled: () => pulls.settled(), fence: pulls.fence, forget: () => pulls.forget() }] });
    await pulls.pollOnce();
    const before = pulls.fence.pass();
    await loops.swap(() => hot.swap(build("new")));
    await pulls.pollOnce();
    expect(asked).toEqual(["old", "new"]);
    expect(before.ended).toBe(true);
  });
});

describe("DomainLoops", () => {
  it("does not start a loop whose last pass has not ended, unless it is fenced, and starts it once it has", async () => {
    const slow = gate();
    const log: string[] = [];
    const loops = new DomainLoops({ name: "x", enabled: () => true, settleMs: 10, loops: [{ name: "poll", start: () => void log.push("start"), stop: () => void log.push("stop"), settled: () => slow.wait() }] });
    await loops.reconcile();
    slow.hold();
    await loops.swap(() => void log.push("swap"));
    expect(log).toEqual(["start", "stop", "swap"]);
    slow.release();
    await tick();
    expect(log).toEqual(["start", "stop", "swap", "start"]);
    await loops.close();
  });

  it("turned off, answers only once the pass under way has ended or was fenced", async () => {
    const slow = gate();
    let enabled = true;
    let ended = false;
    const loops = new DomainLoops({ name: "x", enabled: () => enabled, settleMs: 5_000, loops: [{ name: "poll", start: () => {}, stop: () => {}, settled: () => slow.wait().then(() => void (ended = true)) }] });
    await loops.reconcile();
    slow.hold();
    enabled = false;
    let answered = false;
    const off = loops.reconcile().then(() => void (answered = true));
    await tick(30);
    expect(answered).toBe(false);
    slow.release();
    await off;
    expect(ended).toBe(true);
  });

  it("fences a loop at its stop, though the loop does not do so itself, and starts it again without waiting for ever", async () => {
    const fence = new Fence();
    const wrote: string[] = [];
    const loops = new DomainLoops({ name: "x", enabled: () => true, settleMs: 5, loops: [{ name: "poll", fence, start: () => {}, stop: () => {}, settled: () => new Promise(() => {}) }] });
    await loops.reconcile();
    const before = fence.pass().guard({ write: async () => void wrote.push("old") });
    await loops.swap(() => {});
    await before.write().catch(() => {});
    await fence.pass().guard({ write: async () => void wrote.push("new") }).write();
    expect([wrote, loops.names]).toEqual([["new"], ["poll"]]);
    await loops.close();
  });

  it("closing cuts the wait for a pass short", async () => {
    const slow = gate();
    const loops = new DomainLoops({ name: "x", enabled: () => true, settleMs: 60_000, closeMs: 20, loops: [{ name: "poll", start: () => {}, stop: () => {}, settled: () => slow.wait() }] });
    await loops.reconcile();
    slow.hold();
    const swap = loops.swap(() => {}).catch(() => {});
    await tick();
    const at = Date.now();
    await loops.close();
    await swap;
    expect(Date.now() - at).toBeLessThan(1_000);
    slow.release();
  });

  it("toggled off and on many times while a pass hangs, runs one loop", async () => {
    const slow = gate();
    let enabled = true;
    let running = 0;
    let most = 0;
    const loops = new DomainLoops({ name: "x", enabled: () => enabled, settleMs: 5, loops: [{ name: "poll", start: () => void (most = Math.max(most, ++running)), stop: () => {}, settled: () => slow.wait().then(() => void (running = 0)) }] });
    await loops.reconcile();
    slow.hold();
    for (let i = 0; i < 5; i++) {
      enabled = !enabled;
      await loops.reconcile();
    }
    enabled = true;
    slow.release();
    await tick();
    await loops.reconcile();
    expect(most).toBe(1);
    expect(loops.names).toEqual(["poll"]);
    await loops.close();
  });
});
