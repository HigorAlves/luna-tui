// The jobs' rows, and the keys `POST /jobs` is made once by.
import type { Job, JobKind } from "@hardness/contracts";

export interface JobStore {
  insert(job: { id: string; kind: JobKind; at: Date }): Promise<Job>;
  /** Changes the job only while it is in one of `from`; null otherwise. */
  update(id: string, from: ReadonlyArray<Job["state"]>, change: Partial<{ state: Job["state"]; startedAt: Date; finishedAt: Date; error: Job["error"]; result: unknown }>): Promise<Job | null>;
  get(id: string): Promise<Job | null>;
  /** Made after `since`, newest first. */
  list(since: Date): Promise<Job[]>;
  /** The jobs a machine that stopped left queued or running, as failed. Answers their ids. */
  failLeft(at: Date, error: NonNullable<Job["error"]>): Promise<string[]>;
  prune(before: Date): Promise<void>;
}

/** The stream's idempotency store (`idempotency_keys`) is one. */
export interface JobKeys {
  reserve(request: { route: string; key: string; hash: string }): Promise<{ state: "mine" } | { state: "answered"; answer: { status: number; body: unknown } } | { state: "pending" } | { state: "conflict" }>;
  record(request: { route: string; key: string }, answer: { status: number; body: unknown }): Promise<void>;
  release(request: { route: string; key: string }): Promise<void>;
}
