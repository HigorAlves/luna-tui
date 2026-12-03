// The run slots' keeper (RFC 0014): a host-wide queue of leases, `MACHINE_RUN_SLOTS` at once, oldest first and fair across cards.
// The core (packages/domain/src/build/run-slots.ts) is pure; this adds the promises, the clock and the rows. The keeper lives in memory only: a machine
// restart starts empty, which is right, since every container that held a lease is gone or asks again.
//
// A holder is a container (`container:<name>`) or one check the machine runs (`check:<id>`). A lease ends when it is given back, when
// its holder is dropped (the container is gone, the run ended) or after its limit. A wait over `WAIT_NOTICE_MS` is a row on the card.
import { type SlotRequest, type SlotState, acquire, drop, emptySlots, expire, nextExpiry, release, waitingCount } from "@hardness/domain/build";

/** A wait shorter than this leaves no row. */
export const WAIT_NOTICE_MS = 5_000;

export type SlotRowKind = "build.run_slot_waiting" | "build.run_slot";
export type SlotEnd = "released" | "expired" | "dropped";

export interface SlotAsk extends SlotRequest {
  /** The holder's run ends: a waiter leaves the queue, answered as cancelled. A lease already held is the holder's to give back. */
  signal?: AbortSignal;
  /** Rows on the asker's card: the wait began (past five seconds) and the wait ended. */
  emit?: (kind: SlotRowKind, payload: Record<string, unknown>) => void;
  /** The lease ended, whichever way: the holder's container goes back to its writing size here. Called once per lease. */
  onEnd?: (why: SlotEnd) => void;
}

export type SlotGrant = { ok: true; waitedMs: number } | { ok: false; reason: "cancelled" };

export interface RunSlots {
  /** Resolves when the holder holds a slot: at once when one is free or the holder already has one. */
  acquire(ask: SlotAsk): Promise<SlotGrant>;
  /** One use of the holder's lease is given back. */
  release(holder: string): void;
  /** The holder is gone: its lease and its place in the queue end. */
  drop(holder: string): void;
  snapshot(): { slots: number; held: string[]; waiting: string[] };
}

interface Pending {
  since: number;
  card: string;
  emit: SlotAsk["emit"];
  resolvers: Array<(grant: SlotGrant) => void>;
  notice: ReturnType<typeof setTimeout> | null;
  noticed: boolean;
  onAbort: Array<() => void>;
}

export function runSlots(options: { slots: number }): RunSlots {
  let state: SlotState = emptySlots(options.slots);
  const pending = new Map<string, Pending>();
  const ends = new Map<string, SlotAsk["onEnd"]>();
  let timer: ReturnType<typeof setTimeout> | null = null;

  const safely = (fn: () => void): void => {
    try {
      fn();
    } catch {
      // A row or a resize that fails never stops the queue.
    }
  };

  const reschedule = (): void => {
    if (timer) clearTimeout(timer);
    timer = null;
    const at = nextExpiry(state);
    if (at === null) return;
    timer = setTimeout(() => apply(expire(state, Date.now()), "expired"), Math.max(0, at - Date.now()));
    timer.unref?.();
  };

  const apply = (step: { state: SlotState; granted: string[]; ended: string[] }, why: SlotEnd): void => {
    state = step.state;
    for (const holder of step.ended) {
      const onEnd = ends.get(holder);
      ends.delete(holder);
      if (onEnd) safely(() => onEnd(why));
    }
    for (const holder of step.granted) {
      const wait = pending.get(holder);
      if (!wait) continue;
      pending.delete(holder);
      if (wait.notice) clearTimeout(wait.notice);
      const waitedMs = Date.now() - wait.since;
      if (waitedMs >= WAIT_NOTICE_MS) safely(() => wait.emit?.("build.run_slot", { holder, card: wait.card, waitedMs }));
      for (const resolve of wait.resolvers) resolve({ ok: true, waitedMs });
    }
    reschedule();
  };

  return {
    acquire(ask) {
      return new Promise<SlotGrant>((resolve) => {
        const now = Date.now();
        let wait = pending.get(ask.holder);
        if (!wait) {
          wait = { since: now, card: ask.card, emit: ask.emit, resolvers: [], notice: null, noticed: false, onAbort: [] };
          pending.set(ask.holder, wait);
        }
        wait.resolvers.push(resolve);
        if (!ends.has(ask.holder) && ask.onEnd) ends.set(ask.holder, ask.onEnd);
        const entry = wait;
        if (ask.signal) {
          const leave = (): void => {
            if (pending.get(ask.holder) !== entry) return;
            // Cancelled while waiting: the place in the queue goes with it. A holder that was granted is no longer pending, and keeps its lease.
            pending.delete(ask.holder);
            if (entry.notice) clearTimeout(entry.notice);
            ends.delete(ask.holder);
            for (const done of entry.resolvers) done({ ok: false, reason: "cancelled" });
            apply(drop(state, ask.holder, Date.now()), "dropped");
          };
          if (ask.signal.aborted) {
            queueMicrotask(leave);
          } else {
            ask.signal.addEventListener("abort", leave, { once: true });
          }
        }
        const step = acquire(state, ask, now);
        apply(step, "released");
        const still = pending.get(ask.holder);
        if (still && !still.notice && !still.noticed) {
          still.notice = setTimeout(() => {
            still.noticed = true;
            safely(() => still.emit?.("build.run_slot_waiting", { holder: ask.holder, card: still.card, waiting: waitingCount(state) }));
          }, WAIT_NOTICE_MS);
          still.notice.unref?.();
        }
      });
    },
    release(holder) {
      apply(release(state, holder, Date.now()), "released");
    },
    drop(holder) {
      const wait = pending.get(holder);
      if (wait) {
        pending.delete(holder);
        if (wait.notice) clearTimeout(wait.notice);
        for (const done of wait.resolvers) done({ ok: false, reason: "cancelled" });
      }
      apply(drop(state, holder, Date.now()), "dropped");
    },
    snapshot: () => ({ slots: state.slots, held: state.leases.map((l) => l.holder), waiting: state.queue.map((w) => w.holder) }),
  };
}
