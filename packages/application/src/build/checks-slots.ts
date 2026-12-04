// The machine's own checks take a run slot too (RFC 0014), through this one wrapper, so a card's checks and another card's agent do not run
// at the same time when there is one slot. A check holds a lease for one command (an install in a clean copy, a check, a sweep step, a replay),
// never for a pass of them: another card's command can go between two of a pass's commands.
//
// Nothing waits on itself:
//  - a check's lease is taken once, before its work starts, and its work asks for nothing (a check's container has no mailbox; `exec` never calls the wrapper again);
//  - a check that waits is waiting for a lease, and every lease ends: it is given back when its command ends (this `finally`), when its container's run ends
//    (the pack-runner's `end()`), or past its limit (the keeper's timer), whatever the holder is doing;
//  - the agent's release is read on its own chain in the build watch, so a hand-in the watch is awaiting, which runs a check that waits for that very lease, does not hold the release up.
import type { RunSlots, SlotAsk } from "./run-slots.ts";
import { randomUUID } from "node:crypto";

/** A check's lease lasts its own time limit and this much more: past it the lease ends by itself. */
export const CHECK_LEASE_MARGIN_MS = 5 * 60_000;
/** A check with no limit of its own. */
const DEFAULT_CHECK_LIMIT_MS = 30 * 60_000;

export async function holdingSlot<T>(slots: RunSlots | undefined, o: { card: string; timeoutMs?: number; signal?: AbortSignal; emit?: SlotAsk["emit"] }, work: () => Promise<T>): Promise<T> {
  if (!slots) return work();
  const holder = `check:${randomUUID()}`;
  const granted = await slots.acquire({ holder, card: o.card, limitMs: (o.timeoutMs ?? DEFAULT_CHECK_LIMIT_MS) + CHECK_LEASE_MARGIN_MS, ...(o.signal ? { signal: o.signal } : {}), ...(o.emit ? { emit: o.emit } : {}) });
  // Cancelled while waiting (the card's run was aborted): the work runs and sees the abort itself.
  try {
    return await work();
  } finally {
    if (granted.ok) slots.release(holder);
  }
}
