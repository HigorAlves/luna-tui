// The slow work as jobs (RFC 0014, B7): what a synchronous route of the same name would keep a client waiting for. A job is a row from the start; its input
// is not kept, so a restart fails what it cut off and runs nothing again by itself.
import { createHash, randomUUID } from "node:crypto";
import type { Job, JobInput, JobKind } from "@hardness/contracts";

import type { JobKeys, JobStore } from "./job-store.ts";

export interface JobRunner {
  /** Refuses (`JobRefused`, a `ZodError`) what the route would refuse before it starts. */
  check(input: Record<string, unknown>): Promise<void>;
  run(input: Record<string, unknown>, signal: AbortSignal): Promise<unknown>;
}

/** The work or its input is refused, with the code its route answers. */
export class JobRefused extends Error {
  constructor(
    readonly code: string,
    message: string,
  ) {
    super(message);
    this.name = "JobRefused";
  }
}

export class NoJobError extends Error {
  constructor() {
    super("no such job");
    this.name = "NoJobError";
  }
}

export class NoJobKindError extends Error {
  constructor(kind: string) {
    super(`this machine runs no ${kind} jobs`);
    this.name = "NoJobKindError";
  }
}

export class JobKeyConflictError extends Error {
  constructor(key: string) {
    super(`Idempotency-Key "${key}" came with another request`);
    this.name = "JobKeyConflictError";
  }
}

export class IdempotencyPendingError extends Error {
  constructor(key: string) {
    super(`the first request with Idempotency-Key "${key}" has no recorded answer: it may have been done, so it is not done again`);
    this.name = "IdempotencyPendingError";
  }
}

export interface JobsDeps {
  store: JobStore;
  keys: JobKeys;
  /** A kind with no runner is one this machine has off. */
  runners: Partial<Record<JobKind, JobRunner>>;
  /** The stream's `job.changed`. */
  changed(id: string, state: Job["state"]): void;
  now?: () => Date;
  /** How many run at once; the packs have their own cap beside it. */
  atOnce?: number;
  warn?: (line: string) => void;
}

export const JOBS_ROUTE = "POST /jobs";
/** `GET /jobs` lists this much. */
export const LIST_MS = 24 * 60 * 60 * 1000;
/** A row lives as long as a key does: a key answers with its job. */
const KEEP_MS = 30 * LIST_MS;

/** Keys sorted at every level, so the same body in another order is the same request. */
const canonical = (value: unknown): unknown =>
  Array.isArray(value) ? value.map(canonical) : value !== null && typeof value === "object" ? Object.fromEntries(Object.entries(value).sort(([a], [b]) => (a < b ? -1 : 1)).map(([k, v]) => [k, canonical(v)])) : value;

export class Jobs {
  private readonly waiting: Array<{ id: string; kind: JobKind; input: Record<string, unknown> }> = [];
  private readonly running = new Map<string, AbortController>();
  private closed = false;
  private readonly now: () => Date;

  constructor(private readonly deps: JobsDeps) {
    this.now = deps.now ?? (() => new Date());
  }

  /** Fails what the last machine left. */
  async open(): Promise<void> {
    this.closed = false;
    for (const id of await this.deps.store.failLeft(this.now(), { error: "interrupted", message: "the backend stopped while it ran: start it again" })) this.deps.changed(id, "failed");
    await this.deps.store.prune(new Date(this.now().getTime() - KEEP_MS));
  }

  /** Tells the running ones to stop and starts no other. What has not ended is failed by the next `open`. */
  close(): void {
    this.closed = true;
    this.waiting.length = 0;
    for (const controller of this.running.values()) controller.abort();
  }

  async start({ kind, input }: JobInput, key: string): Promise<Job> {
    const request = { route: JOBS_ROUTE, key, hash: createHash("sha256").update(JSON.stringify(canonical({ kind, input }))).digest("hex") };
    const held = await this.deps.keys.reserve(request);
    if (held.state === "conflict") throw new JobKeyConflictError(key);
    if (held.state === "pending") throw new IdempotencyPendingError(key);
    if (held.state === "answered") return held.answer.body as Job;
    let job: Job;
    try {
      const runner = this.deps.runners[kind];
      if (!runner) throw new NoJobKindError(kind);
      await runner.check(input);
      job = await this.deps.store.insert({ id: randomUUID(), kind, at: this.now() });
    } catch (error) {
      await this.deps.keys.release(request);
      throw error;
    }
    this.waiting.push({ id: job.id, kind, input });
    // The job is made: a key that could not be recorded stays pending, and a retry is told to ask.
    await this.deps.keys.record(request, { status: 202, body: job }).catch((error: unknown) => this.warn(error));
    this.deps.changed(job.id, "queued");
    this.next();
    return job;
  }

  async get(id: string): Promise<Job> {
    const job = await this.deps.store.get(id);
    if (!job) throw new NoJobError();
    return job;
  }

  list(): Promise<Job[]> {
    return this.deps.store.list(new Date(this.now().getTime() - LIST_MS));
  }

  /** Asks it to stop: one that waits is cancelled, one that runs is told and ends as its work does. */
  async stop(id: string): Promise<Job> {
    const at = this.waiting.findIndex((job) => job.id === id);
    if (at >= 0) {
      this.waiting.splice(at, 1);
      const cancelled = await this.deps.store.update(id, ["queued"], { state: "cancelled", finishedAt: this.now() });
      if (cancelled) this.deps.changed(id, "cancelled");
    }
    this.running.get(id)?.abort();
    return this.get(id);
  }

  private next(): void {
    while (!this.closed && this.running.size < (this.deps.atOnce ?? 3)) {
      const job = this.waiting.shift();
      if (!job) return;
      const controller = new AbortController();
      this.running.set(job.id, controller);
      void this.run(job, controller)
        .catch((error: unknown) => this.warn(error))
        .finally(() => {
          this.running.delete(job.id);
          this.next();
        });
    }
  }

  private async run({ id, kind, input }: { id: string; kind: JobKind; input: Record<string, unknown> }, { signal }: AbortController): Promise<void> {
    if (!(await this.deps.store.update(id, ["queued"], { state: "running", startedAt: this.now() }))) return;
    this.deps.changed(id, "running");
    const end = async (change: { state: Job["state"]; error?: Job["error"]; result?: unknown }) => {
      // A job that was ended meanwhile (a restart of the machine over the same rows) stays as it was ended.
      if (await this.deps.store.update(id, ["running"], { ...change, finishedAt: this.now() })) this.deps.changed(id, change.state);
    };
    try {
      const result = await this.deps.runners[kind]!.run(input, signal);
      await end({ state: "done", result: result ?? null });
    } catch (error) {
      // Told to stop by the machine's own end it is nobody's cancel: the next `open` says it was cut off.
      if (signal.aborted) return this.closed ? undefined : end({ state: "cancelled" });
      await end({ state: "failed", error: error instanceof JobRefused ? { error: error.code, message: error.message } : { error: "job_failed", message: error instanceof Error ? error.message : String(error) } });
    }
  }

  private warn(error: unknown): void {
    (this.deps.warn ?? console.warn)(`jobs: ${error instanceof Error ? error.message : String(error)}`);
  }
}
