import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

import { type RunSlots, runSlots } from "../../run-slots.ts";
import { slotMailbox } from "../run-slot-mailbox.ts";

const FULL = { cpu: 4, memoryGb: 12 };
const WRITING = { cpu: 1, memoryGb: 2 };
const ask = (n = 1) => ({ nonce: "aaaaaaaa", n, intent: "test" });

beforeEach(() => void vi.useFakeTimers());
afterEach(() => void vi.useRealTimers());

function setup(over: { writing?: typeof WRITING | null; resize?: (name: string, size: { cpu: number; memoryGb: number }) => Promise<{ ok: boolean; reason?: string }>; slots?: RunSlots; container?: string } = {}) {
  const sizes: Array<{ cpu: number; memoryGb: number }> = [];
  const rows: string[] = [];
  const slots = over.slots ?? runSlots({ slots: 1 });
  const box = slotMailbox({
    slots,
    container: over.container ?? "stage-1",
    card: "card-1",
    full: FULL,
    writing: over.writing === undefined ? WRITING : over.writing,
    resize: over.resize ?? (async (_name, size) => (sizes.push(size), { ok: true })),
    emit: (kind) => rows.push(kind),
    limitMs: 60_000,
    retryMs: 1_000,
  });
  return { box, sizes, rows, slots };
}

describe("a container's run slot mailbox", () => {
  it("lets two writers of one card hold the one slot in turn, each with its own lease and size", async () => {
    const slots = runSlots({ slots: 1 });
    const a = setup({ slots, container: "writer-a" });
    const b = setup({ slots, container: "writer-b" });
    await a.box.onSlotRequest(ask());
    const waiting = b.box.onSlotRequest(ask());
    await vi.advanceTimersByTimeAsync(1_000);
    expect(slots.snapshot().held).toEqual(["container:writer-a"]);
    expect(b.sizes).toEqual([]);
    await a.box.onSlotRelease({ nonce: "aaaaaaaa", n: 1, request: 1 });
    await expect(waiting).resolves.toMatchObject({ ok: true });
    expect(slots.snapshot().held).toEqual(["container:writer-b"]);
    expect(a.sizes.at(-1)).toEqual(WRITING);
    expect(b.sizes).toEqual([FULL]);
    b.box.end();
    expect(slots.snapshot().held).toEqual([]);
  });

  it("raises the container to the sandbox's size when the slot is granted, and lowers it when it is given back", async () => {
    const { box, sizes } = setup();
    await expect(box.onSlotRequest(ask())).resolves.toEqual({ ok: true, waitedMs: 0 });
    expect(sizes).toEqual([FULL]);
    await box.onSlotRelease({ nonce: "aaaaaaaa", n: 1 });
    expect(sizes).toEqual([FULL, WRITING]);
  });

  it("resizes nothing when the repository sets no writing size, and still holds the slot", async () => {
    const { box, sizes, slots } = setup({ writing: null });
    await box.onSlotRequest(ask());
    expect(slots.snapshot().held).toEqual(["container:stage-1"]);
    await box.onSlotRelease({ nonce: "aaaaaaaa", n: 1 });
    expect(sizes).toEqual([]);
    expect(slots.snapshot().held).toEqual([]);
  });

  it("a refused raise gives the slot back and answers that the command runs as today", async () => {
    const { box, slots } = setup({ resize: async () => ({ ok: false, reason: "no" }) });
    await expect(box.onSlotRequest(ask())).resolves.toMatchObject({ ok: false });
    expect(slots.snapshot().held).toEqual([]);
  });

  it("a refused lowering is tried again later and never fails anything", async () => {
    const results = [{ ok: true }, { ok: false, reason: "in use" }, { ok: false, reason: "in use" }, { ok: true }];
    const seen: Array<{ cpu: number; memoryGb: number }> = [];
    const { box } = setup({ resize: async (_n, size) => (seen.push(size), results.shift()!) });
    await box.onSlotRequest(ask());
    await box.onSlotRelease({ nonce: "aaaaaaaa", n: 1 });
    await vi.advanceTimersByTimeAsync(1_000);
    await vi.advanceTimersByTimeAsync(2_000);
    expect(seen).toEqual([FULL, WRITING, WRITING, WRITING]);
  });

  it("a lowering that is waiting is dropped when a new lease starts: the container is not shrunk under a command", async () => {
    const results = [{ ok: true }, { ok: false, reason: "in use" }, { ok: true }];
    const seen: Array<{ cpu: number; memoryGb: number }> = [];
    const { box } = setup({ resize: async (_n, size) => (seen.push(size), results.shift() ?? { ok: true }) });
    await box.onSlotRequest(ask(1));
    await box.onSlotRelease({ nonce: "aaaaaaaa", n: 1 });
    await box.onSlotRequest(ask(2));
    await vi.advanceTimersByTimeAsync(5_000);
    expect(seen).toEqual([FULL, WRITING, FULL]);
  });

  it("gives the lease up at the run's end, and its place in the queue", async () => {
    const slots = runSlots({ slots: 1 });
    const first = setup({ slots, container: "stage-1" });
    const second = setup({ slots, container: "stage-2" });
    await first.box.onSlotRequest(ask());
    const waiting = second.box.onSlotRequest(ask());
    first.box.end();
    await expect(waiting).resolves.toMatchObject({ ok: true });
    second.box.end();
    expect(slots.snapshot()).toMatchObject({ held: [], waiting: [] });
  });

  it("a request the factory cancelled while it waited is given back when it is granted, and a cancel that came first is remembered", async () => {
    const slots = runSlots({ slots: 1 });
    const holder = setup({ slots, container: "stage-1" });
    const other = setup({ slots, container: "stage-2" });
    await holder.box.onSlotRequest(ask(1));
    const late = other.box.onSlotRequest(ask(7));
    await other.box.onSlotRelease({ nonce: "aaaaaaaa", n: 1, request: 7, cancel: true });
    await holder.box.onSlotRelease({ nonce: "aaaaaaaa", n: 1, request: 1 });
    await expect(late).resolves.toMatchObject({ ok: false });
    expect(slots.snapshot().held).toEqual([]);
    // The cancel read before its request: the request is refused when it comes.
    await other.box.onSlotRelease({ nonce: "aaaaaaaa", n: 2, request: 8, cancel: true });
    await expect(other.box.onSlotRequest(ask(8))).resolves.toMatchObject({ ok: false });
    expect(slots.snapshot().held).toEqual([]);
  });

  it("a cancel that comes after the grant gives that lease back", async () => {
    const { box, slots } = setup();
    await box.onSlotRequest(ask(3));
    await box.onSlotRelease({ nonce: "aaaaaaaa", n: 1, request: 3, cancel: true });
    expect(slots.snapshot().held).toEqual([]);
  });

  it("says it is waiting only while a request waits for its slot (Build's working time does not count that wait)", async () => {
    const slots = runSlots({ slots: 1 });
    const holder = setup({ slots, container: "stage-1" });
    const other = setup({ slots, container: "stage-2" });
    await holder.box.onSlotRequest(ask(1));
    expect(other.box.waiting()).toBe(false);
    const late = other.box.onSlotRequest(ask(2));
    expect(other.box.waiting()).toBe(true);
    await holder.box.onSlotRelease({ nonce: "aaaaaaaa", n: 1, request: 1 });
    await late;
    expect(other.box.waiting()).toBe(false);
  });

  it("a request after the run's end is refused", async () => {
    const { box } = setup();
    box.end();
    await expect(box.onSlotRequest(ask())).resolves.toMatchObject({ ok: false });
  });

  it("passes the keeper's rows on to the card", async () => {
    const slots = runSlots({ slots: 1 });
    const first = setup({ slots, container: "stage-1" });
    const second = setup({ slots, container: "stage-2" });
    await first.box.onSlotRequest(ask());
    const waiting = second.box.onSlotRequest(ask());
    await vi.advanceTimersByTimeAsync(6_000);
    first.box.end();
    await waiting;
    expect(second.rows).toEqual(["build.run_slot_waiting", "build.run_slot"]);
  });
});
