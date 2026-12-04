// `SendOnce` over the one table of keys: what a key answered, and that one was taken, outlives the process.
import type { IdempotencyStore } from "./idempotency.ts";
import { PendingKeyError, ReusedKeyError, type SendOnce, type SendOnceInput, refusedBeforeSending, requestHash } from "./send-once.ts";

export function keptSendOnce(store: IdempotencyStore): SendOnce {
  return {
    async run<T>({ route, key, request }: SendOnceInput, send: () => Promise<{ status: number; body: T }>) {
      const held = await store.reserve({ route, key, hash: requestHash(request) });
      if (held.state === "conflict") throw new ReusedKeyError();
      if (held.state === "pending") throw new PendingKeyError();
      if (held.state === "answered") return held.answer as { status: number; body: T };
      let answer: { status: number; body: T };
      try {
        answer = await send();
      } catch (error) {
        if (refusedBeforeSending(error)) await store.release({ route, key });
        throw error;
      }
      // It went out: an answer that cannot be kept leaves the key pending, and the caller has it all the same.
      await store.record({ route, key }, answer).catch((error: unknown) => console.error(`could not record the answer of ${route}`, error));
      return answer;
    },
  };
}
