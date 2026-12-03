import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import { type SlotAsk, runSlots } from "../run-slots.ts";

const ask = (holder: string, card: string, extra: Partial<SlotAsk> = {}): SlotAsk => ({ holder, card, limitMs: 60_000, ...extra });
const flush = () => Promise.resolve().then(() => Promise.resolve());

beforeEach(() => void vi.useFakeTimers());
afterEach(() => void vi.useRealTimers());

describe("the run slots' keeper", () => {
  it("answers a free slot at once, with no wait and no row", async () => {
    const rows: Array<[string, unknown]> = [];
    const slots = runSlots({ slots: 1 });
    await expect(slots.acquire(ask("a", "c1", { emit: (k, p) => rows.push([k, p]) }))).resolves.toEqual({ ok: true, waitedMs: 0 });
    expect(rows).toEqual([]);
  });

  it("holds a second asker until the first gives the slot back, and says so only past five seconds", async () => {
    const rows: Array<[string, Record<string, unknown>]> = [];
    const slots = runSlots({ slots: 1 });
    await slots.acquire(ask("a", "c1"));
    let answer: unknown = null;
    void slots.acquire(ask("b", "c2", { emit: (k, p) => rows.push([k, p]) })).then((g) => (answer = g));
    await vi.advanceTimersByTimeAsync(4_999);
    expect(rows).toEqual([]);
    await vi.advanceTimersByTimeAsync(2);
    expect(rows.map((r) => r[0])).toEqual(["build.run_slot_waiting"]);
    expect(answer).toBeNull();
    await vi.advanceTimersByTimeAsync(2_000);
    slots.release("a");
    await flush();
    expect(answer).toEqual({ ok: true, waitedMs: 7_001 });
    expect(rows.map((r) => r[0])).toEqual(["build.run_slot_waiting", "build.run_slot"]);
    expect(rows[1]![1]).toMatchObject({ holder: "b", waitedMs: 7_001 });
  });

  it("a short wait leaves no row at all", async () => {
    const rows: string[] = [];
    const slots = runSlots({ slots: 1 });
    await slots.acquire(ask("a", "c1"));
    const second = slots.acquire(ask("b", "c2", { emit: (k) => rows.push(k) }));
    await vi.advanceTimersByTimeAsync(1_000);
    slots.release("a");
    await expect(second).resolves.toMatchObject({ ok: true, waitedMs: 1_000 });
    expect(rows).toEqual([]);
  });

  it("ends a lease by itself after its limit, and tells its holder", async () => {
    const ended: string[] = [];
    const slots = runSlots({ slots: 1 });
    await slots.acquire(ask("a", "c1", { limitMs: 10_000, onEnd: (why) => ended.push(why) }));
    const second = slots.acquire(ask("b", "c2"));
    await vi.advanceTimersByTimeAsync(10_000);
    await expect(second).resolves.toMatchObject({ ok: true });
    expect(ended).toEqual(["expired"]);
  });

  it("a waiter whose run ends leaves the queue, and is answered as cancelled", async () => {
    const slots = runSlots({ slots: 1 });
    await slots.acquire(ask("a", "c1"));
    const controller = new AbortController();
    const second = slots.acquire(ask("b", "c2", { signal: controller.signal }));
    const third = slots.acquire(ask("c", "c3"));
    controller.abort();
    await expect(second).resolves.toEqual({ ok: false, reason: "cancelled" });
    slots.release("a");
    await expect(third).resolves.toMatchObject({ ok: true });
  });

  it("drop gives up a holder's lease and calls its end", async () => {
    const ended: string[] = [];
    const slots = runSlots({ slots: 1 });
    await slots.acquire(ask("a", "c1", { onEnd: (why) => ended.push(why) }));
    const second = slots.acquire(ask("b", "c2"));
    slots.drop("a");
    await expect(second).resolves.toMatchObject({ ok: true });
    expect(ended).toEqual(["dropped"]);
  });

  it("a holder that asks again already has it, and no one waits on itself", async () => {
    const slots = runSlots({ slots: 1 });
    await slots.acquire(ask("a", "c1"));
    await expect(slots.acquire(ask("a", "c1"))).resolves.toEqual({ ok: true, waitedMs: 0 });
    expect(slots.snapshot()).toMatchObject({ held: ["a"], waiting: [] });
  });

  it("a keeper starts empty", () => {
    expect(runSlots({ slots: 3 }).snapshot()).toEqual({ slots: 3, held: [], waiting: [] });
  });

  it("a release's end is told once, at the last use", async () => {
    const ended: string[] = [];
    const slots = runSlots({ slots: 1 });
    await slots.acquire(ask("a", "c1", { onEnd: (why) => ended.push(why) }));
    await slots.acquire(ask("a", "c1"));
    slots.release("a");
    expect(ended).toEqual([]);
    slots.release("a");
    expect(ended).toEqual(["released"]);
  });
});
