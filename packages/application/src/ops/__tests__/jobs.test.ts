// The slow work as jobs: made once by their key, run a few at a time, stopped when asked, and never left running by a restart.
import type { JobKind } from "@hardness/contracts";
import { describe, expect, it, vi } from "vitest";

import { memoryJobKeys, memoryJobStore } from "@hardness/testing/memory-jobs";
import { IdempotencyPendingError, JobKeyConflictError, JobRefused, type JobRunner, Jobs, NoJobError, NoJobKindError } from "../jobs.ts";

const T0 = new Date("2026-12-01T10:00:00Z");

/** A job's work that ends when the test says. */
function work() {
  const started: Array<{ input: Record<string, unknown>; signal: AbortSignal; done: (result: unknown) => void; fail: (error: unknown) => void }> = [];
  const runner: JobRunner = {
    check: async (input) => {
      if (input.bad) throw new JobRefused("unknown_repo", "the machine does not know that repository");
    },
    run: (input, signal) => new Promise((done, fail) => void started.push({ input, signal, done, fail })),
  };
  return { started, runner };
}

function world(store = memoryJobStore(), keys = memoryJobKeys()) {
  const w = work();
  const said: string[] = [];
  const clock = { at: T0.getTime() };
  const jobs = new Jobs({ store, keys, runners: { design_spec: w.runner, change_evidence: w.runner } as Partial<Record<JobKind, JobRunner>>, changed: (id, state) => said.push(`${id.slice(0, 4)} ${state}`), now: () => new Date(clock.at), atOnce: 2 });
  let n = 0;
  const start = (kind: JobKind = "design_spec", input: Record<string, unknown> = { repo: "acme/app" }, key = `k${n++}`) => jobs.start({ kind, input }, key);
  const settled = async (id: string) => vi.waitFor(async () => {
    const job = await jobs.get(id);
    if (job.state === "queued" || job.state === "running") throw new Error("not yet");
    return job;
  });
  return { jobs, start, settled, said, clock, store, keys, ...w };
}

describe("a job", () => {
  it("is queued, runs, and ends with what its work answered", async () => {
    const w = world();
    const job = await w.start();
    expect(job).toMatchObject({ kind: "design_spec", state: "queued", createdAt: T0.toISOString(), startedAt: null, finishedAt: null, error: null, result: null });
    await vi.waitFor(() => expect(w.started).toHaveLength(1));
    expect(w.started[0]!.input).toEqual({ repo: "acme/app" });
    expect(await w.jobs.get(job.id)).toMatchObject({ state: "running", startedAt: T0.toISOString() });
    w.started[0]!.done({ kind: "spec" });
    expect(await w.settled(job.id)).toMatchObject({ state: "done", result: { kind: "spec" }, finishedAt: T0.toISOString(), error: null });
    expect(w.said.map((s) => s.split(" ")[1])).toEqual(["queued", "running", "done"]);
  });

  it("that fails says why, as its route would have, and any other error in its own words", async () => {
    const w = world();
    const [a, b] = [await w.start(), await w.start()];
    await vi.waitFor(() => expect(w.started).toHaveLength(2));
    w.started[0]!.fail(new JobRefused("design_failed", "no valid answer"));
    w.started[1]!.fail(new Error("boom"));
    expect(await w.settled(a.id)).toMatchObject({ state: "failed", error: { error: "design_failed", message: "no valid answer" }, result: null });
    expect(await w.settled(b.id)).toMatchObject({ state: "failed", error: { error: "job_failed", message: "boom" } });
  });

  it("with an input its route would refuse is not made, and its key is free again", async () => {
    const w = world();
    await expect(w.start("design_spec", { bad: true }, "k")).rejects.toThrow(JobRefused);
    expect(await w.jobs.list()).toEqual([]);
    expect(await w.start("design_spec", { repo: "acme/app" }, "k")).toMatchObject({ state: "queued" });
  });

  it("of a kind this machine has off is refused", async () => {
    await expect(world().start("economy_import")).rejects.toThrow(NoJobKindError);
  });

  it("no one knows is not there", async () => {
    await expect(world().jobs.get("nope")).rejects.toThrow(NoJobError);
  });
});

describe("the key", () => {
  it("makes one job: again it is the same answer, with another input a conflict", async () => {
    const w = world();
    const first = await w.start("design_spec", { repo: "acme/app", link: "x" }, "k");
    expect(await w.start("design_spec", { link: "x", repo: "acme/app" }, "k"), "the same, in another order").toEqual(first);
    await expect(w.start("design_spec", { repo: "acme/other" }, "k")).rejects.toThrow(JobKeyConflictError);
    await expect(w.start("change_evidence", { repo: "acme/app", link: "x" }, "k")).rejects.toThrow(JobKeyConflictError);
    expect(await w.jobs.list()).toHaveLength(1);
  });

  it("of a request whose answer was never recorded is pending: it may have been made", async () => {
    const keys = memoryJobKeys();
    keys.record = () => Promise.reject(new Error("the database went away"));
    const w = world(memoryJobStore(), keys);
    const job = await w.start("design_spec", { repo: "a/b" }, "k");
    expect(job.state, "it was made, and it runs").toBe("queued");
    await expect(w.start("design_spec", { repo: "a/b" }, "k")).rejects.toThrow(IdempotencyPendingError);
  });
});

describe("several", () => {
  it("run two at a time, in order", async () => {
    const w = world();
    const made = [await w.start(), await w.start(), await w.start()];
    await vi.waitFor(() => expect(w.started).toHaveLength(2));
    expect((await w.jobs.get(made[2]!.id)).state).toBe("queued");
    w.started[0]!.done(1);
    await vi.waitFor(() => expect(w.started).toHaveLength(3));
    expect((await w.jobs.get(made[2]!.id)).state).toBe("running");
  });

  it("the list is the last day's, newest first", async () => {
    const w = world();
    const old = await w.start();
    w.clock.at += 25 * 3_600_000;
    const young = await w.start();
    w.clock.at += 1000;
    const newest = await w.start();
    expect((await w.jobs.list()).map((j) => j.id)).toEqual([newest.id, young.id]);
    expect((await w.jobs.get(old.id)).id, "still read by its id").toBe(old.id);
  });
});

describe("asked to stop", () => {
  it("one that waits is cancelled and never starts", async () => {
    const w = world();
    const [, , third] = [await w.start(), await w.start(), await w.start()];
    await vi.waitFor(() => expect(w.started).toHaveLength(2));
    expect(await w.jobs.stop(third!.id)).toMatchObject({ state: "cancelled" });
    w.started[0]!.done(1);
    w.started[1]!.done(1);
    await new Promise((resolve) => setTimeout(resolve, 10));
    expect(w.started).toHaveLength(2);
  });

  it("one that runs is told; it is cancelled when its work stops, and done when the work ended first", async () => {
    const w = world();
    const [a, b] = [await w.start(), await w.start()];
    await vi.waitFor(() => expect(w.started).toHaveLength(2));
    expect((await w.jobs.stop(a.id)).state, "not yet").toBe("running");
    expect(w.started[0]!.signal.aborted).toBe(true);
    w.started[0]!.fail(new Error("aborted"));
    expect(await w.settled(a.id)).toMatchObject({ state: "cancelled", error: null });
    await w.jobs.stop(b.id);
    w.started[1]!.done("made anyway");
    expect(await w.settled(b.id), "what was made is not hidden").toMatchObject({ state: "done", result: "made anyway" });
  });

  it("one that ended stays as it ended", async () => {
    const w = world();
    const job = await w.start();
    await vi.waitFor(() => expect(w.started).toHaveLength(1));
    w.started[0]!.done(1);
    await w.settled(job.id);
    expect(await w.jobs.stop(job.id)).toMatchObject({ state: "done" });
  });
});

describe("a restart", () => {
  it("leaves no job running: the ones it cut off failed and say so, and are not run again", async () => {
    const w = world();
    const [a, b] = [await w.start(), await w.start(), await w.start()];
    await vi.waitFor(() => expect(w.started).toHaveLength(2));
    const next = world(w.store, w.keys);
    await next.jobs.open();
    expect(await next.jobs.get(a!.id)).toMatchObject({ state: "failed", error: { error: "interrupted" } });
    expect(await next.jobs.get(b!.id)).toMatchObject({ state: "failed" });
    expect((await next.jobs.list()).every((j) => j.state === "failed")).toBe(true);
    expect(next.said).toHaveLength(3);
    expect(next.started).toEqual([]);
    w.started[0]!.done("late");
    await new Promise((resolve) => setTimeout(resolve, 10));
    expect((await next.jobs.get(a!.id)).state, "a late end of the old one changes nothing").toBe("failed");
  });

  it("closing tells the running ones to stop and starts no other", async () => {
    const w = world();
    await w.start();
    await w.start();
    await w.start();
    await vi.waitFor(() => expect(w.started).toHaveLength(2));
    w.jobs.close();
    expect(w.started.every((s) => s.signal.aborted)).toBe(true);
    w.started[0]!.fail(new Error("aborted"));
    await new Promise((resolve) => setTimeout(resolve, 10));
    expect(w.started).toHaveLength(2);
    const next = world(w.store, w.keys);
    await next.jobs.open();
    expect((await next.jobs.list()).map((j) => [j.state, j.error?.error]), "nobody cancelled them").toEqual(Array(3).fill(["failed", "interrupted"]));
  });
});
