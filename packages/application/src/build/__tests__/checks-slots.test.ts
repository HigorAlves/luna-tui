import { mkdirSync, mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { describe, expect, it, vi } from "vitest";

import { CHECK_LEASE_MARGIN_MS, holdingSlot } from "../checks-slots.ts";
import { runSlots } from "../run-slots.ts";
import { buildWatch } from "../stages/build-watch.ts";
import { slotMailbox } from "../stages/run-slot-mailbox.ts";

const tick = (ms = 5) => new Promise((resolve) => setTimeout(resolve, ms));
const deferred = () => {
  let done: () => void = () => {};
  const promise = new Promise<void>((resolve) => (done = resolve));
  return { promise, done };
};

describe("the machine's own checks take a run slot", () => {
  it("runs without a keeper as it always did", async () => {
    await expect(holdingSlot(undefined, { card: "c" }, async () => 7)).resolves.toBe(7);
  });

  it("one slot: a second check waits for the first command, and runs after it", async () => {
    const keeper = runSlots({ slots: 1 });
    const gate = deferred();
    const order: string[] = [];
    const first = holdingSlot(keeper, { card: "c1" }, async () => (order.push("a start"), await gate.promise, order.push("a end")));
    await tick();
    const second = holdingSlot(keeper, { card: "c2" }, async () => void order.push("b"));
    await tick();
    expect(order).toEqual(["a start"]);
    gate.done();
    await Promise.all([first, second]);
    expect(order).toEqual(["a start", "a end", "b"]);
  });

  it("gives the slot back when the check throws", async () => {
    const keeper = runSlots({ slots: 1 });
    await expect(holdingSlot(keeper, { card: "c" }, async () => Promise.reject(new Error("boom")))).rejects.toThrow("boom");
    expect(keeper.snapshot().held).toEqual([]);
  });

  it("limits a lease to the check's own limit and a margin", async () => {
    vi.useFakeTimers();
    try {
      const keeper = runSlots({ slots: 1 });
      const gate = deferred();
      void holdingSlot(keeper, { card: "c", timeoutMs: 1_000 }, () => gate.promise);
      await vi.advanceTimersByTimeAsync(0);
      let ran = false;
      void holdingSlot(keeper, { card: "c2" }, async () => void (ran = true));
      await vi.advanceTimersByTimeAsync(1_000 + CHECK_LEASE_MARGIN_MS - 1);
      expect(ran).toBe(false);
      await vi.advanceTimersByTimeAsync(1);
      expect(ran).toBe(true);
      gate.done();
    } finally {
      vi.useRealTimers();
    }
  });

  it("Verify's steady checks beside the reviewer never wait for the review: the reviewer holds no lease, so each check waits for another command at most", async () => {
    const keeper = runSlots({ slots: 1 });
    const review = deferred(); // the review never ends in this test
    void review.promise;
    const ran: string[] = [];
    await Promise.all(["lint", "types"].map((name) => holdingSlot(keeper, { card: "card" }, async () => void ran.push(name))));
    expect(ran.sort()).toEqual(["lint", "types"]);
    expect(keeper.snapshot()).toMatchObject({ held: [], waiting: [] });
  });

  it("a command's own slot is not waited on twice: no check asks again while it runs", async () => {
    const keeper = runSlots({ slots: 1 });
    const seen: string[][] = [];
    await holdingSlot(keeper, { card: "c" }, async () => void seen.push(keeper.snapshot().held));
    expect(seen).toHaveLength(1);
    expect(seen[0]).toHaveLength(1);
    expect(seen[0]![0]).toMatch(/^check:/);
  });

  it("nothing waits on itself: a Build container holds the slot, the watch is busy with a hand-in that wants a check, and the container's release still gets through", async () => {
    const keeper = runSlots({ slots: 1 });
    const out = mkdtempSync(join(tmpdir(), "slots-deadlock-"));
    mkdirSync(join(out, "checks"), { recursive: true });
    const box = slotMailbox({ slots: keeper, container: "stage-1", card: "card", full: { cpu: 2, memoryGb: 4 }, writing: null, resize: async () => ({ ok: true }), limitMs: 60_000 });
    let handedIn = false;
    // The hand-in (a slice committed, a red check) is awaited by the watch's main tick and runs a check of the machine's: it needs the slot the container holds.
    const watch = buildWatch({
      outDir: out,
      every: 5,
      onCommitted: async () => {
        await holdingSlot(keeper, { card: "card" }, async () => void (handedIn = true));
      },
      onSlotRequest: box.onSlotRequest,
      onSlotRelease: box.onSlotRelease,
    });
    // The agent asks for a slot before its test command, and holds it.
    writeFileSync(join(out, "checks", "slot-request-aaaaaaaa-1.json"), JSON.stringify({ n: 1, intent: "test" }));
    for (let i = 0; i < 100 && keeper.snapshot().held.length === 0; i++) await tick(10);
    expect(keeper.snapshot().held).toEqual(["container:stage-1"]);
    // A slice commits: the hand-in now waits for the slot.
    writeFileSync(join(out, "ledger.json"), JSON.stringify({ schema: 1, slices: [{ id: 1, title: "s", status: "committed", commit: "abc" }] }));
    await tick(60);
    expect(handedIn).toBe(false);
    // The command ends and the agent gives the slot back: the release is read although the main tick is stuck in the hand-in.
    writeFileSync(join(out, "checks", "slot-release-aaaaaaaa-2.json"), JSON.stringify({ n: 2, request: 1 }));
    for (let i = 0; i < 100 && !handedIn; i++) await tick(10);
    expect(handedIn).toBe(true);
    box.end();
    await watch.stop();
    expect(keeper.snapshot()).toMatchObject({ held: [], waiting: [] });
  });

  it("a run that ends while a check waits behind its container leaves the queue, and the check runs", async () => {
    const keeper = runSlots({ slots: 1 });
    const box = slotMailbox({ slots: keeper, container: "stage-1", card: "card", full: { cpu: 2, memoryGb: 4 }, writing: null, resize: async () => ({ ok: true }), limitMs: 60_000 });
    await box.onSlotRequest({ nonce: "aaaaaaaa", n: 1, intent: "build" });
    let ran = false;
    const check = holdingSlot(keeper, { card: "card" }, async () => void (ran = true));
    await tick();
    expect(ran).toBe(false);
    box.end();
    await check;
    expect(ran).toBe(true);
  });
});
