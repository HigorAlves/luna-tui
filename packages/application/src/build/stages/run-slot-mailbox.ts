// What the machine does with one container's slot requests (RFC 0014): it holds a lease for the container in the keeper while a command that
// tests, builds or installs runs, raises the container to the sandbox's size for it and lowers it to the writing size after. The build watch
// reads the mailbox files; this is its handlers.
//
// A lease or a resize gives a container nothing new: the size never goes above `full`, the sandbox's own, and the only call out is `resize`.
// A raise that is refused means the command would run small: the slot goes back at once and the factory is told to run it as it would without
// one. A lowering that is refused (more memory in use than the writing size) is tried again later and never fails anything.
import type { SlotAnswer, SlotRelease, SlotRequest } from "./build-watch.ts";
import type { RunSlots, SlotAsk } from "../run-slots.ts";

/** How long a container's lease may last: the agent's shell tool stops a command at ten minutes, and this is that and a margin. */
export const SLOT_LEASE_MS = 15 * 60_000;

export interface Size {
  cpu: number;
  memoryGb: number;
}

export interface SlotMailboxOptions {
  slots: RunSlots;
  /** The container's name; its lease's holder is `container:<name>`. */
  container: string;
  /** The card the run works for: the keeper shares slots fairly across cards. */
  card: string;
  /** The sandbox's size, held to the host: what the container has while it holds a lease. */
  full: Size;
  /** The writing size, or null when the repository sets none: no resize is made then, and the lease still orders the commands. */
  writing: Size | null;
  resize: (container: string, size: Size) => Promise<{ ok: boolean; reason?: string }>;
  emit?: SlotAsk["emit"];
  /** How long a lease may last before it ends by itself. */
  limitMs: number;
  /** How long before a refused lowering is tried again (doubling), and how many tries. */
  retryMs?: number;
  retries?: number;
}

export interface SlotMailbox {
  onSlotRequest(request: SlotRequest): Promise<SlotAnswer>;
  onSlotRelease(request: SlotRelease): Promise<void>;
  /** Whether a request is waiting for its slot now. */
  waiting(): boolean;
  /** The run is over: the lease and any place in the queue end. The container is gone, so nothing is lowered. */
  end(): void;
}

export function slotMailbox(options: SlotMailboxOptions): SlotMailbox {
  const holder = `container:${options.container}`;
  const controller = new AbortController();
  let ended = false;
  let retry: ReturnType<typeof setTimeout> | null = null;
  let generation = 0;
  let inQueue = 0;
  /** The requests that hold a lease use, and those the factory cancelled before they were granted. Request numbers are the factory's; the mailbox is one container's. */
  const granted = new Set<number>();
  const cancelled = new Set<number>();

  /** Lowers to the writing size; a refusal is tried again later, until a new lease starts or the run ends. */
  const lower = (attempt: number, mine: number): void => {
    const writing = options.writing;
    if (!writing || ended || mine !== generation) return;
    void options.resize(options.container, writing).then(
      (result) => {
        if (result.ok || ended || mine !== generation || attempt + 1 >= (options.retries ?? 8)) return;
        retry = setTimeout(() => lower(attempt + 1, mine), (options.retryMs ?? 5_000) * 2 ** attempt);
        retry.unref?.();
      },
      () => {},
    );
  };

  return {
    async onSlotRequest(request) {
      if (ended) return { ok: false, reason: "the run has ended" };
      inQueue += 1;
      const granted_ = await options.slots.acquire({
        holder,
        card: options.card,
        limitMs: options.limitMs,
        signal: controller.signal,
        ...(options.emit ? { emit: options.emit } : {}),
        onEnd: () => {
          generation += 1;
          lower(0, generation);
        },
      });
      inQueue -= 1;
      if (!granted_.ok) return { ok: false, reason: "no slot: the run ended while waiting" };
      // The factory stopped waiting for this one: the lease it was just given goes straight back.
      if (cancelled.delete(request.n)) {
        options.slots.release(holder);
        return { ok: false, reason: "the request was cancelled" };
      }
      // A lowering still waiting for its turn is dropped: the container is about to be used at its full size.
      generation += 1;
      if (retry) clearTimeout(retry);
      retry = null;
      if (options.writing) {
        const raised = await options.resize(options.container, options.full).catch(() => ({ ok: false, reason: "resize failed" }));
        if (!raised.ok) {
          granted.delete(request.n);
          options.slots.release(holder);
          return { ok: false, reason: `the container could not be raised: ${raised.reason ?? "refused"}` };
        }
      }
      granted.add(request.n);
      return { ok: true, waitedMs: granted_.waitedMs };
    },
    waiting: () => inQueue > 0,
    async onSlotRelease(release) {
      if (release.request !== undefined) {
        if (granted.delete(release.request)) options.slots.release(holder);
        else if (release.cancel) cancelled.add(release.request);
        return;
      }
      options.slots.release(holder);
    },
    end() {
      ended = true;
      generation += 1;
      if (retry) clearTimeout(retry);
      retry = null;
      controller.abort();
      options.slots.drop(holder);
    },
  };
}
