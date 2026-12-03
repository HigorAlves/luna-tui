import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import { Poke } from "../poke.ts";

beforeEach(() => void vi.useFakeTimers());
afterEach(() => void vi.useRealTimers());

function poked() {
  const runs: string[] = [];
  const ends: Array<() => void> = [];
  const warned: unknown[] = [];
  const poke = new Poke<string>(
    (what) => {
      runs.push([...what].sort().join("+"));
      return new Promise<void>((resolve) => ends.push(resolve));
    },
    100,
    (error) => warned.push(error),
  );
  return { poke, runs, ends, warned };
}

describe("a poke", () => {
  it("makes one run of a burst, and the next takes what came while it ran, never over it", async () => {
    const { poke, runs, ends } = poked();
    poke.poke("a");
    poke.poke("b", "a");
    await vi.advanceTimersByTimeAsync(100);
    expect(runs).toEqual(["a+b"]);
    poke.poke("c");
    await vi.advanceTimersByTimeAsync(500);
    expect(runs, "the first has not ended").toEqual(["a+b"]);
    ends[0]!();
    await vi.advanceTimersByTimeAsync(100);
    expect(runs).toEqual(["a+b", "c"]);
  });

  it("a flush waits for the run under way, then runs what waits, once for two that ask together", async () => {
    const { poke, runs, ends } = poked();
    poke.poke("a");
    void poke.flush();
    poke.poke("b");
    let flushed = 0;
    for (let i = 0; i < 2; i++) void poke.flush().then(() => (flushed += 1));
    await vi.advanceTimersByTimeAsync(10);
    expect(runs, "not over the one that runs").toEqual(["a"]);
    ends[0]!();
    await vi.advanceTimersByTimeAsync(0);
    expect(runs).toEqual(["a", "b"]);
    expect(flushed).toBe(0);
    ends[1]!();
    await vi.advanceTimersByTimeAsync(0);
    expect(flushed).toBe(2);
    await poke.flush();
    expect(runs, "nothing waits").toHaveLength(2);
  });

  it("a run that fails is said, and the next runs", async () => {
    const warned: unknown[] = [];
    const run = vi.fn().mockRejectedValueOnce(new Error("boom")).mockResolvedValue(undefined);
    const poke = new Poke<string>(run, 100, (error) => warned.push(error));
    poke.poke("a");
    await poke.flush();
    poke.poke("b");
    await poke.flush();
    expect(warned).toEqual([new Error("boom")]);
    expect(run).toHaveBeenCalledTimes(2);
  });

  it("stopped, what waited is dropped and the one that runs is waited for", async () => {
    const { poke, runs, ends } = poked();
    poke.poke("a");
    void poke.flush();
    poke.poke("b");
    let stopped = false;
    void poke.stop().then(() => (stopped = true));
    await vi.advanceTimersByTimeAsync(500);
    expect(stopped).toBe(false);
    ends[0]!();
    await vi.advanceTimersByTimeAsync(500);
    expect([stopped, runs]).toEqual([true, ["a"]]);
  });
});
