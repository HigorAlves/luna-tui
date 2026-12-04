// `Sends` over the one table of keys: what a key answered, and that one was taken, outlives the process.
import type { IdempotencyStore } from "@application/ops/idempotency.ts";
import { SendConflictError, SendPendingError, type SendRequest, type Sends, sendHash } from "./jira-sends.ts";

export function keptSends(store: IdempotencyStore): Sends {
  return {
    async run<T>({ route, key, body }: SendRequest, send: () => Promise<{ status: number; response: T }>, refused: (error: unknown) => boolean) {
      const held = await store.reserve({ route, key, hash: sendHash(body) });
      if (held.state === "conflict") throw new SendConflictError();
      if (held.state === "pending") throw new SendPendingError();
      if (held.state === "answered") return { status: held.answer.status, response: held.answer.body as T };
      let answer: { status: number; response: T };
      try {
        answer = await send();
      } catch (error) {
        if (refused(error)) await store.release({ route, key });
        throw error;
      }
      // It went out: an answer that cannot be kept leaves the key pending, and the caller has it all the same.
      await store.record({ route, key }, { status: answer.status, body: answer.response ?? null }).catch((error: unknown) => console.error(`could not record the answer of ${route}`, error));
      return answer;
    },
  };
}
