import { describe, expect, it, vi } from "vitest";

import { testSettings } from "@hardness/testing/settings";
import { startAreaLoops } from "../area-loops.ts";

describe("startAreaLoops", () => {
  const recorder = () => {
    const log: string[] = [];
    return { log, loop: (name: string) => ({ name, start: () => void log.push(`start ${name}`), stop: () => void log.push(`stop ${name}`) }) };
  };

  it("starts in the areas' order, stops in the reverse one, and one that fails does not stop the others", async () => {
    const { log, loop } = recorder();
    const broken = { name: "broken", start: () => Promise.reject(new Error("no")), stop: () => void log.push("stop broken") };
    const said: string[] = [];
    const running = await startAreaLoops([{ id: "a", loops: [loop("one"), broken, loop("two")] }, { id: "b" }, { id: "c", loops: [loop("three")] }], await testSettings(), (line) => said.push(line));
    await running.stop();
    expect(log).toEqual(["start one", "start two", "start three", "stop three", "stop two", "stop one"]);
    expect(said).toEqual(["a: broken did not start"]);
  });

  it("turns an area's loops off together: one that hangs does not make the others wait", async () => {
    const { log, loop } = recorder();
    const settings = await testSettings(["jira"]);
    const hangs = (name: string) => ({ ...loop(name), gate: "jira" as const, settled: () => new Promise(() => {}) });
    const running = await startAreaLoops([{ id: "x", loops: [hangs("a"), hangs("b"), { ...loop("c"), gate: "jira" as const }] }], settings, undefined, 200);
    log.length = 0;
    vi.useFakeTimers();
    try {
      let patched = false;
      const patch = settings.patch("jira", 1, { enabled: false }).then(() => (patched = true));
      // One 200 ms advance is enough only if the three hanging loops wait together: in series it would take 600 ms.
      await vi.advanceTimersByTimeAsync(200);
      expect(patched).toBe(true);
      await patch;
    } finally {
      vi.useRealTimers();
    }
    expect(log.sort()).toEqual(["stop a", "stop b", "stop c"]);
    await running.stop();
  });

  it("runs a gated loop only while its settings area is on, and none once stopped", async () => {
    const { log, loop } = recorder();
    const settings = await testSettings(["jira"]);
    const running = await startAreaLoops([{ id: "x", loops: [{ ...loop("jira"), gate: "jira" as const }, { ...loop("tickets"), gate: "tickets" as const }] }], settings);
    expect(log.splice(0)).toEqual(["start jira"]);
    await settings.patch("tickets", 1, { enabled: true });
    await settings.patch("jira", 1, { enabled: false });
    expect(log.splice(0)).toEqual(["start tickets", "stop jira"]);
    await running.stop();
    await settings.patch("jira", 2, { enabled: true });
    expect(log).toEqual(["stop tickets"]);
  });
});
