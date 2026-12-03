import { describe, expect, it } from "vitest";

import { type SlotState, acquire, drop, emptySlots, expire, release } from "../run-slots.ts";

const ask = (holder: string, card: string, limitMs = 60_000) => ({ holder, card, limitMs });
const heldBy = (state: SlotState): string[] => state.leases.map((l) => l.holder);
const queued = (state: SlotState): string[] => state.queue.map((w) => w.holder);

describe("the run slots' core", () => {
  it("grants a free slot at once", () => {
    const { state, granted } = acquire(emptySlots(1), ask("a", "card1"), 0);
    expect(granted).toEqual(["a"]);
    expect(heldBy(state)).toEqual(["a"]);
  });

  it("queues a second holder when the only slot is out, and grants it when the first gives it back", () => {
    let state = acquire(emptySlots(1), ask("a", "card1"), 0).state;
    const second = acquire(state, ask("b", "card2"), 10);
    expect(second.granted).toEqual([]);
    state = second.state;
    expect(queued(state)).toEqual(["b"]);
    const freed = release(state, "a", 20);
    expect(freed.granted).toEqual(["b"]);
    expect(heldBy(freed.state)).toEqual(["b"]);
    expect(queued(freed.state)).toEqual([]);
  });

  it("gives out as many leases as there are slots, oldest first", () => {
    let state = emptySlots(2);
    for (const [holder, card, at] of [["a", "c1", 0], ["b", "c2", 1], ["c", "c3", 2], ["d", "c4", 3]] as const) state = acquire(state, ask(holder, card), at).state;
    expect(heldBy(state)).toEqual(["a", "b"]);
    expect(queued(state)).toEqual(["c", "d"]);
    expect(release(state, "a", 10).granted).toEqual(["c"]);
  });

  it("is fair across cards: a card that holds a slot waits behind another card's older-or-newer waiter", () => {
    let state = emptySlots(2);
    state = acquire(state, ask("a1", "cardA"), 0).state;
    state = acquire(state, ask("x", "cardX"), 1).state;
    // cardA asks again with a second holder, then cardB: cardB has nothing yet, so it goes first although it is younger.
    state = acquire(state, ask("a2", "cardA"), 2).state;
    state = acquire(state, ask("b1", "cardB"), 3).state;
    expect(queued(state)).toEqual(["a2", "b1"]);
    expect(release(state, "x", 10).granted).toEqual(["b1"]);
  });

  it("an equal card load is decided by age", () => {
    let state = emptySlots(1);
    state = acquire(state, ask("a", "cardA"), 0).state;
    state = acquire(state, ask("b", "cardB"), 1).state;
    state = acquire(state, ask("c", "cardC"), 2).state;
    expect(release(state, "a", 5).granted).toEqual(["b"]);
  });

  it("never deadlocks on a holder that asks again: it already has the lease, and gives it back as often as it asked", () => {
    let state = acquire(emptySlots(1), ask("a", "c1"), 0).state;
    const again = acquire(state, ask("a", "c1"), 5);
    expect(again.granted).toEqual(["a"]);
    state = again.state;
    expect(state.leases).toHaveLength(1);
    state = acquire(state, ask("b", "c2"), 6).state;
    // The first return leaves the lease with its other user; the second ends it.
    const first = release(state, "a", 7);
    expect(first.granted).toEqual([]);
    expect(heldBy(first.state)).toEqual(["a"]);
    const second = release(first.state, "a", 8);
    expect(second.granted).toEqual(["b"]);
  });

  it("a holder that asks while it waits stays in the queue once", () => {
    let state = acquire(emptySlots(1), ask("a", "c1"), 0).state;
    state = acquire(state, ask("b", "c2"), 1).state;
    state = acquire(state, ask("b", "c2"), 2).state;
    expect(queued(state)).toEqual(["b"]);
    // Both asks are answered together, with one lease.
    const freed = release(state, "a", 3);
    expect(freed.granted).toEqual(["b"]);
    expect(freed.state.leases[0]?.count).toBe(2);
  });

  it("a lease ends by itself after its limit", () => {
    let state = acquire(emptySlots(1), ask("a", "c1", 1000), 0).state;
    state = acquire(state, ask("b", "c2"), 10).state;
    expect(expire(state, 999).granted).toEqual([]);
    const over = expire(state, 1000);
    expect(over.ended).toEqual(["a"]);
    expect(over.granted).toEqual(["b"]);
  });

  it("drop removes a holder's lease and its place in the queue (its container is gone, its run ended)", () => {
    let state = acquire(emptySlots(1), ask("a", "c1"), 0).state;
    state = acquire(state, ask("b", "c2"), 1).state;
    state = acquire(state, ask("c", "c3"), 2).state;
    const waiterGone = drop(state, "b", 3);
    expect(queued(waiterGone.state)).toEqual(["c"]);
    expect(waiterGone.granted).toEqual([]);
    const holderGone = drop(waiterGone.state, "a", 4);
    expect(holderGone.granted).toEqual(["c"]);
  });

  it("giving back what is not held, or dropping what is unknown, changes nothing", () => {
    const state = acquire(emptySlots(1), ask("a", "c1"), 0).state;
    expect(release(state, "zzz", 1)).toEqual({ state, granted: [], ended: [] });
    expect(drop(state, "zzz", 1)).toEqual({ state, granted: [], ended: [] });
  });
});
