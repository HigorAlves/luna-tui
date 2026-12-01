// The run slots' core (RFC 0014): which holders hold a lease and which wait, as a value. Every step returns the next state and
// the holders that were granted or whose lease ended by it; the clock is an argument, so nothing here waits or reads time.
//
// The rules that keep it from deadlocking, each with a test:
//  - a holder is one name (a container's, or one check's): asking again while it holds or waits adds a use to what it has, never a second slot;
//  - a lease ends when every use was given back, when its holder is dropped (its container is gone, its run ended) or past its limit;
//  - the next waiter is the one whose card holds the fewest leases, then the oldest: a card with one slot out does not take the second ahead of another card.

export interface SlotRequest {
  /** A container (`container:<name>`) or a check the machine runs (`check:<id>`). */
  holder: string;
  /** The card the holder works for: slots are shared fairly between cards. */
  card: string;
  /** How long the lease may last once granted: past it the lease ends by itself. */
  limitMs: number;
}

export interface Lease extends SlotRequest {
  since: number;
  expiresAt: number;
  /** Uses that have not been given back: a holder that asked again holds one lease for both. */
  count: number;
}

export interface Waiter extends SlotRequest {
  since: number;
  count: number;
}

export interface SlotState {
  slots: number;
  leases: Lease[];
  queue: Waiter[];
}

/** What a step did besides the new state: the holders now holding (granted) and the holders whose lease ended (ended). */
export interface SlotStep {
  state: SlotState;
  granted: string[];
  ended: string[];
}

export const emptySlots = (slots: number): SlotState => ({ slots, leases: [], queue: [] });

/** Grants slots to waiters while there is room: the card holding the fewest leases first, then the oldest request. */
function fill(state: SlotState, now: number, ended: string[] = []): SlotStep {
  const leases = [...state.leases];
  const queue = [...state.queue];
  const granted: string[] = [];
  while (leases.length < state.slots && queue.length > 0) {
    let best = 0;
    for (let i = 1; i < queue.length; i += 1) {
      const a = queue[i]!;
      const b = queue[best]!;
      const load = leases.filter((l) => l.card === a.card).length - leases.filter((l) => l.card === b.card).length;
      if (load < 0 || (load === 0 && a.since < b.since)) best = i;
    }
    const [next] = queue.splice(best, 1);
    leases.push({ holder: next!.holder, card: next!.card, limitMs: next!.limitMs, since: now, expiresAt: now + next!.limitMs, count: next!.count });
    granted.push(next!.holder);
  }
  return { state: { slots: state.slots, leases, queue }, granted, ended };
}

/** A holder asks for a slot. `granted` names it when it holds one after this step (a holder that already had one included). */
export function acquire(state: SlotState, request: SlotRequest, now: number): SlotStep {
  const held = state.leases.find((l) => l.holder === request.holder);
  if (held) return { state: { ...state, leases: state.leases.map((l) => (l === held ? { ...l, count: l.count + 1 } : l)) }, granted: [request.holder], ended: [] };
  const waiting = state.queue.find((w) => w.holder === request.holder);
  if (waiting) return { state: { ...state, queue: state.queue.map((w) => (w === waiting ? { ...w, count: w.count + 1 } : w)) }, granted: [], ended: [] };
  return fill({ ...state, queue: [...state.queue, { ...request, since: now, count: 1 }] }, now);
}

/** One use of a holder's lease is given back; the lease ends with its last use. A holder that holds nothing changes nothing. */
export function release(state: SlotState, holder: string, now: number): SlotStep {
  const held = state.leases.find((l) => l.holder === holder);
  if (!held) return { state, granted: [], ended: [] };
  if (held.count > 1) return { state: { ...state, leases: state.leases.map((l) => (l === held ? { ...l, count: l.count - 1 } : l)) }, granted: [], ended: [] };
  return fill({ ...state, leases: state.leases.filter((l) => l !== held) }, now, [holder]);
}

/** A holder is gone (its container, its run): its lease and its place in the queue end whatever its count. */
export function drop(state: SlotState, holder: string, now: number): SlotStep {
  const held = state.leases.some((l) => l.holder === holder);
  const waiting = state.queue.some((w) => w.holder === holder);
  if (!held && !waiting) return { state, granted: [], ended: [] };
  return fill({ ...state, leases: state.leases.filter((l) => l.holder !== holder), queue: state.queue.filter((w) => w.holder !== holder) }, now, held ? [holder] : []);
}

/** Leases past their limit end. */
export function expire(state: SlotState, now: number): SlotStep {
  const over = state.leases.filter((l) => l.expiresAt <= now);
  if (over.length === 0) return { state, granted: [], ended: [] };
  return fill({ ...state, leases: state.leases.filter((l) => l.expiresAt > now) }, now, over.map((l) => l.holder));
}

/** When the next lease ends by itself, or null with none out. */
export const nextExpiry = (state: SlotState): number | null => (state.leases.length === 0 ? null : Math.min(...state.leases.map((l) => l.expiresAt)));

/** How many holders wait. */
export const waitingCount = (state: SlotState): number => state.queue.length;
