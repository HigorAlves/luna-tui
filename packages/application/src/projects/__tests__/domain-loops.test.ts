import { describe, expect, it } from "vitest";

import { DomainLoops, type DomainLoop } from "../domain-loops.ts";
import { Fence } from "@application/ops/fence.ts";

function setup(over: Partial<DomainLoop> = {}) {
  const log: string[] = [];
  const state = { enabled: false, ready: true };
  const loop = (name: string): DomainLoop => ({ name, ready: () => state.ready, start: () => void log.push(`start ${name}`), stop: () => void log.push(`stop ${name}`), ...over });
  const loops = new DomainLoops({ name: "github", enabled: () => state.enabled, loops: [loop("a"), loop("b")], settleMs: 20, warn: (line) => log.push(line) });
  return { log, state, loops };
}

describe("DomainLoops", () => {
  it("runs only while the area is on and the credential is there, each loop once", async () => {
    const { log, state, loops } = setup();
    await loops.reconcile();
    expect(log).toEqual([]);
    state.enabled = true;
    await loops.reconcile();
    await loops.reconcile();
    expect(log.splice(0)).toEqual(["start a", "start b"]);
    state.ready = false;
    await loops.reconcile();
    expect(log.splice(0)).toEqual(["stop a", "stop b"]);
    state.ready = true;
    await loops.reconcile();
    state.enabled = false;
    await loops.reconcile();
    expect(log).toEqual(["start a", "start b", "stop a", "stop b"]);
  });

  it("stops, waits for the pass under way, swaps and starts again", async () => {
    const log: string[] = [];
    let end!: () => void;
    const pass = new Promise<void>((resolve) => (end = resolve));
    const loops = new DomainLoops({ name: "jira", enabled: () => true, loops: [{ name: "poll", start: () => void log.push("start"), stop: () => void log.push("stop"), settled: () => pass.then(() => log.push("settled")) }], settleMs: 1000 });
    await loops.reconcile();
    const swapped = loops.swap(() => void log.push("swap"));
    await new Promise((resolve) => setTimeout(resolve, 5));
    expect(log).toEqual(["start", "stop"]);
    end();
    await swapped;
    expect(log).toEqual(["start", "stop", "settled", "swap", "start"]);
  });

  it("does not wait for ever for a fenced pass that hangs", async () => {
    const { log, state, loops } = setup({ settled: () => new Promise(() => {}), fence: new Fence() });
    state.enabled = true;
    await loops.reconcile();
    await loops.swap(() => void log.push("swap"));
    expect(log).toEqual(["start a", "start b", "stop a", "stop b", "swap", "start a", "start b"]);
  });

  it("swaps with nothing running, and leaves the loops off", async () => {
    const { log, loops } = setup();
    await loops.swap(() => void log.push("swap"));
    expect(log).toEqual(["swap"]);
  });

  it("starts the loops again when the swap itself failed, and goes on with the others when one does not start", async () => {
    const { log, state, loops } = setup();
    state.enabled = true;
    await loops.reconcile();
    log.length = 0;
    await expect(loops.swap(() => Promise.reject(new Error("no")))).rejects.toThrow("no");
    expect(log).toEqual(["stop a", "stop b", "start a", "start b"]);
    const broken = new DomainLoops({ name: "x", enabled: () => true, loops: [{ name: "bad", start: () => Promise.reject(new Error("no")), stop: () => {} }, { name: "good", start: () => {}, stop: () => {} }], warn: () => {} });
    await broken.reconcile();
    expect(broken.names).toEqual(["good"]);
  });

  it("takes one step at a time: two swaps at once never overlap, and nothing starts after close", async () => {
    const { log, state, loops } = setup();
    state.enabled = true;
    await loops.reconcile();
    log.length = 0;
    const slow = (name: string) => async () => {
      log.push(`in ${name}`);
      await new Promise((resolve) => setTimeout(resolve, 5));
      log.push(`out ${name}`);
    };
    await Promise.all([loops.swap(slow("1")), loops.swap(slow("2")), loops.close()]);
    expect(log.filter((line) => /^(in|out)/.test(line))).toEqual(["in 1", "out 1", "in 2", "out 2"]);
    await loops.reconcile();
    expect(loops.names).toEqual([]);
  });
});
