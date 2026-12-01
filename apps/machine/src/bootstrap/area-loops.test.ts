import { describe, expect, it } from "vitest";

import { startAreaLoops } from "./area-loops.ts";

describe("startAreaLoops", () => {
  it("starts in the areas' order, stops in the reverse one, and one that fails does not stop the others", async () => {
    const log: string[] = [];
    const loop = (name: string) => ({ name, start: () => void log.push(`start ${name}`), stop: () => void log.push(`stop ${name}`) });
    const broken = { name: "broken", start: () => Promise.reject(new Error("no")), stop: () => void log.push("stop broken") };
    const said: string[] = [];
    const running = await startAreaLoops([{ id: "a", loops: [loop("one"), broken, loop("two")] }, { id: "b" }, { id: "c", loops: [loop("three")] }], (line) => said.push(line));
    await running.stop();
    expect(log).toEqual(["start one", "start two", "start three", "stop three", "stop two", "stop one"]);
    expect(said).toEqual(["a: broken did not start"]);
  });
});
