// A model's answer kept by the hash of exactly what the model read, on the machine's disk, so a restart does not ask the same question again.
// Callers keep only an answer that worked: a failed call is never kept.
import { createHash } from "node:crypto";

import { PACKS, type PackId } from "@hardness/contracts";

export interface AnswerKeep {
  /** Reads never throw: a missing or damaged entry is `undefined`. */
  get(key: string): Promise<unknown | undefined>;
  /** A write that cannot be made is dropped: the question is asked again next time. */
  set(key: string, value: unknown): Promise<void>;
}

/** The key of one question: the pack's own definition (so a changed pack asks again) and the input the model reads. */
export function keepKey(pack: PackId, input: unknown): string {
  return createHash("sha256").update(JSON.stringify([PACKS[pack], input])).digest("hex");
}
